#!/system/bin/sh
# 固定负载下的 CPU 频率采样。用法: freqtest.sh <label>
# 输出: /data/local/tmp/freq-<label>.txt 每行 "c0 c1 c2 c3"(kHz)
LABEL="$1"
OUT=/data/local/tmp/freq-$LABEL.txt
: > "$OUT"

# 4 个满核忙等
P=""
for i in 0 1 2 3; do
  ( while : ; do : ; done ) &
  P="$P $!"
done

i=0
while [ $i -lt 40 ]; do
  A=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)
  B=$(cat /sys/devices/system/cpu/cpu1/cpufreq/scaling_cur_freq 2>/dev/null)
  C=$(cat /sys/devices/system/cpu/cpu2/cpufreq/scaling_cur_freq 2>/dev/null)
  D=$(cat /sys/devices/system/cpu/cpu3/cpufreq/scaling_cur_freq 2>/dev/null)
  echo "$A $B $C $D" >> "$OUT"
  i=$((i+1))
  sleep 0.5
done

for pid in $P; do kill -9 "$pid" 2>/dev/null; done
wait 2>/dev/null

# 汇总
AWK='
{ n++; for(i=1;i<=4;i++){ s[i]+=$i; if($i>mx) mx=$i; if(mn==0||$i<mn) mn=$i }
       b0=($1>=1734000)?"hi":"lo"; hi[b0]++ }
END{ printf "  samples=%d\n", n
     for(i=1;i<=4;i++) printf "  cpu%d avg=%.0f kHz\n", i-1, s[i]/n
     printf "  max=%d kHz  min=%d kHz\n", mx, mn
     printf "  cpu0 >=1.73GHz 占比: %.0f%%\n", 100*hi["hi"]/(hi["hi"]+hi["lo"]) }
'
echo "--- $LABEL ---"
awk "$AWK" "$OUT"
