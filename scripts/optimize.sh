#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 2 - executor for reversible package disables
#
# One step = one atomic, individually rollbackable operation:
#   pre-benchmark -> pm disable-user --user 0 <pkg> -> verify
#   -> 30s logcat watch -> system-UI probe -> post-benchmark -> step report
#
# Safety rails:
#   * requires a backup-config.sh snapshot whose manifest lists the package
#   * never uninstalls APKs, never writes /system, never touches zram/LMKD/
#     governor/DPI/thermal
#   * auto-rolls back the step and aborts on FATAL/ANR or a dead system UI
# =============================================================================
set -euo pipefail

readonly EXPECTED_SERIAL_DEFAULT="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
readonly EXPECTED_PRODUCT_HINT="mocha"
readonly STEP_TIMEOUT_DEFAULT=120

ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-$EXPECTED_SERIAL_DEFAULT}"
STEP_TIMEOUT="${STEP_TIMEOUT:-$STEP_TIMEOUT_DEFAULT}"
PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

DRY_RUN=0
SKIP_DEVICE_CHECK=0
BACKUP_DIR=""
BENCH_ROUNDS=1
SETTLE=30
OUTDIR="$PROJECT_ROOT/logs/phase2/steps"
RUNLOG=""

# step-id | package | human note
readonly STEPS=(
  "gms-core|com.google.android.gms|microG GmsCore（占 GMS 包名）"
  "gms-gsf|com.google.android.gsf|microG GsfProxy（占 GSF 包名）"
  "gms-vending|com.android.vending|microG FakeStore（占 Play 商店包名）"
  "microg-droidguard|org.microg.gms.droidguard|microG DroidGuard"
  "launcher3|com.android.launcher3|Trebuchet 备用 launcher"
)

declare -a ONLY=()
COUNT_STEPS=0
COUNT_OK=0
COUNT_SKIP=0
COUNT_FAIL=0

usage() {
  cat <<'USAGE'
用法: optimize.sh [选项]

Phase 2 执行器。每步一次原子 disable-user，可单独回滚。

  --only ID              只执行指定步骤（可重复）。ID:
                         gms-core | gms-gsf | gms-vending | microg-droidguard | launcher3
  --dry-run              只打印将执行的命令，不做任何变更
  --backup DIR           使用指定快照（默认 backups/ 下最新）
  --bench-rounds N       每步前后基准轮数（默认 1）
  --settle SEC           停用后观察 logcat 的秒数（默认 30）
  --out DIR              报告目录（默认 logs/phase2/steps）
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
    --only)               [[ $# -ge 2 ]] || die "--only 需要参数"; ONLY+=("$2"); shift 2 ;;
    --dry-run)            DRY_RUN=1; shift ;;
    --backup)             [[ $# -ge 2 ]] || die "--backup 需要参数"; BACKUP_DIR="$2"; shift 2 ;;
    --bench-rounds)       [[ $# -ge 2 ]] || die "--bench-rounds 需要参数"; BENCH_ROUNDS="$2"; shift 2 ;;
    --settle)             [[ $# -ge 2 ]] || die "--settle 需要参数"; SETTLE="$2"; shift 2 ;;
    --out)                [[ $# -ge 2 ]] || die "--out 需要参数"; OUTDIR="$2"; shift 2 ;;
    --serial)             [[ $# -ge 2 ]] || die "--serial 需要参数"; SERIAL="$2"; shift 2 ;;
    --skip-device-check)  SKIP_DEVICE_CHECK=1; shift ;;
    -h|--help)            usage; exit 0 ;;
    *)                    usage >&2; die "未知参数: $1" ;;
  esac
done

[[ "$BENCH_ROUNDS" =~ ^[0-9]+$ ]] && (( BENCH_ROUNDS >= 1 )) || die "bench-rounds 非法"
[[ "$SETTLE" =~ ^[0-9]+$ ]] || die "settle 非法"
command -v "$ADB_BIN" >/dev/null 2>&1 || die "找不到 adb: $ADB_BIN"

# relative --backup is resolved against the caller's cwd, not the project root
if [[ -n "$BACKUP_DIR" && "$BACKUP_DIR" != /* ]]; then
  BACKUP_DIR="$PWD/$BACKUP_DIR"
fi

mkdir -p -- "$OUTDIR"
TS_COMPACT="$(date +%Y%m%d-%H%M%S)"
RUNLOG="$OUTDIR/_optimize-$TS_COMPACT.log"
: > "$RUNLOG"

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
# locate and validate backup snapshot
# ---------------------------------------------------------------------------
if [[ -z "$BACKUP_DIR" ]]; then
  BACKUP_DIR="$(find "$PROJECT_ROOT/backups" -maxdepth 1 -mindepth 1 -type d \
                  -name '20*' ! -name '*.dryrun' -printf '%f\n' 2>/dev/null | sort | tail -1)"
  [[ -n "$BACKUP_DIR" ]] || die "backups/ 下没有快照；先跑 scripts/backup-config.sh"
  BACKUP_DIR="$PROJECT_ROOT/backups/$BACKUP_DIR"
fi
[[ -f "$BACKUP_DIR/manifest.tsv" ]] || die "快照缺少 manifest.tsv: $BACKUP_DIR"
log "backup: $BACKUP_DIR"

baseline_state_of() {
  awk -F'\t' -v p="$1" '$1==p {print $2}' "$BACKUP_DIR/manifest.tsv" | tail -1
}

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
disabled_list() { adb_raw 'pm list packages -d' | sed -n 's/^package://p' | sort; }
enabled_list()  { adb_raw 'pm list packages -e' | sed -n 's/^package://p' | sort; }

systemui_pid() { adb_raw 'pidof com.android.systemui' || true; }

foreground_activity() {
  adb_raw 'dumpsys activity activities' | grep -m1 'mResumedActivity' || true
}

# logcat lines newer than $1 (epoch seconds), matched against crash signatures
logcat_since() {
  local since="$1"
  adb_raw "logcat -d -v epoch -t 800 2>/dev/null" \
    | awk -v s="$since" '$1+0 >= s' \
    | grep -E "FATAL EXCEPTION|ANR in |Force finishing|Process: .* has died|E AndroidRuntime" || true
}

bench() { # bench <label>
  local label="$1"
  if (( DRY_RUN )); then
    printf '(dry-run) benchmark.sh --label %s --rounds %s\n' "$label" "$BENCH_ROUNDS"
    return 0
  fi
  "$PROJECT_ROOT/scripts/benchmark.sh" \
    --label "$label" --rounds "$BENCH_ROUNDS" --interval 0 \
    --serial "$SERIAL" --skip-device-check \
    --out "$PROJECT_ROOT/logs/phase2/bench" >> "$RUNLOG" 2>&1 \
    || log "WARN benchmark $label 失败（继续）"
}

bench_metric() { # bench_metric <label> <metric>
  local label="$1" key="$2"
  local f="$PROJECT_ROOT/logs/phase2/bench/bench-$label-latest.tsv"
  [[ -f "$f" ]] || { echo "NA"; return; }
  awk -F'\t' -v k="$key" '$1==k {print $NF}' "$f" | tail -1
}

# ---------------------------------------------------------------------------
# selected steps
# ---------------------------------------------------------------------------
wanted() {
  local id="$1"
  (( ${#ONLY[@]} == 0 )) && return 0
  local x
  for x in "${ONLY[@]}"; do [[ "$x" == "$id" ]] && return 0; done
  return 1
}

# validate --only ids
for want in "${ONLY[@]}"; do
  found=0
  for row in "${STEPS[@]}"; do [[ "${row%%|*}" == "$want" ]] && found=1; done
  (( found )) || die "未知 step id: $want"
done

# ---------------------------------------------------------------------------
# run one step
# ---------------------------------------------------------------------------
run_step() {
  local idx="$1" row="$2"
  local id pkg note
  IFS='|' read -r id pkg note <<< "$row"
  local tag; tag="$(printf '%02d' "$idx")-$id"
  local report="$OUTDIR/$tag-$TS_COMPACT.md"
  local pre_label="pre-$id" post_label="post-$id"

  COUNT_STEPS=$((COUNT_STEPS + 1))
  log "=== step $tag : $pkg ($note) ==="

  # guard: baseline snapshot must know this package
  local base; base="$(baseline_state_of "$pkg")"
  if [[ -z "${base:-}" || "$base" == "absent" ]]; then
    log "SKIP $id: 快照中没有该包（base=${base:-<none>}）"
    COUNT_SKIP=$((COUNT_SKIP + 1))
    return 0
  fi

  # guard: already disabled
  if disabled_list | grep -qx -- "$pkg"; then
    log "SKIP $id: 该包已经是 disabled 状态"
    COUNT_SKIP=$((COUNT_SKIP + 1))
    return 0
  fi

  local disabled_before enabled_before
  disabled_before="$(disabled_list)"
  enabled_before="$(enabled_list)"

  bench "$pre_label"
  local memfree_before zram_before swapin_before
  memfree_before="$(bench_metric "$pre_label" 'mem.MemFree')"
  zram_before="$(bench_metric "$pre_label" 'zram.mem_used_total')"
  swapin_before="$(bench_metric "$pre_label" 'vm.pswpin')"

  local cmd="pm disable-user --user 0 $pkg"
  local out="" rc=0 method="disable-user"

  if (( DRY_RUN )); then
    out="(dry-run)"
    log "DRY: $cmd"
  else
    log "exec: $cmd"
    out="$(timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$cmd" 2>&1 | tr -d '\r')" || rc=$?

    # "protected package" -> documented fallback, recorded for rollback
    if grep -qi "protected package\|not allowed\|is not a debuggable" <<< "$out"; then
      log "WARN disable-user 被拒（[$out]），按预案改 uninstall --user 0"
      method="uninstall-user"
      cmd="pm uninstall --user 0 $pkg"
      out="$(timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$cmd" 2>&1 | tr -d '\r')" || rc=$?
    fi
  fi

  # record action method for rollback.sh
  if (( ! DRY_RUN )); then
    printf '%s\t%s\t%s\n' "$pkg" "$(date -Is)" "$method" >> "$BACKUP_DIR/actions.tsv"
  fi

  # verify
  local verified=0
  if (( ! DRY_RUN )); then
    if [[ "$method" == "disable-user" ]]; then
      disabled_list | grep -qx -- "$pkg" && verified=1
    else
      enabled_list | grep -qx -- "$pkg" || verified=1
    fi
  fi

  local disabled_after enabled_after diff_disabled
  disabled_after="$(disabled_list)"
  enabled_after="$(enabled_list)"
  diff_disabled="$(comm -13 <(printf '%s\n' "$disabled_before") <(printf '%s\n' "$disabled_after") | sed '/^$/d')"

  # settle + crash watch
  local lc_start crash_lines sysui fg
  if (( DRY_RUN )); then
    crash_lines="(dry-run)"; sysui="(dry-run)"; fg="(dry-run)"
  else
    lc_start="$(date +%s)"
    log "settle ${SETTLE}s ..."
    sleep "$SETTLE"
    crash_lines="$(logcat_since "$lc_start")"
    sysui="$(systemui_pid)"
    fg="$(foreground_activity)"
  fi

  bench "$post_label"
  local memfree_after zram_after swapin_after
  memfree_after="$(bench_metric "$post_label" 'mem.MemFree')"
  zram_after="$(bench_metric "$post_label" 'zram.mem_used_total')"
  swapin_after="$(bench_metric "$post_label" 'vm.pswpin')"

  # verdict — dry-run 什么都没做，绝不允许标 PASS
  local verdict
  if (( DRY_RUN )); then
    verdict="DRY-RUN"
  else
    verdict="PASS"
    (( verified )) || verdict="FAIL: package 状态未改变"
    [[ -z "$sysui" ]] && verdict="FAIL: systemui 不在"
    [[ -n "$crash_lines" ]] && verdict="FAIL: logcat 出现崩溃/ANR"
  fi

  # report
  {
    echo "# Phase 2 step: $tag"
    echo
    echo "- package : \`$pkg\`"
    echo "- note    : $note"
    echo "- time    : $(date -Is)"
    echo "- command : \`$cmd\` (method: $method)"
    echo "- output  : \`$out\` (rc=$rc)"
    if (( DRY_RUN )); then
      echo "- verify  : (skipped: dry-run)"
    else
      echo "- verify  : $([[ $verified -eq 1 ]] && echo '已确认状态变更' || echo '未确认')"
    fi
    echo "- verdict : **$verdict**"
    echo
    echo '## pm list packages -d 差异'
    echo '```diff'
    [[ -n "$diff_disabled" ]] && sed 's/^/+ /' <<< "$diff_disabled" || echo '(无变化)'
    echo '```'
    echo
    echo '## 内存前后'
    echo
    echo '| 指标 | before | after |'
    echo '|---|---|---|'
    echo "| MemFree (kB) | $memfree_before | $memfree_after |"
    echo "| zram mem_used_total (B) | $zram_before | $zram_after |"
    echo "| vm.pswpin | $swapin_before | $swapin_after |"
    echo
    echo '## 系统状态'
    echo
    echo "- systemui pid: \`${sysui:-<none>}\`"
    echo "- foreground  : \`${fg:-<none>}\`"
    echo "- logcat 崩溃/ANR:"
    echo '```'
    [[ -n "$crash_lines" ]] && printf '%s\n' "$crash_lines" || echo '(无)'
    echo '```'
  } > "$report"
  log "report: $report"

  # auto rollback on a bad verdict
  if [[ "$verdict" != "PASS" && "$verdict" != "DRY-RUN" ]]; then
    log "!!! $verdict — 自动回滚 $pkg"
    adb_raw "pm enable $pkg" >> "$RUNLOG" 2>&1 || true
    if [[ "$method" == "uninstall-user" ]]; then
      adb_raw "cmd package install-existing --user 0 $pkg" >> "$RUNLOG" 2>&1 || true
    fi
    COUNT_FAIL=$((COUNT_FAIL + 1))
    printf '\n## 自动回滚\n\n已执行 `pm enable %s`，判据：%s\n' "$pkg" "$verdict" >> "$report"
    return 1
  fi

  COUNT_OK=$((COUNT_OK + 1))
  return 0
}

# ---------------------------------------------------------------------------
# main loop
# ---------------------------------------------------------------------------
log "steps requested: ${ONLY[*]:-<all>}  dry-run=$DRY_RUN  bench-rounds=$BENCH_ROUNDS"

idx=0
for row in "${STEPS[@]}"; do
  idx=$((idx + 1))
  id="${row%%|*}"
  wanted "$id" || continue
  if ! run_step "$idx" "$row"; then
    log "ABORT: 第 $idx 步失败并已回滚，停止后续步骤"
    break
  fi
done

log "done: steps=$COUNT_STEPS ok=$COUNT_OK skip=$COUNT_SKIP fail=$COUNT_FAIL"

if (( COUNT_FAIL > 0 )); then
  exit 1
fi
exit 0
