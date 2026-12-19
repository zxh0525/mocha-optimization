#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 2 - rollback package changes
#
# Reads a backup snapshot produced by backup-config.sh and restores every
# package that was ENABLED at snapshot time but is disabled now.
#
#   disable-user --user 0 <pkg>   ->  pm enable <pkg>
#   uninstall     --user 0 <pkg>  ->  cmd package install-existing --user 0 <pkg>
#
# The restore method per package is taken from actions.tsv (written by
# optimize.sh). Without an actions row it falls back to `pm enable`, then to
# install-existing, and records which one actually worked.
#
# Never touches a package that is not in the snapshot manifest.
# =============================================================================
set -euo pipefail

readonly EXPECTED_SERIAL_DEFAULT="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
readonly EXPECTED_PRODUCT_HINT="mocha"
readonly STEP_TIMEOUT_DEFAULT=120

ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-$EXPECTED_SERIAL_DEFAULT}"
STEP_TIMEOUT="${STEP_TIMEOUT:-$STEP_TIMEOUT_DEFAULT}"
PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

BACKUP_DIR=""
ASSUME_YES=0
DRY_RUN=0
ALL=0
SKIP_DEVICE_CHECK=0
RUNLOG=""
RESULTS=""
COUNT_RESTORED=0
COUNT_SKIPPED=0
COUNT_FAILED=0

usage() {
  cat <<'USAGE'
用法: rollback.sh [选项] [备份目录]

把 backup-config.sh 快照里“当时启用”的包恢复成启用状态。
不带目录参数时使用 backups/ 下最新的快照。

  --latest               显式选择最新快照（默认行为）
  --all                  连快照里当时就是 disabled 的包也一并 enable（谨慎）
  --yes                  跳过交互确认
  --dry-run              只打印将执行的命令
  --serial S             指定 ADB 序列号
  --skip-device-check    跳过序列号/型号校验（仅调试）
  -h, --help             显示本帮助

环境变量: ADB_BIN, SERIAL, STEP_TIMEOUT(秒, 默认 120)
USAGE
}

die() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$RUNLOG" >&2; }

while (( $# > 0 )); do
  case "$1" in
    --latest)             shift ;;
    --all)                ALL=1; shift ;;
    --yes)                ASSUME_YES=1; shift ;;
    --dry-run)            DRY_RUN=1; shift ;;
    --skip-device-check)  SKIP_DEVICE_CHECK=1; shift ;;
    --serial)             [[ $# -ge 2 ]] || die "--serial 需要参数"; SERIAL="$2"; shift 2 ;;
    -h|--help)            usage; exit 0 ;;
    -*)                   usage >&2; die "未知参数: $1" ;;
    *)                    BACKUP_DIR="$1"; shift ;;
  esac
done

command -v "$ADB_BIN" >/dev/null 2>&1 || die "找不到 adb: $ADB_BIN"
[[ -d "$PROJECT_ROOT" ]] || die "项目根目录不存在: $PROJECT_ROOT"

# relative snapshot path is resolved against the caller's cwd
if [[ -n "$BACKUP_DIR" && "$BACKUP_DIR" != /* ]]; then
  BACKUP_DIR="$PWD/$BACKUP_DIR"
fi

# ---------------------------------------------------------------------------
# locate snapshot
# ---------------------------------------------------------------------------
if [[ -z "$BACKUP_DIR" ]]; then
  BACKUP_DIR="$(find "$PROJECT_ROOT/backups" -maxdepth 1 -mindepth 1 -type d \
                  -name '20*' ! -name '*.dryrun' -printf '%f\n' 2>/dev/null | sort | tail -1)"
  [[ -n "$BACKUP_DIR" ]] || die "backups/ 下没有可用快照"
  BACKUP_DIR="$PROJECT_ROOT/backups/$BACKUP_DIR"
fi
[[ -d "$BACKUP_DIR" ]] || die "备份目录不存在: $BACKUP_DIR"
[[ -f "$BACKUP_DIR/manifest.tsv" ]] || die "缺少 manifest.tsv，不是有效的 backup-config 快照: $BACKUP_DIR"

RUNLOG="$BACKUP_DIR/_rollback.log"
RESULTS="$BACKUP_DIR/rollback-$(date +%Y%m%d-%H%M%S).tsv"
: > "$RESULTS"

log "backup dir   : $BACKUP_DIR"
log "device serial: $SERIAL"
log "dry-run      : $DRY_RUN"

adb_raw() { "$ADB_BIN" -s "$SERIAL" shell "$1" 2>/dev/null | tr -d '\r'; }

# ---------------------------------------------------------------------------
# device check
# ---------------------------------------------------------------------------
if (( ! SKIP_DEVICE_CHECK )); then
  online="$("$ADB_BIN" devices | awk 'NR>1 && $2=="device" {print $1}')"
  grep -qx -- "$SERIAL" <<< "$online" || die "设备不在线或序列号不匹配: $SERIAL"
  pdev="$(adb_raw 'getprop ro.product.device')"
  [[ "$pdev" == *"$EXPECTED_PRODUCT_HINT"* ]] || die "型号校验失败: $pdev"
  log "device ok: $pdev / $SERIAL"
fi

# ---------------------------------------------------------------------------
# build plan
# ---------------------------------------------------------------------------
declare -a PLAN_PKG=() PLAN_STATE=() PLAN_METHOD=() PLAN_ACTION=()
DISABLED_NOW="$(adb_raw 'pm list packages -d' | sed -n 's/^package://p')"

while IFS=$'\t' read -r pkg base_state _rest; do
  [[ -z "${pkg:-}" ]] && continue
  [[ "$pkg" == \#* ]] && continue
  [[ "$pkg" == "package" ]] && continue

  if [[ "$base_state" == "absent" ]]; then
    log "skip $pkg (快照时未安装)"
    COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
    continue
  fi
  if [[ "$base_state" == "disabled" ]] && (( ! ALL )); then
    log "skip $pkg (快照时就是 disabled，用 --all 才恢复)"
    COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
    continue
  fi

  currently_disabled=0
  grep -qx -- "$pkg" <<< "$DISABLED_NOW" && currently_disabled=1
  if (( ! currently_disabled )); then
    log "skip $pkg (当前已是 enabled)"
    COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
    continue
  fi

  method="disable-user"
  if [[ -f "$BACKUP_DIR/actions.tsv" ]]; then
    recorded="$(awk -F'\t' -v p="$pkg" '$1==p {print $3}' "$BACKUP_DIR/actions.tsv" | tail -1)"
    [[ -n "${recorded:-}" ]] && method="$recorded"
  fi

  if [[ "$method" == "uninstall-user" ]]; then
    action="cmd package install-existing --user 0 $pkg"
  else
    action="pm enable $pkg"
  fi

  PLAN_PKG+=("$pkg"); PLAN_STATE+=("$base_state")
  PLAN_METHOD+=("$method"); PLAN_ACTION+=("$action")
done < "$BACKUP_DIR/manifest.tsv"

if (( ${#PLAN_PKG[@]} == 0 )); then
  log "没有需要恢复的包。"
  exit 0
fi

# ---------------------------------------------------------------------------
# confirmation
# ---------------------------------------------------------------------------
printf '\n将恢复 %d 个包（目标 %s）:\n' "${#PLAN_PKG[@]}" "$SERIAL" | tee -a "$RUNLOG"
for i in "${!PLAN_PKG[@]}"; do
  printf '  %-32s %-18s -> %s\n' "${PLAN_PKG[$i]}" "${PLAN_METHOD[$i]}" "${PLAN_ACTION[$i]}" | tee -a "$RUNLOG"
done

if (( DRY_RUN )); then
  log "dry-run: 不执行"
  for i in "${!PLAN_PKG[@]}"; do
    printf '%s\t%s\t%s\n' "${PLAN_PKG[$i]}" "dry" "${PLAN_ACTION[$i]}" >> "$RESULTS"
  done
  exit 0
fi

if (( ! ASSUME_YES )); then
  if [[ -t 0 ]]; then
    printf '\n确认执行? [y/N] ' | tee -a "$RUNLOG"
    read -r ans
    [[ "$ans" == "y" || "$ans" == "Y" ]] || die "已取消"
  else
    die "非交互环境请加 --yes"
  fi
fi

# ---------------------------------------------------------------------------
# execute
# ---------------------------------------------------------------------------
for i in "${!PLAN_PKG[@]}"; do
  pkg="${PLAN_PKG[$i]}"
  action="${PLAN_ACTION[$i]}"
  out=""
  rc=0
  out="$(timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$action" 2>&1 | tr -d '\r')" || rc=$?

  enabled_now=0
  adb_raw 'pm list packages -e' | grep -qx "package:$pkg" && enabled_now=1

  if (( enabled_now )); then
    log "  OK   $pkg  <- $action"
    printf '%s\t%s\t%s\t%s\n' "$pkg" "restored" "$action" "$out" >> "$RESULTS"
    COUNT_RESTORED=$((COUNT_RESTORED + 1))
  else
    log "  FAIL $pkg  <- $action (rc=$rc) out=[$out]"
    printf '%s\t%s\t%s\t%s\n' "$pkg" "failed" "$action" "$out" >> "$RESULTS"
    COUNT_FAILED=$((COUNT_FAILED + 1))
  fi
done

# ---------------------------------------------------------------------------
# post check: system UI must be alive
# ---------------------------------------------------------------------------
sleep 3
sysui_pid="$(adb_raw 'pidof com.android.systemui' || true)"
log "systemui pid: ${sysui_pid:-<none>}"
printf '%s\t%s\t%s\n' "postcheck.systemui" "$([[ -n "$sysui_pid" ]] && echo alive || echo dead)" \
  "pid=${sysui_pid:-none}" >> "$RESULTS"

log "done: restored=$COUNT_RESTORED failed=$COUNT_FAILED skipped=$COUNT_SKIPPED"
log "results: $RESULTS"

(( COUNT_FAILED == 0 )) || exit 1
exit 0
