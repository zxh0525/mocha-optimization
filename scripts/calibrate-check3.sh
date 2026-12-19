#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 2 —— check3 阈值本机标定
#
# 问题：check3 用的是绝对阈值 3%，但这是 4 核 + 1536x2048 屏，
#       SurfaceFlinger 空闲时合成一帧桌面就可能常态 4-6%。
#       如果 4-6% 是这台机器的正常水位，check3 就永远拦人。
#
# 做法：
#   1. 取「明确无事发生」的窗口（launcher 前台、屏幕亮、不放音），
#      连续采 N 个 W 秒窗；窗内每 S 秒采一次 top（取第 2 次迭代的真实 %CPU）。
#   2. 每个窗取该服务的窗内最大值；跨窗算 min / median / max。
#   3. 阈值 = median + 3 x (max - min)，且不低于 3%。
#   4. 原始数据全部落盘，可复核。
#
# 只读：不动任何包、不改任何属性、不动 zram/governor。
# 不与正在跑的测量并行（调用者负责错开）。
# =============================================================================
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SERIAL="${SERIAL:-${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}}"
ADB_BIN="${ADB_BIN:-adb}"
WINDOWS="${WINDOWS:-5}"
WINDOW_S="${WINDOW_S:-30}"
SAMPLE_S="${SAMPLE_S:-5}"
OUT="${OUT:-$ROOT/logs/phase2/selftest/threshold-calibration}"

readonly SERVICES=(surfaceflinger audioserver media.codec)

adb_() { timeout 120 "$ADB_BIN" -s "$SERIAL" shell "$@" 2>&1 | tr -d '\r'; }
log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$OUT/run.log" >&2; }
die()  { printf 'FATAL: %s\n' "$*" >&2; exit 1; }

mkdir -p -- "$OUT"
: > "$OUT/run.log"
TS="$(date +%Y%m%d-%H%M%S)"
RAW="$OUT/samples-$TS.tsv"
PERWIN="$OUT/windows-$TS.tsv"

command -v "$ADB_BIN" >/dev/null 2>&1 || die "找不到 adb: $ADB_BIN"

# --- 前置条件：必须是 launcher 前台且屏幕亮，否则「无事发生」不成立 -------------
pre_resumed="$(adb_ dumpsys activity activities | sed -n 's/.*ResumedActivity: ActivityRecord{[^ ]* u0 \([^ }]*\).*/\1/p' | head -1)"
pre_screen="$(adb_ dumpsys power | sed -n 's/.*mWakefulness=\([A-Za-z]*\).*/\1/p' | head -1)"
log "前置：resumed=${pre_resumed:-NA} screen=${pre_screen:-NA}"
if ! grep -qi launcher <<< "$pre_resumed"; then
  die "前台不是 launcher（$pre_resumed），不是「无事发生」的窗口，拒绝标定"
fi
if [[ "$pre_screen" != "Awake" ]]; then
  die "屏幕未亮（$pre_screen），拒绝标定"
fi

# --- top 第 2 次迭代才带真实 %CPU ---------------------------------------------
extract_svc_cpu() { # extract_svc_cpu <top-output-file>
  awk '/^Tasks:/{c++} {if(c>=1) buf[c]=buf[c] $0 "\n"} END{ if(c>=2) printf "%s", buf[c]; else printf "%s", buf[1] }' "$1" \
  | awk 'NF>=12 && $1 ~ /^[0-9]+$/ {
      for(j=12;j<=NF;j++){
        if($j=="surfaceflinger"||$j=="audioserver"||$j=="media.codec"){print $j"\t"$9; break}
      }
    }'
}

printf 'window\tsample_t\tservice\tcpu_pct\n' > "$RAW"
printf 'window\tservice\tmax_cpu_pct\n' > "$PERWIN"

for (( w = 1; w <= WINDOWS; w++ )); do
  log "=== 窗口 $w/$WINDOWS（${WINDOW_S}s，每 ${SAMPLE_S}s 一次）==="
  t_start="$(date +%s)"
  end=$(( t_start + WINDOW_S ))
  n=0
  : > "$OUT/.win-max-raw"
  while (( $(date +%s) < end )); do
    n=$(( n + 1 ))
    tf="$OUT/.top.$$.$n"
    if timeout 30 "$ADB_BIN" -s "$SERIAL" shell 'top -b -n 2 -d 1 -m 20' > "$tf" 2>&1; then
      now="$(date +%s)"
      while IFS=$'\t' read -r svc cpu; do
        [[ -n "$svc" ]] || continue
        printf '%d\t%d\t%s\t%s\n' "$w" "$(( now - t_start ))" "$svc" "$cpu" >> "$RAW"
      done < <(extract_svc_cpu "$tf")
    else
      log "WARN 窗口 $w 第 $n 次采样失败"
    fi
    rm -f -- "$tf"
    sleep "$SAMPLE_S"
  done

  # 该窗口每个服务的最大值
  for s in "${SERVICES[@]}"; do
    mx="$(awk -F'\t' -v w="$w" -v s="$s" '$1==w && $3==s {if($4+0>m) m=$4+0} END{printf "%.1f", m}' "$RAW")"
    printf '%d\t%s\t%s\n' "$w" "$s" "$mx" >> "$PERWIN"
  done
  log "窗口 $w 完成，采样 $n 次"
done

# --- 统计与阈值 ---------------------------------------------------------------
{
  echo "# check3 本机标定（$TS）"
  echo "# windows=${WINDOWS} window_s=${WINDOW_S} sample_s=${SAMPLE_S}"
  echo "# resumed=${pre_resumed} screen=${pre_screen}"
  printf 'service\tmin\tmedian\tmax\tspread\tthreshold\n'
  for s in "${SERVICES[@]}"; do
    vals="$(awk -F'\t' -v s="$s" '$2==s{print $3}' "$PERWIN" | sort -n)"
    min="$(head -1 <<< "$vals")"
    max="$(tail -1 <<< "$vals")"
    med="$(awk '{a[NR]=$1} END{ if(NR%2) print a[(NR+1)/2]; else printf "%.1f", (a[NR/2]+a[NR/2+1])/2 }' <<< "$vals")"
    awk -F'\t' -v s="$s" -v mn="$min" -v md="$med" -v mx="$max" 'BEGIN{
      spread = mx - mn
      th = md + 3 * spread
      if (th < 3.0) th = 3.0
      printf "%s\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\n", s, mn, md, mx, spread, th
    }'
  done
} | tee "$OUT/result-$TS.tsv"

printf '%s\n' "$OUT/result-$TS.tsv" > "$OUT/LATEST"
log "结果: $OUT/result-$TS.tsv"
log "逐窗: $PERWIN"
log "逐样本: $RAW"
