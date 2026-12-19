#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 2 - configuration snapshot before any change
#
# Captures every bit of state needed to undo a Phase 2 package disable:
#   - package state lists (all / enabled / disabled)
#   - per-target metadata: codePath, versionName, install times, signatures
#   - full getprop, global/secure/system settings, SELinux posture, cmdline
#   - a machine-readable manifest.tsv that rollback.sh consumes
#
# READ-ONLY on the device. Nothing is disabled, enabled, or written.
# =============================================================================
set -euo pipefail

readonly EXPECTED_SERIAL_DEFAULT="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
readonly EXPECTED_PRODUCT_HINT="mocha"
readonly STEP_TIMEOUT_DEFAULT=90

# Phase 2 candidate targets. Keep this list in sync with optimize.sh step ids.
readonly DEFAULT_TARGETS=(
  "com.google.android.gms"
  "com.android.vending"
  "com.google.android.gsf"
  "org.microg.gms.droidguard"
  "com.android.launcher3"
)

ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-$EXPECTED_SERIAL_DEFAULT}"
EXPECTED_SERIAL="$SERIAL"
DRY_RUN=0
FORCE=0
STRICT=0
SKIP_DEVICE_CHECK=0
STEP_TIMEOUT="${STEP_TIMEOUT:-$STEP_TIMEOUT_DEFAULT}"
PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

OUTDIR=""
RUNLOG=""
SUMMARY=""
MANIFEST=""
TARGETS=("${DEFAULT_TARGETS[@]}")
COUNT_OK=0
COUNT_FAIL=0

usage() {
  cat <<'USAGE'
用法: backup-config.sh [选项]

Phase 2 配置快照。默认自动识别已连接设备（可用 --serial 或 SERIAL 指定），默认快照目录 backups/$(date +%Y%m%d-%H%M)。

  --dry-run              只打印将执行的命令，不落盘采集
  --out DIR              指定快照目录
  --force                快照目录非空时覆盖
  --serial S             指定 ADB 序列号
  --skip-device-check    跳过序列号/型号校验（仅调试）
  --strict               有采集项失败时以非零码退出
  --pkg PKG              追加一个目标包（可重复；会替换默认清单）
  -h, --help             显示本帮助

环境变量: ADB_BIN, SERIAL, STEP_TIMEOUT(秒, 默认 90)
USAGE
}

die()  { printf 'FATAL: %s\n' "$*" >&2; exit 1; }
log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$RUNLOG" >&2; }

CUSTOM_TARGETS=0
while (( $# > 0 )); do
  case "$1" in
    --dry-run)            DRY_RUN=1; shift ;;
    --force)              FORCE=1; shift ;;
    --strict)             STRICT=1; shift ;;
    --skip-device-check)  SKIP_DEVICE_CHECK=1; shift ;;
    --out)                [[ $# -ge 2 ]] || die "--out 需要参数"; OUTDIR="$2"; shift 2 ;;
    --serial)             [[ $# -ge 2 ]] || die "--serial 需要参数"; SERIAL="$2"; EXPECTED_SERIAL="$2"; shift 2 ;;
    --pkg)                [[ $# -ge 2 ]] || die "--pkg 需要参数"
                          (( CUSTOM_TARGETS == 0 )) && { TARGETS=(); CUSTOM_TARGETS=1; }
                          TARGETS+=("$2"); shift 2 ;;
    -h|--help)            usage; exit 0 ;;
    *)                    usage >&2; die "未知参数: $1" ;;
  esac
done

[[ "$STEP_TIMEOUT" =~ ^[0-9]+$ ]] && (( STEP_TIMEOUT > 0 )) || die "STEP_TIMEOUT 非法: $STEP_TIMEOUT"
command -v "$ADB_BIN" >/dev/null 2>&1 || die "找不到 adb: $ADB_BIN"
(( ${#TARGETS[@]} > 0 )) || die "目标包清单为空"

if [[ -z "$OUTDIR" ]]; then
  OUTDIR="$PROJECT_ROOT/backups/$(date +%Y%m%d-%H%M)"
fi

if (( DRY_RUN )); then
  OUTDIR="$OUTDIR.dryrun"
  mkdir -p -- "$OUTDIR"
else
  mkdir -p -- "$OUTDIR"
  if [[ -n "$(ls -A -- "$OUTDIR" 2>/dev/null)" ]] && (( ! FORCE )); then
    die "快照目录非空: $OUTDIR （加 --force 覆盖）"
  fi
fi

RUNLOG="$OUTDIR/_backup.log"
SUMMARY="$OUTDIR/summary.tsv"
MANIFEST="$OUTDIR/manifest.tsv"
PLAN="$OUTDIR/plan.txt"
: > "$RUNLOG"
: > "$SUMMARY"
: > "$MANIFEST"
: > "$PLAN"

log "project root : $PROJECT_ROOT"
log "snapshot dir : $OUTDIR"
log "device serial: $SERIAL"
log "dry-run      : $DRY_RUN"
log "targets      : ${TARGETS[*]}"

adb_raw() { "$ADB_BIN" -s "$SERIAL" shell "$1" 2>/dev/null | tr -d '\r'; }

# ---------------------------------------------------------------------------
# device preflight (read-only)
# ---------------------------------------------------------------------------
preflight() {
  local f="$OUTDIR/00-preflight.txt"
  {
    echo "# Phase 2 configuration snapshot"
    echo "date            : $(date -Is)"
    echo "host            : $(uname -srm)"
    echo "adb version     : $("$ADB_BIN" version | tr '\n' ' ')"
    echo "expected serial : $EXPECTED_SERIAL"
    echo "--- adb devices -l ---"
    "$ADB_BIN" devices -l || true
  } >> "$f"

  if (( SKIP_DEVICE_CHECK )); then
    log "WARN device check skipped (--skip-device-check)"
    return 0
  fi

  local online
  online="$("$ADB_BIN" devices | awk 'NR>1 && $2=="device" {print $1}')"
  [[ -n "$online" ]] || { echo "no adb device in 'device' state" >> "$f"; log "FATAL 无 ADB 设备"; return 1; }
  if ! grep -qx -- "$EXPECTED_SERIAL" <<< "$online"; then
    echo "serial mismatch; online=[$online]" >> "$f"
    log "FATAL 序列号不匹配: 期望 $EXPECTED_SERIAL"
    return 1
  fi
  log "device serial matched: $EXPECTED_SERIAL"

  local pdev pname
  pdev="$(adb_raw 'getprop ro.product.device')"
  pname="$(adb_raw 'getprop ro.product.name')"
  printf 'ro.product.device : %s\nro.product.name   : %s\n' "$pdev" "$pname" >> "$f"
  if [[ "$pdev$pname" != *"$EXPECTED_PRODUCT_HINT"* ]]; then
    log "FATAL 型号校验失败: device=$pdev name=$pname 不含 '$EXPECTED_PRODUCT_HINT'"
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# collection primitive: one item -> one file, rc + line count recorded
# ---------------------------------------------------------------------------
r() {
  local label="$1" dcmd="$2"
  local rc=0 lines=0 tmp="$OUTDIR/.tmp-$label"

  if (( DRY_RUN )); then
    printf 'adb shell %s\n' "$dcmd" >> "$PLAN"
    printf '%s\t%s\t%s\t%s\n' "$label" "dry" "0" "$dcmd" >> "$SUMMARY"
    return 0
  fi

  if timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$dcmd" > "$tmp" 2>&1; then
    rc=0
  else
    rc=$?
  fi
  lines="$(wc -l < "$tmp" | tr -d ' ')"
  cat "$tmp" > "$OUTDIR/$label.txt"
  printf '%s\t%s\t%s\t%s\n' "$label" "$rc" "$lines" "$dcmd" >> "$SUMMARY"
  if (( rc == 0 )); then COUNT_OK=$((COUNT_OK + 1)); else COUNT_FAIL=$((COUNT_FAIL + 1)); fi
  log "  $label  rc=$rc lines=$lines"
  rm -f "$tmp"
  return 0
}

# ---------------------------------------------------------------------------
# per-package metadata + baseline manifest row
# ---------------------------------------------------------------------------
snapshot_pkg() {
  local pkg="$1"
  local f="$OUTDIR/pkg-$pkg.txt"
  local code_path version_name version_code first_install last_update installer
  local state="absent"

  if (( DRY_RUN )); then
    printf 'adb shell pm path %s\n' "$pkg" >> "$PLAN"
    printf 'adb shell dumpsys package %s\n' "$pkg" >> "$PLAN"
    printf 'adb shell pm list packages -d | grep %s\n' "$pkg" >> "$PLAN"
    printf '%s\t%s\t%s\t%s\n' "pkg.$pkg" "dry" "0" "state query" >> "$SUMMARY"
    return 0
  fi

  {
    echo "# package: $pkg"
    echo "## pm path"
  } > "$f"

  if ! adb_raw "pm path $pkg" | grep -q '^package:'; then
    echo "(not installed)" >> "$f"
    printf '%s\t%s\t%s\t%s\t%s\n' "$pkg" "absent" "-" "-" "-" >> "$MANIFEST"
    printf '%s\t%s\t%s\t%s\n' "pkg.$pkg" "absent" "0" "pm path $pkg" >> "$SUMMARY"
    COUNT_FAIL=$((COUNT_FAIL + 1))
    log "  pkg.$pkg  ABSENT"
    return 0
  fi

  adb_raw "pm path $pkg" >> "$f"
  echo "## dumpsys package key fields" >> "$f"
  local dump
  dump="$(adb_raw "dumpsys package $pkg")"
  printf '%s\n' "$dump" | grep -E "codePath=|versionName=|versionCode=|firstInstallTime=|lastUpdateTime=|installerPackageName=|pkgFlags=|privateFlags=|sharedUser=" >> "$f" || true
  echo "## signatures" >> "$f"
  printf '%s\n' "$dump" | grep -A3 "signatures=" >> "$f" || true
  echo "## user 0 state" >> "$f"
  printf '%s\n' "$dump" | grep -E "^\s+User 0:" >> "$f" || true

  code_path="$(printf '%s\n' "$dump" | sed -n 's/.*codePath=\([^ ]*\).*/\1/p' | head -1)"
  version_name="$(printf '%s\n' "$dump" | sed -n 's/.*versionName=\(.*\)/\1/p' | head -1)"
  version_code="$(printf '%s\n' "$dump" | sed -n 's/.*versionCode=\([0-9]*\).*/\1/p' | head -1)"
  first_install="$(printf '%s\n' "$dump" | sed -n 's/.*firstInstallTime=\(.*\)/\1/p' | head -1)"
  last_update="$(printf '%s\n' "$dump" | sed -n 's/.*lastUpdateTime=\(.*\)/\1/p' | head -1)"
  installer="$(printf '%s\n' "$dump" | sed -n 's/.*installerPackageName=\(.*\)/\1/p' | head -1)"

  if adb_raw "pm list packages -d" | grep -qx "package:$pkg"; then
    state="disabled"
  else
    state="enabled"
  fi

  printf '%s\t%s\t%s\t%s\t%s\n' \
    "$pkg" "$state" "${code_path:--}" "${version_name:--}" "${version_code:--}" >> "$MANIFEST"
  printf '%s\t%s\t%s\t%s\n' "pkg.$pkg" "0" "1" "state=$state codePath=${code_path:--} versionName=${version_name:--}" >> "$SUMMARY"
  COUNT_OK=$((COUNT_OK + 1))
  log "  pkg.$pkg  state=$state version=$version_name"
  return 0
}

# ---------------------------------------------------------------------------
# run
# ---------------------------------------------------------------------------
preflight

r "01-getprop"          "getprop"
r "02-packages-all"     "pm list packages"
r "03-packages-enabled" "pm list packages -e"
r "04-packages-disabled" "pm list packages -d"
r "05-settings-global"  "settings list global"
r "06-settings-secure"  "settings list secure"
r "07-settings-system"  "settings list system"
r "08-getenforce"       "getenforce"
r "09-selinux-enforce"  "cat /sys/fs/selinux/enforce"
r "10-proc-cmdline"     "cat /proc/cmdline"
r "11-selinux-fs"       "ls -la /sys/fs/selinux/"
r "12-build-id"         "getprop ro.build.display.id; getprop ro.build.fingerprint; getprop ro.build.date; getprop ro.product.device; getprop ro.product.name"
r "13-df"               "df -h /data /system /cache"
r "14-meminfo"          "cat /proc/meminfo"

for pkg in "${TARGETS[@]}"; do
  snapshot_pkg "$pkg"
done

{
  echo "# manifest"
  echo -e "package\tbaseline_state\tcode_path\tversion_name\tversion_code"
  cat "$MANIFEST"
} > "$MANIFEST.tmp" && mv "$MANIFEST.tmp" "$MANIFEST"

# rollback metadata: how each package was disabled (filled in later by optimize.sh)
{
  echo "# actions - appended by optimize.sh; rollback.sh reads baseline_state above"
} > "$OUTDIR/actions.tsv"

log "done: ok=$COUNT_OK fail=$COUNT_FAIL"
log "snapshot: $OUTDIR"

if (( DRY_RUN )); then
  printf '\n----- dry-run plan (%d commands) -----\n' "$(wc -l < "$PLAN")"
  cat "$PLAN"
  printf -- '----- end plan -----\n'
fi

if (( STRICT && COUNT_FAIL > 0 )); then
  exit 1
fi
exit 0
