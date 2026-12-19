#!/usr/bin/env bash
# =============================================================================
# P1-3 ThemePicker（com.android.wallpaper）force-stop 探针
#
# 目的：区分两种可能
#   (a) 缓存不释放 —— force-stop 后 PSS / SwapPss 归零，且**不自动重启**
#   (b) 有常驻唤醒源 —— force-stop 后几十秒内又起来
#
# 同时按 PSS 与 SwapPss 分开记录：如果大头在 SwapPss，那 106 MB 不是常驻
# 内存，而是被压到 zram 里，性质完全不同（不能算「泄漏」）。
#
# 纯 force-stop，可逆（设置里打开个性化就会重新拉起），不动包、不 disable。
# =============================================================================
set -uo pipefail

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}}"
PKG="com.android.wallpaper"
STEPDIR="$PROJECT_ROOT/logs/phase2/steps"
BENCHDIR="$PROJECT_ROOT/logs/phase2/bench"
TS="$(date +%Y%m%d-%H%M%S)"
REPORT="$STEPDIR/themepicker-$TS.md"
LOGF="$STEPDIR/_themepicker.log"
mkdir -p "$STEPDIR"

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$LOGF" >&2; }
sh() { timeout 120 "$ADB_BIN" -s "$SERIAL" shell "$*" 2>/dev/null | tr -d '\r'; }

sample() { # sample <tag>
  local tag="$1" pid pss nat heap swp adj state zram pswp mf ca ma
  pid="$(sh "pidof $PKG" | awk '{print $1}')"
  zram="$(sh 'cat /sys/block/zram0/mem_used_total')"
  pswp="$(sh 'awk "{for(i=1;i<NF;i++) if(\$i==\"pswpin\") print \$(i+1)}" /proc/vmstat' | head -1)"
  mf="$(sh 'awk "/^MemFree:/{print \$2}" /proc/meminfo')"
  ca="$(sh 'awk "/^Cached:/{print \$2}" /proc/meminfo')"
  ma=$(( ${mf:-0} + ${ca:-0} ))
  if [[ -n "$pid" ]]; then
    pss="$(sh "dumpsys meminfo $PKG" | awk '/TOTAL/{print $2; exit}')"
    nat="$(sh "dumpsys meminfo $PKG" | awk '/^ *Native Heap/{print $3; exit}')"
    swp="$(sh "dumpsys meminfo $PKG" | awk '/TOTAL/{print $5; exit}')"
    adj="$(sh "cat /proc/$pid/oom_score_adj")"
    state="$(sh "awk '{print \$3}' /proc/$pid/stat")"
  else
    pss="NA"; nat="NA"; swp="NA"; adj="NA"; state="GONE"
  fi
  printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
    "$tag" "${pid:-NONE}" "${pss:-NA}" "${nat:-NA}" "${swp:-NA}" \
    "${adj:-NA}" "${state:-NA}" "${zram:-NA}" "${pswp:-NA}" "$ma"
}

log "===== ThemePicker 探针开始 ($PKG) ====="
B="$(sample before)"
log "before: $B"

log "am force-stop $PKG"
sh "am force-stop $PKG" >/dev/null
sleep 30
A1="$(sample after30s)"
log "after30s: $A1"

log "再等 30s 看是否自动重启"
sleep 30
A2="$(sample after60s)"
log "after60s: $A2"

IFS='|' read -r _ bpid bpss bnat bswp badj bst bzram bpswp bma <<<"$B"
IFS='|' read -r _ apid apss anat aswp aadj ast azram apswp ama <<<"$A2"

{
  echo "# ThemePicker force-stop 探针"
  echo
  echo "- 时间: $(date -Is)"
  echo "- 设备: $SERIAL"
  echo "- 对象: \`$PKG\`（codePath=/system/system_ext/priv-app/ThemePicker，非壁纸服务）"
  echo "- 手法: \`am force-stop\`，可逆；未 disable、未改配置"
  echo
  echo "## 数字"
  echo
  echo "| 时点 | pid | PSS (kB) | Native Heap PSS (kB) | SwapPss (kB) | oom_score_adj | 进程态 | zram used (B) | pswpin | MemFree+Cached (kB) |"
  echo "|---|---|---|---|---|---|---|---|---|---|"
  for row in "$B" "$A1" "$A2"; do
    IFS='|' read -r tag pid pss nat swp adj st zr pw ma <<<"$row"
    echo "| $tag | $pid | $pss | $nat | $swp | $adj | $st | $zr | $pw | $ma |"
  done
  echo
  echo "## 判读"
  echo
  if [[ "$apid" == "NONE" ]]; then
    echo "- force-stop 后 60s 内**没有自动重启** → 排除「有常驻唤醒源」，符合缓存不释放或纯换页。"
  else
    echo "- force-stop 后 60s 内**又起来了**（pid $apid，state $ast）→ 说明有东西在拉起它，需要进一步查唤醒源。"
  fi
  if [[ "$bswp" =~ ^[0-9]+$ ]] && [[ "$bpss" =~ ^[0-9]+$ ]]; then
    tot=$(( bswp + bpss ))
    if (( tot > 0 )); then
      pct=$(( bswp * 100 / bpss ))
      echo "- force-stop 前：PSS $bpss kB + SwapPss $bswp kB，SwapPss 相当于 resident PSS 的 ${pct}%（匿名页，已压进 zram，不是常驻物理内存）。"
    fi
  fi
  if [[ "$bzram" =~ ^[0-9]+$ && "$azram" =~ ^[0-9]+$ ]]; then
    echo "- zram used: $bzram → $azram B（差 $(( azram - bzram )) B）"
  fi
  if [[ "$bma" =~ ^[0-9]+$ && "$ama" =~ ^[0-9]+$ ]]; then
    echo "- MemFree+Cached: $bma → $ama kB（差 $(( ama - bma )) kB）"
  fi
  echo
  echo "## 注意"
  echo
  echo "- 本探针只取一次快照，不做三轮中位；差值需与同批基准配合看，单点不作为收益结论。"
  echo "- \`com.android.wallpaper\` 不是壁纸服务（实际壁纸是 \`com.android.systemui/.ImageWallpaper\`），"
  echo "  force-stop 它不会改变桌面外观。"
} > "$REPORT"

log "报告: $REPORT"
log "===== 结束 ====="
cat "$REPORT"
exit 0
