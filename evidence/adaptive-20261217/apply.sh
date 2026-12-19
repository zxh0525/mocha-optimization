#!/bin/bash
set -eu
cd "$(dirname "$0")"
export ANDROID_SERIAL="${ANDROID_SERIAL:-${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}}"
R=/system/etc/init/perf-tune.rc
P=/sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq
old=dbb9c83da7adeb3b979c05736eb5b83016c7f6e0dca48827e02134ae9ef56034
new=764dfc8a1abb42537ce0c42746aabf223a27b83503288d91b66e00d3467f3c72
case "${1:-}" in
 install) before=$old; after=$new; src=new.rc; adb shell pm list packages -U io.littleai.launcher |grep 'uid:10071$' ;;
 rollback) before=$new; after=$old; src=old.rc ;;
 *) exit 2;;
esac
[ "$(adb shell sha256sum "$R"|awk '{print $1}')" = "$before" ]
[ "$(sha256sum "$src"|awk '{print $1}')" = "$after" ]
adb push "$src" /data/local/tmp/mocha-adaptive.rc
trap 'adb shell "sync; mount -o remount,ro /; mount |grep \"mmcblk0p26 on / \""' EXIT
adb remount
adb shell "set -e; cp /data/local/tmp/mocha-adaptive.rc $R.tmp; chown 0:0 $R.tmp; chmod 0644 $R.tmp; restorecon $R.tmp; mv $R.tmp $R; restorecon $R; ls -lZ $R; sha256sum $R"
[ "$(adb shell sha256sum "$R"|awk '{print $1}')" = "$after" ]
if [ "$1" = rollback ]; then
    adb shell "chown 1000:1000 $P && chmod 0664 $P && echo 312000 > $P && cat $P"
fi
