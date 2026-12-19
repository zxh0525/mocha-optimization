#!/system/bin/sh
# memguard.sh — 用户态内存守护
#
# 背景：本机内核 3.10.108 的 /proc/zoneinfo 布局与 lmkd 解析器不匹配，
#       lmkd 每 2-3 分钟解析失败一次（E lowmemorykiller: /proc/zoneinfo
#       parse error ×408），从未杀过任何进程。本脚本在应用层补这个缺口。
#
# 原则：只读 /proc/meminfo 与 dumpsys，唯一动作是 `am kill-all`。
#       不写 /system，不改任何系统参数，随时可停。
#
# 停：kill $(cat /data/local/tmp/memguard.pid)
#     或 touch /data/local/tmp/memguard.stop
#
# 部署：/data/local/tmp/memguard.sh (+ memguard.conf)
# 日志：/data/local/tmp/memguard.log

# 配置：优先 /system/etc（init 自启时用），回退 /data/local/tmp（手工运行时用）
CONF=/system/etc/memguard.conf
[ -r "$CONF" ] || CONF=/data/local/tmp/memguard.conf
LOG=/data/local/tmp/memguard.log
PIDF=/data/local/tmp/memguard.pid
STOPF=/data/local/tmp/memguard.stop

# ---- 默认参数（可被 memguard.conf 覆盖）----
# 触发依据：AnonPages（内存中的匿名页）。只有杀进程能放掉匿名页，
# page cache 内核自己会回收，所以不看 swap 已用量。
# 实测：空载稳定 ~224 MB，开机峰值 445 MB，压力态推算 ~870 MB。取 600 MB。
ANON_HIGH_KB=614400      # 600 MB
# 附加安全条件：MemFree 必须同时低于此值，防止异常场景误判
MEMFREE_HARD_KB=131072   # 128 MB
# 亮屏时的轮询间隔（秒）
INTERVAL=15
# 灭屏时的轮询间隔（秒），灭屏不回收，只拉长间隔省电
INTERVAL_SLEEP=60
# 两次回收之间的最小间隔（秒），防抖
COOLDOWN=120
# 1=只在亮屏时回收；0=不限制（不建议）
ONLY_AWAKE=1
# 心跳：每 N 轮记一行未触发时的水位，便于标定；0=关闭
HEARTBEAT_EVERY=20

[ -r "$CONF" ] && . "$CONF"

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

meminfo_field() {
  awk -v k="$1" '$1 == k":" { print $2; exit }' /proc/meminfo
}

swap_used_kb() {
  t=$(meminfo_field SwapTotal); f=$(meminfo_field SwapFree)
  [ -z "$t" ] && t=0
  [ -z "$f" ] && f=0
  echo $((t - f))
}

memfree_kb() {
  v=$(meminfo_field MemFree)
  echo "${v:-0}"
}

anon_kb() {
  v=$(meminfo_field AnonPages)
  echo "${v:-0}"
}

is_awake() {
  dumpsys power 2>/dev/null | grep -q 'mWakefulness=Awake'
}

# 输出 "<进程数> <swap合计kB> <rss合计kB>"，统计 AMS 里 procstate 为 cch 的进程
# 注意：dumpsys activity processes 会把 LRU 列表输出两遍，必须 sort -u 去重，
#       否则进程数和 swap 合计都会翻倍。
cached_stat() {
  dumpsys activity processes 2>/dev/null \
    | sed -n 's/^    Proc #[ 0-9]*: cch.*t: [0-9][0-9]* \([0-9][0-9]*\):.*/\1/p' \
    | sort -u \
    | while read -r pid; do
        awk '/^VmRSS:/ { r=$2 } /^VmSwap:/ { s=$2 } END { print (r?r:0)" "(s?s:0) }' \
          "/proc/$pid/status" 2>/dev/null
      done \
    | awk '{ n++; r+=$1; s+=$2 } END { print (n?n:0)" "(s?s:0)" "(r?r:0) }'
}

recycle() {
  b_swap=$(swap_used_kb)
  b_free=$(memfree_kb)
  b_anon=$(anon_kb)
  set -- $(cached_stat)
  b_cnt=$1; b_csw=$2
  log "TRIGGER anon=${b_anon}kB swap_used=${b_swap}kB memfree=${b_free}kB cached=${b_cnt}procs swap_in_cached=${b_csw}kB"
  am kill-all >>"$LOG" 2>&1
  sleep 3
  a_swap=$(swap_used_kb)
  a_free=$(memfree_kb)
  a_anon=$(anon_kb)
  set -- $(cached_stat)
  a_cnt=$1; a_csw=$2
  log "RECLAIM anon_delta=$((b_anon - a_anon))kB swap_delta=$((b_swap - a_swap))kB memfree_delta=$((a_free - b_free))kB cached=${b_cnt}->${a_cnt}procs swap_in_cached=${b_csw}->${a_csw}kB"
}

# ---- 单实例保护 ----
# 不能只看 pid 是否存在：进程被 kill 后 pidfile 会残留，pid 也可能被复用。
# 必须校验 cmdline 里确实是 memguard.sh，否则视为陈旧记录直接接管。
if [ -f "$PIDF" ]; then
  old=$(cat "$PIDF" 2>/dev/null)
  if [ -n "$old" ] && [ -r "/proc/$old/cmdline" ] && \
     tr '\0' ' ' < "/proc/$old/cmdline" 2>/dev/null | grep -q 'memguard\.sh'; then
    echo "memguard already running, pid=$old" >&2
    exit 1
  fi
  log "STALE pidfile pid=${old:-?} (process gone or pid reused), taking over"
fi
echo $$ > "$PIDF"
rm -f "$STOPF"

log "START pid=$$ anon_high=${ANON_HIGH_KB}kB memfree_hard=${MEMFREE_HARD_KB}kB interval=${INTERVAL}s interval_sleep=${INTERVAL_SLEEP}s cooldown=${COOLDOWN}s only_awake=${ONLY_AWAKE} heartbeat=${HEARTBEAT_EVERY}"

last_recycle=0
round=0

while :; do
  if [ -f "$STOPF" ]; then
    log "STOP flag=$STOPF"
    rm -f "$PIDF" "$STOPF"
    exit 0
  fi

  round=$((round + 1))

  if [ "$ONLY_AWAKE" = 1 ] && ! is_awake; then
    sleep "$INTERVAL_SLEEP"
    continue
  fi

  sw=$(swap_used_kb)
  mf=$(memfree_kb)
  anon=$(anon_kb)
  now=$(date +%s)

  if [ "$anon" -ge "$ANON_HIGH_KB" ] && [ "$mf" -le "$MEMFREE_HARD_KB" ]; then
    if [ $((now - last_recycle)) -ge "$COOLDOWN" ]; then
      recycle
      last_recycle=$now
    fi
  elif [ "$HEARTBEAT_EVERY" -gt 0 ] && [ $((round % HEARTBEAT_EVERY)) -eq 0 ]; then
    log "HEARTBEAT anon=${anon}kB memfree=${mf}kB swap_used=${sw}kB (no trigger)"
  fi

  sleep "$INTERVAL"
done
