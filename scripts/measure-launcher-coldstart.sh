#!/bin/bash
# 测 blisslauncher 冷启动：speed vs verify A/B，3 轮取中位数
# 前置：launcher 非前台（灭屏或已被别的 app 覆盖），否则拒绝执行
set -u
PKG=foundation.e.blisslauncher
ODEXX=/data/dalvik-cache/arm/system@priv-app@BlissLauncher@BlissLauncher.apk@classes.dex

fg=$(adb shell "dumpsys window | grep -E 'mCurrentFocus' | head -1")
case "$fg" in
  *"$PKG"*) echo "REFUSE: launcher 正在前台，不在用户前台杀进程"; exit 2;;
esac

cap=$(adb shell cat /sys/class/power_supply/battery/capacity | tr -d '\r')
[ "${cap:-0}" -lt 15 ] && { echo "REFUSE: 电量 ${cap}% < 15%"; exit 3; }

measure() {
  local label="$1"
  adb shell "am kill-all" >/dev/null 2>&1
  sleep 2
  local pid=$(adb shell pidof $PKG 2>/dev/null | tr -d '\r')
  if [ -n "$pid" ]; then
    echo "$label: WARN 进程未死(pid=$pid)，本轮数据无效"
    return
  fi
  for i in 1 2 3; do
    t=$(adb shell "am start -W -a android.intent.action.MAIN -c android.intent.category.HOME" 2>/dev/null | awk '/TotalTime/{print $2}')
    echo "$label round$i TotalTime=${t:-NA}ms"
    sleep 3
  done
}

echo "== A: speed =="
adb shell "dumpsys package dexopt | grep -A2 '$PKG'" | grep -o 'status=[a-z-]*'
measure speed

echo "== B: verify (基线) =="
adb shell "pm compile -m verify $PKG"
adb shell "dumpsys package dexopt | grep -A2 '$PKG'" | grep -o 'status=[a-z-]*'
measure verify

echo "== 还原 speed =="
adb shell "pm compile -m speed -f $PKG"
adb shell "dumpsys package dexopt | grep -A2 '$PKG'" | grep -o 'status=[a-z-]*'
adb shell "oatdump --oat-file='$ODEXX' 2>/dev/null | grep -E '^compiler-filter'"
