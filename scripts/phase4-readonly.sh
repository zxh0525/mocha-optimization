#!/system/bin/sh
# Phase 4 只读基线采集。只 cat/ls，不写任何 sysfs 节点。
# 用法：sh phase4-readonly.sh

echo "########## 元信息 ##########"
echo "采集时间: $(date '+%Y-%m-%d %H:%M:%S')"
echo "uptime: $(cat /proc/uptime)"
echo "build: $(getprop ro.build.display.id)"
echo "kernel: $(cat /proc/version)"
echo "boot: $(cat /proc/cmdline | tr ' ' '\n' | grep -E 'lp0_vec|mem=|androidboot.selinux' | tr '\n' ' ')"

echo ""
echo "########## 1. CPU ##########"
echo "--- processor / 核数 ---"
grep -E "^processor|^Hardware|^Revision|^Features" /proc/cpuinfo
echo "--- 拓扑 ---"
echo "possible=$(cat /sys/devices/system/cpu/possible 2>/dev/null)"
echo "present=$(cat /sys/devices/system/cpu/present 2>/dev/null)"
echo "online=$(cat /sys/devices/system/cpu/online 2>/dev/null)"
for c in /sys/devices/system/cpu/cpu[0-9]*; do
  [ -d "$c" ] || continue
  n=$(basename "$c")
  echo "[$n] online=$(cat "$c/online" 2>/dev/null || echo n/a)"
  if [ -d "$c/cpufreq" ]; then
    echo "  governor            = $(cat "$c/cpufreq/scaling_governor" 2>/dev/null)"
    echo "  available_governors = $(cat "$c/cpufreq/scaling_available_governors" 2>/dev/null)"
    echo "  scaling_min_freq    = $(cat "$c/cpufreq/scaling_min_freq" 2>/dev/null)"
    echo "  scaling_max_freq    = $(cat "$c/cpufreq/scaling_max_freq" 2>/dev/null)"
    echo "  scaling_cur_freq    = $(cat "$c/cpufreq/scaling_cur_freq" 2>/dev/null)"
    echo "  cpuinfo_min_freq    = $(cat "$c/cpufreq/cpuinfo_min_freq" 2>/dev/null)"
    echo "  cpuinfo_max_freq    = $(cat "$c/cpufreq/cpuinfo_max_freq" 2>/dev/null)"
    echo "  available_freqs     = $(cat "$c/cpufreq/scaling_available_frequencies" 2>/dev/null)"
    echo "  affected_cpus       = $(cat "$c/cpufreq/affected_cpus" 2>/dev/null)"
    echo "  boost               = $(cat "$c/cpufreq/boost" 2>/dev/null)"
  fi
done
echo "--- 各核当前频率 (kHZ) ---"
for c in /sys/devices/system/cpu/cpu[0-9]*/cpufreq; do
  [ -d "$c" ] || continue
  echo "$(echo $c | sed 's|/sys/devices/system/cpu/||;s|/cpufreq||') = $(cat $c/scaling_cur_freq 2>/dev/null)"
done
echo "--- interactive governor 参数（若存在）---"
for f in /sys/devices/system/cpu/cpufreq/interactive/*; do
  [ -f "$f" ] && echo "$(basename $f) = $(cat $f 2>/dev/null)"
done
echo "--- sched 可调项 (/proc/sys/kernel/sched_*) ---"
for f in /proc/sys/kernel/sched_*; do
  [ -f "$f" ] && echo "$(basename $f) = $(cat $f 2>/dev/null)"
done
echo "--- sched_features (需 debugfs) ---"
cat /sys/kernel/debug/sched_features 2>/dev/null || echo "(不可读)"
echo "--- cpu.rt_runtime / cpuctl ---"
echo "sched_rt_runtime_us = $(cat /proc/sys/kernel/sched_rt_runtime_us 2>/dev/null)"
echo "sched_rt_period_us  = $(cat /proc/sys/kernel/sched_rt_period_us 2>/dev/null)"
ls /dev/cpuctl 2>/dev/null && for d in /dev/cpuctl/*/; do
  echo "  $(basename $d) cpu.shares=$(cat $d/cpu.shares 2>/dev/null) rt_runtime=$(cat $d/cpu.rt_runtime_us 2>/dev/null)"
done

echo ""
echo "########## 2. GPU (kgsl-3d0) ##########"
K=/sys/class/kgsl/kgsl-3d0
if [ -d "$K" ]; then
  echo "--- 顶层文件 ---"
  for f in "$K"/*; do
    [ -f "$f" ] && echo "$(basename $f) = $(cat "$f" 2>/dev/null | head -c 200)"
  done
  echo "--- devfreq ---"
  D="$K/devfreq"
  if [ -d "$D" ]; then
    for f in governor available_governors cur_freq min_freq max_freq available_frequencies target_freq polling_interval trans_table; do
      [ -f "$D/$f" ] && echo "$f = $(cat "$D/$f" 2>/dev/null | head -c 400)"
    done
  fi
  echo "--- pwrlevel ---"
  for f in min_pwrlevel max_pwrlevel default_pwrlevel num_pwrlevels pwrlevel; do
    [ -f "$K/$f" ] && echo "$f = $(cat "$K/$f" 2>/dev/null)"
  done
else
  echo "(无 /sys/class/kgsl/kgsl-3d0)"
  ls -d /sys/class/kgsl/* 2>/dev/null
fi

echo ""
echo "########## 3. 温控 thermal ##########"
echo "--- thermal_zone ---"
for z in /sys/class/thermal/thermal_zone*; do
  [ -d "$z" ] || continue
  t=$(cat "$z/type" 2>/dev/null)
  tmp=$(cat "$z/temp" 2>/dev/null)
  mode=$(cat "$z/mode" 2>/dev/null)
  echo "[$(basename $z)] type=$t temp=$tmp mode=$mode"
  for tp in "$z"/trip_point_*_temp; do
    [ -f "$tp" ] && echo "    $(basename $tp) = $(cat $tp 2>/dev/null)"
  done
  for tp in "$z"/trip_point_*_type; do
    [ -f "$tp" ] && echo "    $(basename $tp) = $(cat $tp 2>/dev/null)"
  done
  for tp in "$z"/trip_point_*_hyst; do
    [ -f "$tp" ] && echo "    $(basename $tp) = $(cat $tp 2>/dev/null)"
  done
done
echo "--- cooling_device ---"
for c in /sys/class/thermal/cooling_device*; do
  [ -d "$c" ] || continue
  echo "[$(basename $c)] type=$(cat "$c/type" 2>/dev/null) cur=$(cat "$c/cur_state" 2>/dev/null) max=$(cat "$c/max_state" 2>/dev/null)"
done

echo ""
echo "########## 4. 存储 ##########"
echo "--- block 设备 ---"
for b in /sys/block/mmcblk* /sys/block/zram*; do
  [ -d "$b" ] || continue
  echo "[$(basename $b)] size=$(( $(cat $b/size 2>/dev/null) / 2 ))kB"
  if [ -d "$b/queue" ]; then
    for f in scheduler read_ahead_kb nr_requests rotational rq_affinity nomerges add_random iostats max_sectors_kb; do
      [ -f "$b/queue/$f" ] && echo "    $f = $(cat "$b/queue/$f" 2>/dev/null)"
    done
    echo "    iosched: $(ls $b/queue/iosched/ 2>/dev/null | tr '\n' ' ')"
    for f in "$b/queue/iosched"/*; do
      [ -f "$f" ] && echo "      $(basename $f) = $(cat $f 2>/dev/null)"
    done
  fi
done
echo "--- 挂载参数 ---"
mount | grep -E " / | /data | /system | /cache " | head -20
echo "--- fstab ---"
ls /fstab.* /vendor/etc/fstab.* /system/etc/fstab.* 2>/dev/null
cat /vendor/etc/fstab.* 2>/dev/null | grep -vE "^#|^$" | head -20

echo ""
echo "########## 5. zram 与 vm ##########"
echo "--- zram0 ---"
Z=/sys/block/zram0
if [ -d "$Z" ]; then
  for f in disksize comp_algorithm mem_used_total orig_data_size compr_data_size mem_limit mem_used_max num_reads num_writes zero_pages_saved; do
    [ -f "$Z/$f" ] && echo "$f = $(cat "$Z/$f" 2>/dev/null)"
  done
fi
echo "--- /proc/swaps ---"
cat /proc/swaps
echo "--- vm 可调项 (/proc/sys/vm/*) ---"
for f in /proc/sys/vm/*; do
  [ -f "$f" ] && echo "$(basename $f) = $(cat $f 2>/dev/null | tr '\n' ' ')"
done
echo "--- zram 参数 (block/zram0 之外) ---"
cat /sys/module/zram/parameters/* 2>/dev/null | head -20
ls /sys/module/zram/parameters/ 2>/dev/null

echo ""
echo "########## 6. 其他相关 ##########"
echo "--- 内存 ---"
grep -E "^(MemTotal|MemFree|MemAvailable|Cached|AnonPages|SwapTotal|SwapFree|Dirty|Writeback|Slab|SReclaimable|SUnreclaim|KernelStack|PageTables|Mapped):" /proc/meminfo
echo "--- lm 属性 ---"
getprop | grep -E "ro.lmk|ro.config.low_ram|dalvik.vm.heap|persist.sys.lmk" | head -20
echo "--- lowmemorykiller 模块 ---"
ls /sys/module/lowmemorykiller/parameters/ 2>/dev/null || echo "(无 lowmemorykiller 模块)"
cat /sys/module/lowmemorykiller/parameters/* 2>/dev/null
echo "--- 完 ---"
