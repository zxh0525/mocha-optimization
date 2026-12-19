#!/system/bin/sh
# Phase 5 ART 编译脚本。执行前确认：电量 > 50%、插 AC、用户不在用设备。
# 用法：
#   sh compile-phase5.sh check          # 只查条件，不编译
#   sh compile-phase5.sh p0             # 编 P0 三个
#   sh compile-phase5.sh p1             # 编 P1 三个
#   sh compile-phase5.sh one <pkg>      # 编单个
#   sh compile-phase5.sh verify <pkg>   # 回滚单个到 verify
# 日志：/data/local/tmp/phase5-compile.log

LOG=/data/local/tmp/phase5-compile.log
PKGS_P0="foundation.e.blisslauncher com.android.systemui com.android.inputmethod.latin"
PKGS_P1="com.android.settings foundation.e.browser com.android.webview"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$LOG"; }

check_conditions() {
  level=$(dumpsys battery | awk '/level:/ {print $2}')
  ac=$(dumpsys battery | awk '/AC powered:/ {print $3}')
  usb=$(dumpsys battery | awk '/USB powered:/ {print $3}')
  awake=$(dumpsys power | grep -c 'mWakefulness=Awake')
  log "CHECK level=${level}% AC=${ac} USB=${usb} awake=${awake}"
  [ "${level:-0}" -ge 50 ] || log "WARN 电量 ${level}% < 50%，不建议编译"
  [ "$ac" = "true" ] || log "WARN 未接 AC（当前 USB=${usb}），充电慢且编译会掉电"
}

compile_one() {
  pkg="$1"
  log "=== BEGIN $pkg ==="
  before=$(dumpsys package dexopt 2>/dev/null | grep -A2 "^  \[$pkg\]$" | grep -oE "status=[a-z-]+" | head -1)
  log "before: $before"
  t0=$(date +%s)
  out=$(pm compile -m speed "$pkg" 2>&1)
  rc=$?
  t1=$(date +%s)
  log "pm compile rc=$rc elapsed=$((t1-t0))s out=${out:-(空)}"
  after=$(dumpsys package dexopt 2>/dev/null | grep -A2 "^  \[$pkg\]$" | grep -oE "status=[a-z-]+" | head -1)
  log "after:  $after"
  case "$after" in
    *speed) log "OK $pkg -> $after" ;;
    *)     log "FAIL $pkg 未变成 speed（当前 $after），查 logcat | grep dex2oat" ;;
  esac
}

case "$1" in
  check)
    check_conditions
    ;;
  p0)
    check_conditions
    for p in $PKGS_P0; do compile_one "$p"; done
    ;;
  p1)
    check_conditions
    for p in $PKGS_P1; do compile_one "$p"; done
    ;;
  one)
    [ -n "$2" ] || { echo "用法: sh $0 one <pkg>"; exit 1; }
    compile_one "$2"
    ;;
  verify)
    [ -n "$2" ] || { echo "用法: sh $0 verify <pkg>"; exit 1; }
    log "ROLLBACK $2 -> verify"
    pm compile -m verify "$2" 2>&1 | tee -a "$LOG"
    ;;
  *)
    echo "用法: sh $0 {check|p0|p1|one <pkg>|verify <pkg>}"
    exit 1
    ;;
esac
