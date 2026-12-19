#!/bin/bash
set -eu
export ANDROID_SERIAL="${ANDROID_SERIAL:-${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}}"
P=/sys/devices/system/cpu/cpu0/cpufreq
adb shell "getprop sys.boot_completed; cat /proc/sys/kernel/random/boot_id; uptime; ls -ln $P/scaling_min_freq; cat $P/scaling_min_freq $P/scaling_max_freq; dumpsys user|grep RUNNING; logcat -d -s MediaFloor:I|tail; dumpsys media_session|grep -E 'package=|state=PlaybackState'; sha256sum /system/etc/init/perf-tune.rc"
