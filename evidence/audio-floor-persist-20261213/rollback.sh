#!/bin/sh
set -eu
S="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
current=$(adb -s "$S" shell sha256sum /system/etc/init/perf-tune.rc | awk '{print $1}')
[ "$current" = "dbb9c83da7adeb3b979c05736eb5b83016c7f6e0dca48827e02134ae9ef56034" ] || { echo '当前配置已变更，停止自动覆盖；请人工核对。'; exit 1; }
adb -s "$S" remount
adb -s "$S" push 'evidence/audio-floor-persist-20261213/perf-tune.original.rc' /data/local/tmp/perf-tune-rollback.rc
adb -s "$S" shell 'set -e; cp /data/local/tmp/perf-tune-rollback.rc /system/etc/init/perf-tune.rc.rollback; chown 0:0 /system/etc/init/perf-tune.rc.rollback; chmod 0644 /system/etc/init/perf-tune.rc.rollback; restorecon /system/etc/init/perf-tune.rc.rollback; mv /system/etc/init/perf-tune.rc.rollback /system/etc/init/perf-tune.rc; restorecon /system/etc/init/perf-tune.rc; echo 204000 > /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq; sync; mount -o remount,ro /; cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq'
