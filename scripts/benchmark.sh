#!/usr/bin/env bash
# =============================================================================
# mocha-optimization / Phase 2 - fixed-protocol memory & background benchmark
#
# Every run samples the SAME keys in the SAME order, N rounds apart by a fixed
# interval, and reports the median. Output is a tsv meant to be diffed between
# phases ("before" vs "after"), never re-derived from prose.
#
# Read-only. Does not touch zram, LMKD, governor, DPI, or any package.
#
# --- 口径约定（单一真源，报告与汇报都必须照此执行）-----------------------------
# 1. 每轮采一次快照，默认 3 轮 / 间隔 15s；汇总取 **三轮中位**。
# 2. 报告与群汇报里出现的 MemFree / zram / pswpin / 进程数 / loadavg
#    一律引用 *-latest.tsv 的 median 列，不得用单轮值。
# 3. 单轮原始值只存在于 *-raw-<TS>/roundN.txt 与 tsv 的 round 明细里，
#    仅用于解释抖动，不作为结论数据。
# 4. 因此 before vs after 的差值一律是「中位 vs 中位」，不做单轮对中位。
#    （历史教训：单轮 77,288 与三轮中位 79,924 曾被当成矛盾。）
# 5. **主口径是 MemAvailable，不是 MemFree**。MemFree 会被 page cache 吃掉，
#    单项窗口差值不稳定（历史教训：单项 +18.3/+12.3 MB 相加 +31.7 MB，
#    但稳态 MemFree 反而 -0.2 MB，中途 3.5 分钟内自降 44.7 MB）。
#    MemAvailable = 「真正能让给应用的内存」。本机内核 3.10 没有
#    MemAvailable 字段（3.14 才加入），此时回落为 MemFree + Cached，
#    并记录 derived.mem_avail_src 标明用了哪个口径（memavailable /
#    free_plus_cached）。报告与汇报一律引用 derived.mem_avail_kb 的 median。
#
# --- check6：屏幕必须亮着 ------------------------------------------------------
# 屏幕 Dozing 时 SurfaceFlinger 归零，check3 形同虚设，窗口会「轻松通过」，
# 但这样的窗口和亮屏态基线不可比（历史教训：p0-complete 锚点全部在 Dozing
# 采集，MemFree 79,704 vs 亮屏基线 79,924，差异实际来自屏态而非包）。
# 所以 screen 必须是 Awake，否则 DIRTY。
# 配套：测量期间自动 `svc power stayon true`（否则熄屏后 wait-idle 永远等不到
# 亮屏窗口）。执行前把原值 settings get global stay_on_while_plugged_in 存进
# 快照，退出时无条件恢复——否则等于我们人为改动了被测对象。
# 用 --no-stayon 可关掉这套（调试用，正常实验不要关）。
#
# --- check3 阈值：本机实测标定，非通用值 --------------------------------------
# check1/2/4/5 抓的是「有东西变了」，与本机水位无关，用固定判据。
# check3 抓的是「图形/音频管线在忙」，但它有本机常态底噪：4 核 + 1536x2048 屏，
# SurfaceFlinger 空闲合成一帧桌面就可能 4-6%。所以它的阈值必须是**标定值**：
#
#   阈值 = median + 3 x (max - min)，且不低于 3%
#
# 标定数据：scripts/calibrate-check3.sh，原始输出在
#   logs/phase2/selftest/threshold-calibration/
# 阈值落盘：scripts/check3-thresholds.conf（标定脚本生成，可复核、可回滚）
# 换机器、换 ROM、换分辨率后必须重新标定，不要照搬这里的数字。
# =============================================================================
set -euo pipefail

readonly EXPECTED_SERIAL_DEFAULT="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
readonly EXPECTED_PRODUCT_HINT="mocha"
readonly STEP_TIMEOUT_DEFAULT=120

ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-$EXPECTED_SERIAL_DEFAULT}"
STEP_TIMEOUT="${STEP_TIMEOUT:-$STEP_TIMEOUT_DEFAULT}"
PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

LABEL="run"
ROUNDS=3
INTERVAL=15
OUTDIR=""
SKIP_DEVICE_CHECK=0
RUNLOG=""
COUNT_FAIL=0
WAIT_IDLE=0
WAIT_IDLE_MAX=900
WAIT_IDLE_STEP=60
STAYON=1
EVAL_RAW=""

usage() {
  cat <<'USAGE'
用法: benchmark.sh [选项]

固定口径内存/后台基准测量，输出可比对的 tsv。

  --label NAME           本次测量标签，如 before / after-gms（默认 run）
  --rounds N             采集轮数（默认 3，最少 1）
  --interval SEC         轮间隔秒数（默认 15）
  --out DIR              输出目录（默认 logs/phase2/bench）
  --serial S             指定 ADB 序列号
  --wait-idle            先等一个 6 项门禁全过的空闲窗口再测（超时放弃）
  --wait-idle-max SEC    等空闲窗口的上限秒数（默认 900）
  --no-stayon            不自动保持亮屏（默认会保持并恢复原值；仅调试用）
  --eval-raw DIR         不回测设备，直接对 DIR/roundN.txt 跑门禁（回归/证据留存）
  --skip-device-check    跳过序列号/型号校验（仅调试）
  -h, --help             显示本帮助

环境变量: ADB_BIN, SERIAL, STEP_TIMEOUT(秒, 默认 120)
USAGE
}

die() { printf 'FATAL: %s\n' "$*" >&2; exit 1; }
log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$RUNLOG" >&2; }

while (( $# > 0 )); do
  case "$1" in
    --label)              [[ $# -ge 2 ]] || die "--label 需要参数"; LABEL="$2"; shift 2 ;;
    --rounds)             [[ $# -ge 2 ]] || die "--rounds 需要参数"; ROUNDS="$2"; shift 2 ;;
    --interval)           [[ $# -ge 2 ]] || die "--interval 需要参数"; INTERVAL="$2"; shift 2 ;;
    --out)                [[ $# -ge 2 ]] || die "--out 需要参数"; OUTDIR="$2"; shift 2 ;;
    --serial)             [[ $# -ge 2 ]] || die "--serial 需要参数"; SERIAL="$2"; shift 2 ;;
    --wait-idle)          WAIT_IDLE=1; shift ;;
    --wait-idle-max)      [[ $# -ge 2 ]] || die "--wait-idle-max 需要参数"; WAIT_IDLE_MAX="$2"; shift 2 ;;
    --no-stayon)          STAYON=0; shift ;;
    --eval-raw)           [[ $# -ge 2 ]] || die "--eval-raw 需要参数"; EVAL_RAW="$2"; shift 2 ;;
    --skip-device-check)  SKIP_DEVICE_CHECK=1; shift ;;
    -h|--help)            usage; exit 0 ;;
    *)                    usage >&2; die "未知参数: $1" ;;
  esac
done

[[ "$ROUNDS" =~ ^[0-9]+$ ]] && (( ROUNDS >= 1 )) || die "rounds 非法: $ROUNDS"
[[ "$INTERVAL" =~ ^[0-9]+$ ]] || die "interval 非法: $INTERVAL"
[[ "$LABEL" =~ ^[A-Za-z0-9._-]+$ ]] || die "label 只允许字母数字点横线下划线: $LABEL"
command -v "$ADB_BIN" >/dev/null 2>&1 || die "找不到 adb: $ADB_BIN"

OUTDIR="${OUTDIR:-$PROJECT_ROOT/logs/phase2/bench}"
mkdir -p -- "$OUTDIR"
TS="$(date +%Y%m%d-%H%M%S)"
OUT="$OUTDIR/bench-$LABEL-$TS.tsv"
LATEST="$OUTDIR/bench-$LABEL-latest.tsv"
RUNLOG="$OUTDIR/_bench.log"

log "label=$LABEL rounds=$ROUNDS interval=${INTERVAL}s serial=$SERIAL"

if (( ! SKIP_DEVICE_CHECK )); then
  online="$("$ADB_BIN" devices | awk 'NR>1 && $2=="device" {print $1}')"
  grep -qx -- "$SERIAL" <<< "$online" || die "设备不在线或序列号不匹配: $SERIAL"
  pdev="$("$ADB_BIN" -s "$SERIAL" shell getprop ro.product.device | tr -d '\r')"
  [[ "$pdev" == *"$EXPECTED_PRODUCT_HINT"* ]] || die "型号校验失败: $pdev"
fi

# ---------------------------------------------------------------------------
# 测量期保持亮屏（check6 要求 Awake）
#   熄屏后 wait-idle 永远等不到亮屏窗口，所以测量前必须先把屏幕钉住。
#   原值先落快照、退出时无条件恢复——否则等于我们改动了被测对象。
#   快照长期留档：$OUTDIR/_stayon-<TS>.orig（含 before / restored 两行）
# ---------------------------------------------------------------------------
STAYON_ORIG=""
STAYON_SNAPSHOT="$OUTDIR/_stayon-$TS.orig"

restore_stayon() {
  (( STAYON )) || return 0
  [[ -n "$STAYON_ORIG" ]] || return 0
  if [[ "$STAYON_ORIG" == "null" ]]; then
    "$ADB_BIN" -s "$SERIAL" shell 'settings delete global stay_on_while_plugged_in' >/dev/null 2>&1 || true
  else
    "$ADB_BIN" -s "$SERIAL" shell "settings put global stay_on_while_plugged_in $STAYON_ORIG" >/dev/null 2>&1 || true
  fi
  printf '# restored: %s\n' "$STAYON_ORIG" >> "$STAYON_SNAPSHOT" 2>/dev/null || true
  printf '# restored_at: %s\n' "$(date -Is)" >> "$STAYON_SNAPSHOT" 2>/dev/null || true
  log "stay-on: 已恢复原值 $STAYON_ORIG"
  STAYON_ORIG=""
}

if (( STAYON )) && [[ -z "$EVAL_RAW" ]]; then
  STAYON_ORIG="$("$ADB_BIN" -s "$SERIAL" shell 'settings get global stay_on_while_plugged_in' 2>/dev/null | tr -d '\r' | head -1)"
  STAYON_ORIG="${STAYON_ORIG:-null}"
  {
    printf '# label: %s\n' "$LABEL"
    printf '# serial: %s\n' "$SERIAL"
    printf '# before: %s\n' "$STAYON_ORIG"
    printf '# before_at: %s\n' "$(date -Is)"
  } > "$STAYON_SNAPSHOT"
  trap restore_stayon EXIT
  "$ADB_BIN" -s "$SERIAL" shell 'svc power stayon true' >/dev/null 2>&1 \
    || log "stay-on: svc 设置失败（继续，check6 会拦住熄屏窗口）"
  scr="$("$ADB_BIN" -s "$SERIAL" shell 'dumpsys power | sed -n "s/.*mWakefulness=\([A-Za-z]*\).*/\1/p" | head -1' 2>/dev/null | tr -d '\r')"
  if [[ "$scr" != "Awake" ]]; then
    log "stay-on: 当前 $scr，发送唤醒键"
    "$ADB_BIN" -s "$SERIAL" shell 'input keyevent KEYCODE_WAKEUP' >/dev/null 2>&1 || true
    sleep 3
  fi
  log "stay-on: 已开启（原值 $STAYON_ORIG，快照 $STAYON_SNAPSHOT）"
fi

# ---------------------------------------------------------------------------
# one round: a single device-side shell run, fixed key order
# ---------------------------------------------------------------------------
read -r -d '' DEVICE_SAMPLE <<'DEVSAMPLE' || true
echo "META_TS $(date +%s)"
echo "META_UPTIME $(cut -d' ' -f1 /proc/uptime)"
awk '/^(MemTotal|MemFree|MemAvailable|Cached|Shmem|Slab|SwapTotal|SwapFree|SwapCached):/ {k=$1; sub(/:$/,"",k); gsub(/ kB/,"",$2); print "MEMINFO " k " " $2}' /proc/meminfo
awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Cached:/{c=$2} END{if(a!=""){print "MEMA_AVAIL " a; print "MEMA_SRC memavailable"} else {print "MEMA_AVAIL " (f+c); print "MEMA_SRC free_plus_cached"}}' /proc/meminfo
for k in mem_used_total orig_data_size compr_data_size disksize; do
  f=/sys/block/zram0/$k
  [ -r "$f" ] && echo "ZRAM $k $(cat $f)"
done
awk '{for(i=1;i<NF;i++){if($i=="pswpin")p1=$(i+1);if($i=="pswpout")p2=$(i+1);if($i=="pgsteal_kswapd_high")s1=$(i+1);if($i=="pgscan_kswapd_high")s2=$(i+1);if($i=="nr_free_pages")n1=$(i+1);if($i=="nr_file_pages")n2=$(i+1)}} END{print "VMSTAT pswpin "p1; print "VMSTAT pswpout "p2; print "VMSTAT pgsteal_kswapd_high "s1; print "VMSTAT pgscan_kswapd_high "s2; print "VMSTAT nr_free_pages "n1; print "VMSTAT nr_file_pages "n2}' /proc/vmstat
echo "PROCS $(ps -A 2>/dev/null | wc -l)"
echo "LOADAVG1 $(cut -d' ' -f1 /proc/loadavg)"
echo "THERM_CPU $(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || echo NA)"
echo "BATT_LEVEL $(cat /sys/class/power_supply/battery/capacity 2>/dev/null || echo NA)"
echo "BATT_TEMP $(cat /sys/class/power_supply/battery/temp 2>/dev/null || echo NA)"
echo "META_RESUMED $(dumpsys activity activities 2>/dev/null | sed -n 's/.*ResumedActivity: ActivityRecord{[^ ]* u0 \([^ }]*\).*/\1/p' | head -1)"
echo "META_SCREEN $(dumpsys power 2>/dev/null | sed -n 's/.*mWakefulness=\([A-Za-z]*\).*/\1/p' | head -1)"
echo "---PS---"
ps -A -o PID,ELAPSED,NAME 2>/dev/null
echo "---PSS_TOP---"
dumpsys meminfo 2>/dev/null | sed -n '/Total PSS by process:/,/^$/p' | head -12
echo "---TOP---"
top -b -n 2 -d 1 -m 12 2>/dev/null || top -b -n 1 2>/dev/null
DEVSAMPLE

# ---------------------------------------------------------------------------
# flatten to key -> array
# ---------------------------------------------------------------------------
extract_kv() {
  local f="$1"
  awk '
    $1=="META_TS"     {print "meta.ts "$2}
    $1=="META_UPTIME" {print "meta.uptime_s "$2}
    $1=="META_RESUMED" {print "meta.resumed "$2}
    $1=="META_SCREEN"  {print "meta.screen "$2}
    $1=="MEMA_AVAIL"   {print "derived.mem_avail_kb "$2}
    $1=="MEMA_SRC"     {print "derived.mem_avail_src "$2}
    $1=="MEMINFO"     {print "mem."$2" "$3}
    $1=="ZRAM"        {print "zram."$2" "$3}
    $1=="VMSTAT"      {print "vm."$2" "$3}
    $1=="PROCS"       {print "procs "$2}
    $1=="LOADAVG1"    {print "loadavg.1min "$2}
    $1=="THERM_CPU"   {print "therm.cpu_mc "$2}
    $1=="BATT_LEVEL"  {print "batt.level "$2}
    $1=="BATT_TEMP"   {print "batt.temp_dc "$2}
  ' "$f" | sort -u
}

value_of() {
  local key="$1" f="$2"
  extract_kv "$f" | awk -v k="$key" '$1==k {print $2; found=1} END{if(!found) print "NA"}'
}

median_of() {
  local n="$1"; shift
  [[ "$n" -eq 0 ]] && { echo "NA"; return; }
  # awk (not grep) filters non-numerics so an all-NA round never trips set -e
  printf '%s\n' "$@" | awk '/^-?[0-9]+(\.[0-9]+)?$/' | sort -n | awk '
    {a[NR]=$1}
    END{
      if (NR==0) {print "NA"; exit}
      if (NR%2) print a[(NR+1)/2];
      else printf "%.1f\n", (a[NR/2]+a[NR/2+1])/2
    }'
}


# ---------------------------------------------------------------------------
# dirty-window gate (6 checks) + idle waiting
#   任一命中即 DIRTY：本窗口数据不可用于对比，拒绝写 *-latest.tsv
# ---------------------------------------------------------------------------
TOP_SKIP_RE='^(top|ps|sh|bash|awk|sed|grep|cut|dumpsys|cat|head|tail|timeout|tee|cmd|sort|wc|tr|date|sleep)$'

# --- check3 的阈值：**本机实测标定，非通用值** --------------------------------
# 这台是 4 核 + 1536x2048 屏，SurfaceFlinger 空闲时合成一帧桌面的常态水位
# 就有 4-6%。用绝对 3% 会永远拦人（实测：gsf 重测连续 3 次 attempt 全被
# check3 以 4.0% / 6.0% / 4.0% 打回，而每次 wait-idle 探测窗都是干净的）。
#
# 阈值由 scripts/calibrate-check3.sh 实测生成，规则：
#   阈值 = median + 3 x (max - min)，且不低于 3%
# 配置缺失时回落到 3.0 —— 保守方向：宁可多拦，不可放过。
CHECK3_CONF="$PROJECT_ROOT/scripts/check3-thresholds.conf"
svc_threshold() { # svc_threshold <service> -> 该服务的 CPU 阈值(%)
  local svc="$1" v=""
  if [[ -r "$CHECK3_CONF" ]]; then
    v="$(awk -F'|' -v s="$svc" '$1==s{gsub(/[^0-9.]/,"",$2); print $2; exit}' "$CHECK3_CONF")"
  fi
  [[ -n "$v" ]] && echo "$v" || echo "3.0"
}

elapsed_to_s() {
  local t="$1" d=0 h=0 m=0 sec=0
  if [[ "$t" == *-* ]]; then d="${t%%-*}"; t="${t#*-}"; fi
  local -a P
  IFS=: read -r -a P <<< "$t"
  case "${#P[@]}" in
    3) h="${P[0]}"; m="${P[1]}"; sec="${P[2]}" ;;
    2) m="${P[0]}"; sec="${P[1]}" ;;
    1) sec="${P[0]}" ;;
    *) echo "-1"; return ;;
  esac
  [[ "$d$h$m$sec" =~ ^[0-9]+$ ]] || { echo "-1"; return; }
  echo $(( 10#$d*86400 + 10#$h*3600 + 10#$m*60 + 10#$sec ))
}

# 2nd top iteration carries the real %CPU; fall back to the 1st block when only one exists
top_batch2() {
  awk '/^Tasks:/{c++} {if(c>=1) buf[c]=buf[c] $0 "\n"} END{ if(c>=2) printf "%s", buf[c]; else printf "%s", buf[1] }' "$1"
}
ps_section() { sed -n '/^---PS---$/,/^---PSS_TOP---$/p' "$1" | sed '1d;$d'; }
meta_of()    { extract_kv "$1" | awk -v k="$2" '$1==k{print $2; f=1} END{if(!f) print "NA"}'; }

# gate_eval <round-file>...  -> prints one reason per line (empty output = clean)
gate_eval() {
  local -a f=("$@"); local n=${#f[@]} i
  (( n >= 1 )) || { echo "无采样文件"; return 0; }
  local first="${f[0]}" last="${f[$((n-1))]}"

  local t1 t2 wlen threshold
  t1="$(meta_of "$first" meta.ts)"; t2="$(meta_of "$last" meta.ts)"
  wlen=0
  if [[ "$t1" =~ ^[0-9]+$ && "$t2" =~ ^[0-9]+$ ]]; then wlen=$(( t2 - t1 )); fi
  (( wlen >= 1 )) || wlen=$(( (n-1) * (INTERVAL > 0 ? INTERVAL : 5) ))
  (( wlen >= 1 )) || wlen=5
  threshold=$(( wlen * 3 ))

  # --- 1. resumed activity: 窗口前后一致，且必须是 launcher
  local res_first res_cur
  res_first="$(meta_of "$first" meta.resumed)"
  if [[ "$res_first" == "NA" || -z "$res_first" ]]; then
    echo "check1: 无法读取 mResumedActivity"
  else
    grep -qi 'launcher' <<< "$res_first" || echo "check1: 前台非 launcher -> $res_first"
  fi
  for (( i = 1; i < n; i++ )); do
    res_cur="$(meta_of "${f[$i]}" meta.resumed)"
    [[ "$res_cur" == "$res_first" ]] || echo "check1: resumed 在窗口内变化 -> $res_first => $res_cur"
  done

  # --- 2. top CPU 里有窗口内新启动的进程（age < 窗口长度×3）
  local pid cpu name age seen2=" "
  for (( i = 0; i < n; i++ )); do
    while IFS=$'\t' read -r pid cpu name; do
      [[ "$pid" =~ ^[0-9]+$ ]] || continue
      [[ "${name:0:1}" == "[" ]] && continue
      local nm="${name%% *}"
      [[ "${nm:0:1}" == "[" ]] && continue
      [[ "$name" =~ $TOP_SKIP_RE ]] && continue
      [[ "$nm" =~ $TOP_SKIP_RE ]] && continue
      age="$(ps_section "${f[$i]}" | awk -v p="$pid" '$1==p{print $2; exit}')"
      [[ -n "$age" ]] || continue
      local as; as="$(elapsed_to_s "$age")"
      (( as >= 0 )) || continue
      if (( as < threshold )); then
        [[ "$seen2" == *" $pid "* ]] && continue
        seen2="$seen2$pid "
        echo "check2: 窗口内新启动进程 $name (pid $pid, age ${as}s < ${threshold}s)"
      fi
    done < <(top_batch2 "${f[$i]}" | awk 'NF>=12 && $1 ~ /^[0-9]+$/ {print $1"\t"$9"\t"$12}')
  done

  # --- 3. 图形/音频管线忙：超过**本机实测标定**的服务阈值
  local svc svccpu seen3=" "
  for (( i = 0; i < n; i++ )); do
    while IFS=$'\t' read -r svc svccpu; do
      [[ -n "$svc" ]] || continue
      local lim; lim="$(svc_threshold "$svc")"
      awk -v a="$svccpu" -v b="$lim" 'BEGIN{exit !(a+0 > b+0)}' || continue
      [[ "$seen3" == *" $svc "* ]] && continue
      seen3="$seen3$svc "
      echo "check3: $svc CPU ${svccpu}% > ${lim}%（超过本机空闲水位标定）"
    done < <(top_batch2 "${f[$i]}" | awk 'NF>=12 && $1 ~ /^[0-9]+$/ {
        for(j=12;j<=NF;j++){ if($j=="surfaceflinger"||$j=="audioserver"||$j=="media.codec"){print $j"\t"$9; break} }
      }')
  done

  # --- 4. Cached 跌幅 > 5%（page cache 被挤 => 有大 App 上下）
  local c1 c2 drop
  c1="$(meta_of "$first" mem.Cached)"; c2="$(meta_of "$last" mem.Cached)"
  if [[ "$c1" =~ ^[0-9]+$ && "$c2" =~ ^[0-9]+$ ]] && (( c1 > 0 )); then
    drop=$(( (c1 - c2) * 100 / c1 ))
    (( drop > 5 )) && echo "check4: Cached 窗口内下跌 ${drop}%（$c1 -> $c2 kB）"
  fi

  # --- 5. loadavg 1min 波动 > 0.8
  local -a la=() ls
  for (( i = 0; i < n; i++ )); do
    local v; v="$(meta_of "${f[$i]}" loadavg.1min)"
    [[ "$v" =~ ^[0-9]+([.][0-9]+)?$ ]] && la+=("$v")
  done
  if (( ${#la[@]} >= 2 )); then
    local spread
    spread="$(printf '%s\n' "${la[@]}" | awk 'NR==1{mn=$1;mx=$1} {if($1<mn)mn=$1; if($1>mx)mx=$1} END{printf "%.2f", mx-mn}')"
    awk -v s="$spread" 'BEGIN{exit !(s+0 > 0.8)}' \
      && echo "check5: loadavg 1min 波动 ${spread} > 0.8（${la[*]}）"
  fi

  # --- 6. 屏幕必须 Awake：Dozing 下 SurfaceFlinger 归零，check3 形同虚设，
  #        且熄屏窗口与亮屏基线不可比（历史教训：p0-complete 全部采在 Dozing）
  local sc sh_screen=""
  for (( i = 0; i < n; i++ )); do
    sc="$(meta_of "${f[$i]}" meta.screen)"
    if [[ "$sc" != "Awake" ]]; then
      sh_screen+="$sc "
    fi
  done
  [[ -z "$sh_screen" ]] || echo "check6: 屏幕非 Awake -> ${sh_screen% }（熄屏窗口不可用于对比）"
  return 0
}



# gate_report <round-file>... -> 5 条门禁的实测值（供单步报告引用）
gate_report() {
  local -a f=("$@"); local n=${#f[@]} i
  local first="${f[0]}" last="${f[$((n-1))]}"
  local t1 t2 wlen threshold
  t1="$(meta_of "$first" meta.ts)"; t2="$(meta_of "$last" meta.ts)"
  wlen=$(( ${t2:-0} - ${t1:-0} )); (( wlen >= 1 )) || wlen=5
  threshold=$(( wlen * 3 ))

  echo "window_s $wlen"
  echo "threshold_age_s $threshold"
  echo "resumed1 $(meta_of "$first" meta.resumed)"
  echo "resumed_last $(meta_of "$last" meta.resumed)"
  echo "screen $(meta_of "$first" meta.screen)"
  echo "screen_series $(for (( i = 0; i < n; i++ )); do printf '%s ' "$(meta_of "${f[$i]}" meta.screen)"; done)"
  echo "mem_avail_src $(meta_of "$first" derived.mem_avail_src)"
  local ma1 ma2
  ma1="$(meta_of "$first" derived.mem_avail_kb)"; ma2="$(meta_of "$last" derived.mem_avail_kb)"
  echo "mem_avail_first_kb $ma1"
  echo "mem_avail_last_kb $ma2"
  if [[ "$ma1" =~ ^[0-9]+$ && "$ma2" =~ ^[0-9]+$ ]]; then
    echo "mem_avail_delta_kb $(( ma2 - ma1 ))"
  else
    echo "mem_avail_delta_kb NA"
  fi
  local minage=999999
  for (( i = 0; i < n; i++ )); do
    while IFS=$'\t' read -r pid _cpu name; do
      [[ "$pid" =~ ^[0-9]+$ ]] || continue
      [[ "${name:0:1}" == "[" ]] && continue
      [[ "$name" =~ $TOP_SKIP_RE ]] && continue
      local nm="${name%% *}"; [[ "$nm" =~ $TOP_SKIP_RE ]] && continue
      local a; a="$(ps_section "${f[$i]}" | awk -v p="$pid" '$1==p{print $2; exit}')"
      [[ -n "$a" ]] || continue
      local as; as="$(elapsed_to_s "$a")"; (( as >= 0 )) || continue
      (( as < minage )) && minage=$as
    done < <(top_batch2 "${f[$i]}" | awk 'NF>=12 && $1 ~ /^[0-9]+$/ {print $1"\t"$9"\t"$12}')
  done
  (( minage == 999999 )) && minage=NA
  echo "min_top_age_s $minage"

  for svc in surfaceflinger audioserver media.codec; do
    local mx=0 v
    for (( i = 0; i < n; i++ )); do
      v="$(top_batch2 "${f[$i]}" | awk -v want="$svc" '
        NF>=12 && $1 ~ /^[0-9]+$/ {for(j=12;j<=NF;j++){if($j==want){print $9; break}}}' | sort -n | tail -1)"
      [[ -n "$v" ]] || continue
      awk -v a="$v" -v b="$mx" 'BEGIN{exit !(a+0 > b+0)}' && mx="$v"
    done
    echo "cpu_${svc//./_}_max_pct $mx"
    echo "cpu_${svc//./_}_limit_pct $(svc_threshold "$svc")"
  done

  local c1 c2 drop
  c1="$(meta_of "$first" mem.Cached)"; c2="$(meta_of "$last" mem.Cached)"
  if [[ "$c1" =~ ^[0-9]+$ && "$c2" =~ ^[0-9]+$ ]] && (( c1 > 0 )); then
    drop="$(awk -v a="$c1" -v b="$c2" 'BEGIN{printf "%.1f", (a-b)*100/a}')"
  else drop="NA"; fi
  echo "cached_first_kb ${c1}"; echo "cached_last_kb ${c2}"; echo "cached_drop_pct $drop"

  local -a la=()
  for (( i = 0; i < n; i++ )); do
    local v; v="$(meta_of "${f[$i]}" loadavg.1min)"
    [[ "$v" =~ ^[0-9]+([.][0-9]+)?$ ]] && la+=("$v")
  done
  if (( ${#la[@]} >= 2 )); then
    echo "loadavg_series ${la[*]}"
    echo "loadavg_spread $(printf '%s\n' "${la[@]}" | awk 'NR==1{mn=$1;mx=$1}{if($1<mn)mn=$1;if($1>mx)mx=$1}END{printf "%.2f", mx-mn}')"
  else
    echo "loadavg_series NA"; echo "loadavg_spread NA"
  fi
}

# ---------------------------------------------------------------------------
# --eval-raw：对已采集的 roundN.txt 重放门禁（不碰设备）
#   用途：① 门禁回归自测（历史脏窗口必须仍被判 DIRTY）
#         ② 把 DIRTY 证据长期留档，不必每次重跑真机
# ---------------------------------------------------------------------------
if [[ -n "$EVAL_RAW" ]]; then
  [[ -d "$EVAL_RAW" ]] || die "eval-raw 目录不存在: $EVAL_RAW"
  mapfile -t RF < <(ls -1 "$EVAL_RAW"/round*.txt 2>/dev/null | sort -V)
  (( ${#RF[@]} >= 1 )) || die "eval-raw: $EVAL_RAW 里没有 roundN.txt"
  log "eval-raw: 重放 ${#RF[@]} 个采样文件 <- $EVAL_RAW"
  mapfile -t ER < <(gate_eval "${RF[@]}" | awk '!seen[$0]++')
  gate_report "${RF[@]}" > "$OUTDIR/eval-raw-$TS.gate.txt" 2>/dev/null || true
  if (( ${#ER[@]} > 0 )); then
    printf '%s\n' "${ER[@]}" > "$OUTDIR/eval-raw-$TS.dirty-reasons.txt"
    for rsn in "${ER[@]}"; do log "  - $rsn"; done
    {
      echo "verdict DIRTY"
      printf '%s\n' "${ER[@]}"
    } >> "$OUTDIR/eval-raw-$TS.gate.txt"
    log "eval-raw: verdict DIRTY（证据 $OUTDIR/eval-raw-$TS.*）"
    exit 2
  fi
  {
    echo "verdict CLEAN"
    echo ""
  } >> "$OUTDIR/eval-raw-$TS.gate.txt"
  log "eval-raw: verdict CLEAN（未见门禁命中）"
  exit 0
fi

# ---------------------------------------------------------------------------
# optional: wait for a clean (idle) window before measuring
# ---------------------------------------------------------------------------
if (( WAIT_IDLE )); then
  log "wait-idle: 最多等 ${WAIT_IDLE_MAX}s 的干净窗口（每 ${WAIT_IDLE_STEP}s 探一次）"
  waited=0; found=0
  while (( waited <= WAIT_IDLE_MAX )); do
    p1="$OUTDIR/.probe1.raw"; p2="$OUTDIR/.probe2.raw"
    timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$DEVICE_SAMPLE" > "$p1" 2>&1 || true
    sleep 5
    timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$DEVICE_SAMPLE" > "$p2" 2>&1 || true
    mapfile -t PREASONS < <(gate_eval "$p1" "$p2")
    rm -f -- "$p1" "$p2"
    if (( ${#PREASONS[@]} == 0 )); then found=1; break; fi
    log "wait-idle: 仍不干净（${PREASONS[0]}），继续等"
    sleep "$WAIT_IDLE_STEP"
    waited=$(( waited + WAIT_IDLE_STEP + 5 ))
  done
  if (( ! found )); then
    log "wait-idle: ${WAIT_IDLE_MAX}s 内没等到干净窗口，放弃本次测量（不写入 latest）"
    exit 3
  fi
  log "wait-idle: 干净窗口已就绪（已等 ~${waited}s）"
fi

declare -a ROUND_FILE=()
for (( r = 1; r <= ROUNDS; r++ )); do
  f="$OUTDIR/.round-$LABEL-$r.raw"
  if ! timeout "$STEP_TIMEOUT" "$ADB_BIN" -s "$SERIAL" shell "$DEVICE_SAMPLE" > "$f" 2>&1; then
    log "WARN round $r 采集失败（继续）"
    COUNT_FAIL=$((COUNT_FAIL + 1))
  fi
  lines="$(wc -l < "$f" | tr -d ' ')"
  log "round $r: $lines lines"
  ROUND_FILE[$r]="$f"
  if (( r < ROUNDS && INTERVAL > 0 )); then
    log "sleep ${INTERVAL}s"
    sleep "$INTERVAL"
  fi
done


# ---------------------------------------------------------------------------
# dirty-window gate on the collected rounds
# ---------------------------------------------------------------------------
DIRTY=0
mapfile -t GATE_REASONS < <(gate_eval "${ROUND_FILE[@]}" | awk '!seen[$0]++')
if (( ${#GATE_REASONS[@]} > 0 )); then
  DIRTY=1
  OUT="${OUTDIR}/bench-$LABEL-$TS.DIRTY.tsv"
  LATEST=""
  log "verdict: DIRTY — 本窗口数据不可用于对比"
  for rsn in "${GATE_REASONS[@]}"; do log "  - $rsn"; done
  printf '%s\n' "${GATE_REASONS[@]}" > "$OUTDIR/bench-$LABEL-$TS.dirty-reasons.txt"
else
  log "verdict: CLEAN — 6 项门禁全过"
fi

declare -a KEYS=()
if [[ -n "${ROUND_FILE[1]:-}" ]]; then
  while IFS=' ' read -r k _v; do KEYS+=("$k"); done < <(extract_kv "${ROUND_FILE[1]}" | awk '{print $1}')
  KEYS=($(printf '%s\n' "${KEYS[@]}" | awk '!seen[$0]++'))
fi

# 某个指标的三轮中位（头部生态位标签用）
med_key() {
  local -a vs=()
  for (( r = 1; r <= ROUNDS; r++ )); do
    vs+=("$(value_of "$1" "${ROUND_FILE[$r]}")")
  done
  median_of "$ROUNDS" "${vs[@]}"
}

# ---------------------------------------------------------------------------
# emit tsv
# ---------------------------------------------------------------------------
{
  printf '# label: %s\n' "$LABEL"
  printf '# serial: %s\n' "$SERIAL"
  printf '# date: %s\n' "$(date -Is)"
  printf '# rounds: %s  interval_s: %s\n' "$ROUNDS" "$INTERVAL"
  printf '# regime procs=%s zram_used_b=%s pswpin=%s loadavg=%s\n' \
    "$(med_key procs)" "$(med_key zram.mem_used_total)" \
    "$(med_key vm.pswpin)" "$(med_key loadavg.1min)"
  printf '# regime_note: 生态位标签 = procs/zram/pswpin/loadavg；仅限同态对照，不可跨态相减\n'
  printf 'metric'
  for (( r = 1; r <= ROUNDS; r++ )); do printf '\tr%s' "$r"; done
  printf '\tmedian\n'

  for key in "${KEYS[@]}"; do
    vals=()
    for (( r = 1; r <= ROUNDS; r++ )); do
      vals+=("$(value_of "$key" "${ROUND_FILE[$r]}")")
    done
    med="$(median_of "$ROUNDS" "${vals[@]}")"
    printf '%s' "$key"
    for v in "${vals[@]}"; do printf '\t%s' "$v"; done
    printf '\t%s\n' "$med"
  done
} > "$OUT"

gate_report "${ROUND_FILE[@]}" > "${OUTDIR}/bench-$LABEL-$TS.gate.txt" || true
{
  echo "verdict $([[ $DIRTY -eq 1 ]] && echo DIRTY || echo CLEAN)"
  printf '%s
' "${GATE_REASONS[@]:-}"
} >> "${OUTDIR}/bench-$LABEL-$TS.gate.txt"

if (( ! DIRTY )); then
  cp -f "$OUT" "$LATEST"
fi

# ---------------------------------------------------------------------------
# side files: PSS top10 and top output per round
# ---------------------------------------------------------------------------
for (( r = 1; r <= ROUNDS; r++ )); do
  sed -n '/---PSS_TOP---/,/---TOP---/p' "${ROUND_FILE[$r]}" \
    | sed '1d;$d' > "$OUTDIR/bench-$LABEL-$TS.pss-top$r.txt"
  sed -n '/---TOP---/,$p' "${ROUND_FILE[$r]}" | sed '1d' \
    > "$OUTDIR/bench-$LABEL-$TS.top$r.txt"
done

# keep raw rounds for auditing, then drop the temp copies
mkdir -p -- "$OUTDIR/raw-$TS"
for (( r = 1; r <= ROUNDS; r++ )); do
  mv -f "${ROUND_FILE[$r]}" "$OUTDIR/raw-$TS/round$r.txt"
done

log "written: $OUT"
log "latest : $LATEST"
log "raw    : $OUTDIR/raw-$TS"

(( COUNT_FAIL == 0 )) || exit 1
(( DIRTY == 0 )) || exit 2
exit 0
