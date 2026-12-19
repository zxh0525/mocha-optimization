#!/system/bin/sh
# 单核短促突发升频测试：每次起一个 200ms 的忙等，立即读 cpu0 频率
# 统计有多少次跨过 1.53GHz / 1.73GHz 门槛
LABEL="$1"
OUT=/data/local/tmp/burst-$LABEL.txt
: > "$OUT"
i=0
while [ $i -lt 30 ]; do
  ( while : ; do : ; done ) & P=$!
  sleep 0.2
  F=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)
  echo "$F" >> "$OUT"
  kill -9 "$P" 2>/dev/null
  wait 2>/dev/null
  sleep 0.8
  i=$((i+1))
done
awk -v L="$LABEL" '
{ n++; s+=$1; if($1>=1530000) a++; if($1>=1734000) b++; if($1>mx)mx=$1; if(mn==0||$1<mn)mn=$1 }
END{
  printf "--- %s ---\n", L
  printf "  n=%d  平均=%.0f kHz  最高=%d  最低=%d\n", n, s/n, mx, mn
  printf "  跨过 1.53GHz: %d/%d (%.0f%%)\n", a, n, 100*a/n
  printf "  跨过 1.73GHz: %d/%d (%.0f%%)\n", b, n, 100*b/n
}' "$OUT"
