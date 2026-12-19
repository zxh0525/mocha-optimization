#!/bin/bash
# 一键判断设备到了哪一层：上电 / bootloader(fastboot) / Android(adb)
# 用法: ./detect-layer.sh          单次检测
#       ./detect-layer.sh --watch N   每 10 秒一次，共 N 次
probe() {
  local t; t=$(date +%H:%M:%S)
  local usb adb_d fb_d
  usb=$(lsusb 2>/dev/null | grep -iE "0955|nvidia" | head -3)
  adb_d=$(timeout 10 adb devices 2>/dev/null | awk '/device$|unauthorized|offline/{print}' | head -3)
  fb_d=$(timeout 10 fastboot devices 2>/dev/null | head -3)
  echo "── $t ────────────────"
  if [ -n "$usb" ];   then echo "  USB  : $usb"; else echo "  USB  : 无 NVIDIA 设备（没上电 / 线断 / 口坏）"; fi
  if [ -n "$adb_d" ]; then echo "  ADB  : $adb_d"; else echo "  ADB  : 无"; fi
  if [ -n "$fb_d" ];  then echo "  FASTB: $fb_d"; else echo "  FASTB: 无"; fi
  if   [ -n "$adb_d" ]; then echo "  → 层：Android 已起来（adb 可用）"
  elif [ -n "$fb_d" ];  then echo "  → 层：bootloader / fastboot（系统没起，但设备活着）"
  elif [ -n "$usb" ];   then echo "  → 层：USB 有设备但 adb/fastboot 都不应答（可能 bootloader 菜单 / RCM / 权限不足）"
  else                      echo "  → 层：宿主看不到设备（未上电或充电中）"
  fi
}
if [ "${1:-}" = "--watch" ]; then
  n=${2:-30}
  for i in $(seq 1 "$n"); do probe; sleep 10; done
else
  probe
fi
