# Phase 1 采集摘要

- 时间：2026-11-28T00:01:53+08:00
- 设备：<serial>
- 输出目录：`evidence/diag-20261128-0001`
- root：1
- 成功 / 失败 / 跳过 / 干跑：85 / 0 / 0 / 0

| # | 项目 | rc | 行数 | 命令 |
|---|---|---|---|---|
| 1 | sys.build-props | 0 | 129 | `getprop \| grep -E "ro\.(build\|product\|system\|vendor\|odm\|board\|boot\|hardware\|debuggable\|secure\|adb)\." \| sort` |
| 2 | sys.kernel | 0 | 5 | `uname -a; echo "---"; cat /proc/version; echo "---"; cat /proc/cmdline` |
| 3 | sys.kernel-config | 0 | 4547 | `if [ -r /proc/config.gz ]; then gunzip -c /proc/config.gz 2>/dev/null \|\| zcat /proc/config.gz 2>/dev/null \|\| echo CANNOT_DECOMPRESS; else echo NO_PROC_CONFIG_GZ; fi` |
| 4 | sys.security-patch | 0 | 5 | `getprop ro.build.version.security_patch; getprop ro.vendor.build.security_patch; getprop ro.build.version.release; getprop ro.build.version.sdk; getprop ro.build.version.incremental` |
| 5 | sys.root-and-debug | 0 | 9 | `id; echo "---"; command -v su \|\| echo "no su in PATH"; echo "---"; ls -l /system/bin/su /system/xbin/su /sbin/su 2>/dev/null; echo "---"; getprop ro.debuggable; getprop ro.secure; getprop ro.adb.secure; getprop service.adb.root` |
| 6 | sys.bootloader | 0 | 6 | `getprop ro.bootloader; getprop ro.boot.verifiedbootstate; getprop ro.boot.flash.locked; getprop ro.boot.veritymode; getprop ro.boot.vbmeta.device_state; getprop ro.boot.hardware` |
| 7 | sys.partitions | 0 | 67 | `cat /proc/partitions; echo "--- by-name ---"; ls -l /dev/block/bootdevice/by-name 2>/dev/null \|\| ls -l /dev/block/by-name 2>/dev/null \|\| echo NO_BY_NAME` |
| 8 | sys.mounts | 0 | 56 | `mount` |
| 9 | sys.df | 0 | 10 | `df -h 2>/dev/null \|\| df` |
| 10 | sys.filesystems | 0 | 30 | `cat /proc/filesystems` |
| 11 | sys.props-all | 0 | 682 | `getprop` |
| 12 | sys.dmesg-spam | 0 | 25 | `dmesg \| sed -e "s/^\^*\] //" \| sort \| uniq -c \| sort -rn \| head -n 25` |
| 13 | sys.dmesg-errors | 0 | 42 | `dmesg \| grep -iE "error\|fail\|timeout\|throttl\|thermal\|undervolt\|watchdog\|panic\|oom" \| tail -n 120` |
| 14 | sys.dmesg-tail | 0 | 80 | `dmesg \| tail -n 80` |
| 15 | cpu.online | 0 | 7 | `echo "online  = $(cat /sys/devices/system/cpu/online)"; echo "present = $(cat /sys/devices/system/cpu/present)"; echo "possible= $(cat /sys/devices/system/cpu/possible)"; for i in 0 1 2 3 4 5 6 7; do f=/sys/devices/system/cpu/cpu$i/online; [ -e "$f" ] && echo "cpu$i online=$(cat $f)"; done; true` |
| 16 | cpu.freq-now | 0 | 9 | `for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq; do [ -e "$f" ] && echo "$f=$(cat $f)"; done; echo "--- cpuinfo_cur_freq ---"; for f in /sys/devices/system/cpu/cpu*/cpufreq/cpuinfo_cur_freq; do [ -e "$f" ] && echo "$f=$(cat $f 2>/dev/null)"; done` |
| 17 | cpu.freq-policy | 0 | 32 | `for d in /sys/devices/system/cpu/cpu*/cpufreq; do echo "== $d"; for k in scaling_driver scaling_governor scaling_min_freq scaling_max_freq cpuinfo_min_freq cpuinfo_max_freq available_governors available_frequencies related_cpus; do [ -e "$d/$k" ] && echo "$k=$(cat $d/$k 2>/dev/null)"; done; done` |
| 18 | cpu.load | 0 | 9 | `cat /proc/loadavg; echo "--- uptime ---"; cat /proc/uptime; echo "--- stat ---"; head -n 5 /proc/stat` |
| 19 | cpu.top | 0 | 45 | `top -b -n 1 \| head -n 45` |
| 20 | cpu.ps | 0 | 120 | `ps -A -o PID,PPID,USER,STAT,RSS,NAME \| head -n 120` |
| 21 | cpu.kernel-threads | 0 | 60 | `ps -A -o PID,NAME \| grep -E "kworker\|ksoftirqd\|irq/\|migration\|rcu_\|kcompactd\|kswapd" \| head -n 60` |
| 22 | cpu.thermal-zones | 0 | 8 | `for z in /sys/class/thermal/thermal_zone*; do echo "$z\|$(cat $z/type 2>/dev/null)\|$(cat $z/temp 2>/dev/null)"; done` |
| 23 | cpu.cooling-devices | 0 | 20 | `for c in /sys/class/thermal/cooling_device*; do echo "$c\|$(cat $c/type 2>/dev/null)\|cur=$(cat $c/cur_state 2>/dev/null)\|max=$(cat $c/max_state 2>/dev/null)"; done` |
| 24 | cpu.cpuidle | 0 | 3 | `for s in /sys/devices/system/cpu/cpu0/cpuidle/state*; do echo "$s\|$(cat $s/name 2>/dev/null)\|usage=$(cat $s/usage 2>/dev/null)\|time=$(cat $s/time 2>/dev/null)"; done` |
| 25 | cpu.interrupts | 0 | 90 | `head -n 90 /proc/interrupts` |
| 26 | cpu.sched-sysctl | 0 | 15 | `for f in /proc/sys/kernel/sched_*; do echo "$f=$(cat $f 2>/dev/null)"; done` |
| 27 | cpu.power-hints | 0 | 6 | `for f in /sys/devices/system/cpu/cpu0/cpufreq/*boost* /sys/module/cpu_tegra/parameters/* /sys/devices/system/cpu/cpu*/online; do [ -e "$f" ] && echo "$f=$(cat $f 2>/dev/null)"; done` |
| 28 | gpu.props | 0 | 23 | `getprop \| grep -i -E "gpu\|egl\|opengl\|vulkan\|hwcomposer\|gralloc\|surfaceflinger\|debug\.hwui\|debug\.egl\|ro\.hardware" \| sort` |
| 29 | gpu.sf-version | 0 | 1277 | `dumpsys SurfaceFlinger --version 2>/dev/null; echo "---"; dumpsys SurfaceFlinger \| head -n 140` |
| 30 | gpu.sf-composition | 0 | 80 | `dumpsys SurfaceFlinger \| grep -i -E "composition\|hwc\|hardware composer\|gles\|rendere ngine\|renderengine\|vsync\|refresh\|density\|xres\|yres" \| head -n 80` |
| 31 | gpu.sf-layers | 0 | 57 | `dumpsys SurfaceFlinger --list 2>/dev/null \| head -n 80` |
| 32 | gpu.sf-latency | 0 | 129 | `dumpsys SurfaceFlinger --latency 2>/dev/null \| head -n 140` |
| 33 | gpu.display | 0 | 220 | `dumpsys display \| head -n 220` |
| 34 | gpu.gfxinfo | 0 | 141 | `dumpsys gfxinfo \| head -n 140` |
| 35 | gpu.devfreq | 0 | 12 | `for d in /sys/class/devfreq/*; do echo "== $d"; for k in name cur_freq min_freq max_freq available_frequencies governor; do [ -e "$d/$k" ] && echo "$k=$(cat $d/$k 2>/dev/null)"; done; done` |
| 36 | gpu.tegra-nodes | 0 | 60 | `ls /sys/kernel/debug/clock/ 2>/dev/null \| head -n 40; echo "--- gpu rate ---"; cat /sys/kernel/debug/clock/gpu/rate 2>/dev/null; echo "--- gpu dev ---"; ls /sys/devices/platform/gpu.0 2>/dev/null; ls /sys/devices/platform/host1x 2>/dev/null \| head -n 30` |
| 37 | gpu.egl-libs | 0 | 46 | `ls -l /vendor/lib/egl 2>/dev/null; echo "--- system ---"; ls -l /system/lib/egl 2>/dev/null; echo "--- vendor/lib ---"; ls -l /vendor/lib/libEGL* /vendor/lib/libGLES* /vendor/lib/libnv* 2>/dev/null \| head -n 40` |
| 38 | gpu.hwui-settings | 0 | 9 | `getprop debug.hwui.renderer; getprop debug.hwui.profile; getprop debug.hwui.show_dirty_regions; getprop debug.egl.hw; getprop debug.egl.profiler; getprop ro.hardware.hwcomposer; getprop ro.hardware.egl; getprop ro.opengles.version; getprop ro.hardware.vulkan` |
| 39 | gpu.surfaceflinger-procs | 0 | 2 | `ps -A -o PID,STAT,RSS,NAME \| grep -E "surfaceflinger\|composer\|gralloc\|hwc" ` |
| 40 | gpu.frame-stats | 0 | 1 | `dumpsys SurfaceFlinger --latency 2>/dev/null \| awk "NR>1 && NF==3 {d=\$2-\$1; if (d>=0) {n++; s+=d; if (d>max) max=d}} END {if (n) printf \"frames=%d avg=%.2fms max=%.2fms\n\", n, s/n/1e6, max/1e6; else print \"no latency data\"}"` |
| 41 | mem.meminfo | 0 | 47 | `cat /proc/meminfo; echo "--- swaps ---"; cat /proc/swaps; echo "--- free ---"; free 2>/dev/null \|\| echo "free unavailable"` |
| 42 | mem.zram | 0 | 10 | `for z in /sys/block/zram*; do echo "== $z"; for k in disksize mem_used_total mem_used_max comp_algorithm orig_data_size compr_data_size num_reads num_writes; do [ -e "$z/$k" ] && echo "$k=$(cat $z/$k 2>/dev/null)"; done; done; echo "--- props ---"; getprop \| grep -i -E "zram\|swap" \|\| true` |
| 43 | mem.pressure | 0 | 26 | `cat /proc/pressure/memory 2>/dev/null \|\| echo "NO_PSI"; echo "--- vmstat ---"; cat /proc/vmstat \| grep -E "pgscan\|pgsteal\|pswpin\|pswpout\|oom_kill\|allocstall\|compact\|nr_free_pages\|nr_file_pages"` |
| 44 | mem.lmkd | 0 | 51 | `getprop \| grep -i -E "lmk\|lowmemory"; echo "--- lru ---"; dumpsys activity lru 2>/dev/null \| head -n 80` |
| 45 | mem.oom-dmesg | 0 | 0 | `dmesg \| grep -i -E "lowmemorykiller\|out of memory\|oom-kill\|Killed process" \| tail -n 60` |
| 46 | mem.meminfo-summary | 0 | 121 | `dumpsys meminfo \| head -n 120` |
| 47 | mem.meminfo-procs | 0 | 96 | `dumpsys meminfo \| sed -n "/Total PSS by process/,/Total PSS by OOM/p" \| head -n 120` |
| 48 | mem.art | 0 | 32 | `getprop \| grep -E "dalvik\.vm\|art\.\|pm\.dexopt" \| sort` |
| 49 | mem.processes | 0 | 201 | `dumpsys activity processes \| head -n 200` |
| 50 | mem.activity-lru-full | 0 | 35 | `dumpsys activity lru \| head -n 40` |
| 51 | sto.block-devices | 0 | 66 | `ls -l /dev/block/mmcblk* 2>/dev/null; echo "--- partitions ---"; cat /proc/partitions` |
| 52 | sto.emmc-health | 0 | 9 | `for f in name manfid oemid serial date fwrev hwrev life_time pre_eol_info; do echo "$f=$(cat /sys/block/mmcblk0/device/$f 2>/dev/null)"; done` |
| 53 | sto.emmc-identity | 0 | 3 | `for f in cid csd type; do echo "$f=$(cat /sys/block/mmcblk0/device/$f 2>/dev/null)"; done` |
| 54 | sto.queue | 0 | 9 | `for k in scheduler nr_requests read_ahead_kb rotational discard_max_bytes max_sectors_kb nomerges rq_affinity; do echo "mmcblk0/$k=$(cat /sys/block/mmcblk0/queue/$k 2>/dev/null)"; done; echo "--- partitions ---"; for p in /sys/block/mmcblk0/mmcblk0p*/queue/scheduler; do [ -e "$p" ] && echo "$p=$(cat $p)"; done; true` |
| 55 | sto.df | 0 | 10 | `df -h 2>/dev/null \|\| df` |
| 56 | sto.fs-mounts | 0 | 26 | `mount \| grep -E "ext4\|f2fs\|vfat\|squashfs"` |
| 57 | sto.diskstats | 0 | 40 | `cat /proc/diskstats` |
| 58 | sto.storaged | 0 | 7 | `dumpsys storaged --threshold 0 2>/dev/null \| head -n 120` |
| 59 | sto.diskstats-sys | 0 | 5 | `dumpsys diskstats 2>/dev/null \| head -n 60` |
| 60 | sto.trim | 0 | 4 | `ls -l /system/bin/fstrim 2>/dev/null; getprop \| grep -i -E "discard\|trim"; cat /sys/block/mmcblk0/queue/discard_granularity 2>/dev/null` |
| 61 | sto.io-pressure | 0 | 9 | `cat /proc/pressure/io 2>/dev/null \|\| echo "NO_PSI_IO"; echo "--- vmstat io ---"; cat /proc/vmstat \| grep -E "pgpg\|nr_dirty\|nr_writeback"` |
| 62 | bg.packages-system | 0 | 195 | `pm list packages -s \| sort` |
| 63 | bg.packages-third | 0 | 1 | `pm list packages -3 \| sort` |
| 64 | bg.packages-disabled | 0 | 0 | `pm list packages -d \| sort` |
| 65 | bg.packages-all-count | 0 | 4 | `echo "system=$(pm list packages -s \| wc -l)"; echo "third=$(pm list packages -3 \| wc -l)"; echo "disabled=$(pm list packages -d \| wc -l)"; echo "total=$(pm list packages \| wc -l)"` |
| 66 | bg.services | 0 | 321 | `dumpsys activity services \| head -n 320` |
| 67 | bg.processes | 0 | 140 | `ps -A -o PID,PPID,USER,STAT,RSS,NAME \| grep -v -E "^\[\|NAME$" \| sort -k5 \| head -n 140` |
| 68 | bg.wakelocks | 0 | 58 | `dumpsys power \| grep -i -E "wake\|suspend\|mScreen\|mWakefulness" \| head -n 90` |
| 69 | bg.alarms | 0 | 141 | `dumpsys alarm \| head -n 140` |
| 70 | bg.jobscheduler | 0 | 161 | `dumpsys jobscheduler \| head -n 160` |
| 71 | bg.sync | 0 | 1 | `dumpsys sync \| head -n 90` |
| 72 | bg.microg | 0 | 55 | `pm list packages \| grep -i -E "microg\|google\|vending\|gsf" \| sort; echo "--- gms details ---"; dumpsys package com.google.android.gms 2>/dev/null \| head -n 50` |
| 73 | bg.eos-services | 0 | 44 | `pm list packages \| grep -i -E "foundation\|ecloud\|bliss\|e\.os\|eos" \| sort` |
| 74 | bg.netstats | 0 | 19 | `dumpsys netstats 2>/dev/null \| head -n 70` |
| 75 | bg.connectivity | 0 | 70 | `dumpsys connectivity 2>/dev/null \| head -n 70` |
| 76 | bg.boot-completed | 0 | 40 | `getprop \| grep -i -E "boot\|sys\.boot" \| sort \| head -n 40` |
| 77 | pwr.battery | 0 | 40 | `dumpsys battery; echo "--- power_supply ---"; for f in /sys/class/power_supply/*; do echo "== $f"; cat "$f/uevent" 2>/dev/null \| head -n 25; done` |
| 78 | pwr.thermal-service | 0 | 16 | `dumpsys thermalservice 2>/dev/null \| head -n 100` |
| 79 | pwr.suspend-state | 0 | 6 | `cat /sys/power/state 2>/dev/null; echo "--- autosleep ---"; cat /sys/power/autosleep 2>/dev/null; echo "--- pm_test ---"; cat /sys/power/pm_test 2>/dev/null; echo "--- pm_freeze_timeout ---"; cat /sys/power/pm_freeze_timeout 2>/dev/null; true` |
| 80 | pwr.wakeup-count | 0 | 1 | `timeout 5 cat /sys/power/wakeup_count 2>/dev/null \|\| echo READ_BLOCKED_OR_TIMEOUT; true` |
| 81 | pwr.suspend-stats | 0 | 34 | `cat /d/suspend_stats 2>/dev/null \| head -n 40 \|\| echo "no /d/suspend_stats"; cat /sys/kernel/debug/suspend_stats 2>/dev/null \| head -n 40 \|\| true` |
| 82 | pwr.wakeup-sources | 0 | 39 | `cat /sys/kernel/debug/wakeup_sources 2>/dev/null \| head -n 70` |
| 83 | pwr.deviceidle | 0 | 90 | `dumpsys deviceidle \| head -n 90` |
| 84 | pwr.batterystats | 0 | 240 | `dumpsys batterystats --charged 2>/dev/null \| head -n 240` |
| 85 | pwr.cpu-temp-sensors | 0 | 5 | `for z in /sys/class/thermal/thermal_zone*; do t=$(cat $z/type 2>/dev/null); case "$t" in *cpu*\|*CPU*\|*gpu*\|*GPU*\|*tsensor*\|*therm*) echo "$t=$(cat $z/temp 2>/dev/null)";; esac; done` |
