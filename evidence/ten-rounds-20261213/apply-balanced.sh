#!/bin/sh
set -eu
S="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
adb -s "$S" shell 'echo 70 > /sys/devices/system/cpu/cpufreq/interactive/go_hispeed_load'
adb -s "$S" shell 'echo 20000 > /sys/devices/system/cpu/cpufreq/interactive/above_hispeed_delay'
adb -s "$S" shell 'echo 20000 > /sys/devices/system/cpu/cpufreq/interactive/min_sample_time'
adb -s "$S" shell 'echo 1530000 > /sys/module/input_cfboost/parameters/boost_freq'
adb -s "$S" shell 'echo 120 > /sys/module/input_cfboost/parameters/boost_time'
adb -s "$S" shell 'echo 2 > /sys/module/input_cfboost/parameters/boost_cpus'
