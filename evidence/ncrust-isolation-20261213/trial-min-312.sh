#!/bin/sh
set -eu
S="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
adb -s "$S" shell 'echo 312000 > /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq; cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq'
