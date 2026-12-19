#!/system/bin/sh
# nvmap-watch.sh - sample nvmap usage after boot to catch the composer crash window.
# Usage: nvmap-watch.sh [duration_seconds] [interval_seconds]
# Log:   /data/local/tmp/nvmap-watch.log  (daily rotate, never overwritten)

DUR=${1:-900}      # default 15 min, covers the 8 min post-boot churn window
INT=${2:-5}
DELAY=${3:-0}      # wait before first sample (window starts ~2 min after boot)
BASE=/data/local/tmp/nvmap-watch
LOG=${BASE}.log
DIR=/d/nvmap/iovmm/allocations

# daily rotation: log -> log.<date> when the day changes
rotate() {
    _d=$(date +%Y%m%d)
    _last=$(cat ${BASE}.day 2>/dev/null)
    if [ "$_d" != "$_last" ]; then
        [ -s "$LOG" ] && mv -f "$LOG" "${LOG}.${_last:-old}"
        echo "$_d" > ${BASE}.day
    fi
}

[ -r "$DIR" ] || { echo "$(date '+%m-%d %H:%M:%S') ERROR $DIR unreadable" >> "$LOG"; exit 1; }

rotate
[ "$DELAY" -gt 0 ] && sleep "$DELAY"
BOOTID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
echo "=== start boot_id=$BOOTID dur=${DUR}s int=${INT}s ===" >> "$LOG"

# header
echo "# ts | uptime | NvMapMemFree_kB | composer_pid | client:size(KB) ..." >> "$LOG"

END=$(( DUR / INT ))
i=0
while [ "$i" -lt "$END" ]; do
    TS=$(date '+%m-%d %H:%M:%S')
    UP=$(cut -d. -f1 /proc/uptime)
    FREE=$(awk '/NvMapMemFree/{print $2}' /proc/meminfo)
    COMP=$(pidof android.hardware.graphics.composer@2.1-service 2>/dev/null)
    CLIENTS=$(awk '$1=="user" && $4 ~ /K$/ {printf "%s:%s ", $2, $4}' "$DIR" 2>/dev/null)
    echo "$TS | ${UP}s | ${FREE} | ${COMP:-none} | $CLIENTS" >> "$LOG"
    i=$(( i + 1 ))
    sleep "$INT"
done

echo "=== end boot_id=$BOOTID uptime=$(cut -d. -f1 /proc/uptime)s ===" >> "$LOG"
