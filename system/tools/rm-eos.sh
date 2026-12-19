#!/bin/bash
# mocha 删除 /e/OS 组件 — 分批执行，每批删完必须重启验一次开机
# 用法: ./tools/rm-eos.sh list            # 只列清单不删
#       ./tools/rm-eos.sh 1              # 删第 1 批
#       ./tools/rm-eos.sh 1 --dry        # 只看第 1 批会删什么
S="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
ADB="adb -s $S"

B1="
/system/app/eDrive
/system/app/Mail
/system/app/WebCalendarManager
/system/app/Notes
/system/app/Tasks
/system/app/AccountManager
/system/app/Apps
/system/app/OpenKeychain
/system/app/PwaPlayer
"
B1_NAME="第1批 /e/OS 云服务与自带应用（无系统依赖，最安全）"

B2="
/system/priv-app/GmsCore
/system/priv-app/FakeStore
/system/priv-app/DroidGuard
/system/app/GsfProxy
/system/product/app/Browser
/system/app/Message
"
B2_NAME="第2批 microG 残留 + 浏览器(渲染异常) + 短信(平板不用)"

B3="
/system/priv-app/AdvancedPrivacy
"
B3_NAME="第3批 AdvancedPrivacy 203MB（体积最大，但与 Settings 有 UI 关联，需单独验）"

# Backgrounds 已确认可删: 它没有任何 Activity, 只声明 com.android.launcher3.action.PARTNER_CUSTOMIZATION
# 接收器, 只是给 Launcher3 提供附加壁纸资源。真正的壁纸选择器是
#   com.android.wallpaper -> /system/system_ext/priv-app/ThemePicker/ThemePicker.apk (不动)
# 且 android.intent.action.SET_WALLPAPER 解析到 com.android.gallery3d (不动)
# 所以删它不影响设置壁纸, 只少掉 LineageOS 自带那几套壁纸。
B4="
/system/priv-app/Seedvault
/system/app/MagicEarth
/system/app/Talkback
/product/app/Backgrounds
/system/app/EasterEgg
/system/app/Traceur
/system/app/OpenWeatherMapWeatherProvider
/system/priv-app/WeatherProvider
/system/product/overlay/mapsOverlay.apk
"
B4_NAME="第4批 可选应用（备份/地图/无障碍/壁纸资源/彩蛋/崩溃报告/天气）"

# 绝对不要删的，脚本里做保护
PROTECT="
BlissLauncher LatinIME PdfViewer Settings SystemUI SettingsProvider LineageParts
NetworkStack TelephonyProvider Telecom TrichromeLibrary BrowserWebView
PackageInstaller MediaProviderLegacy Shell
"

getvar() { case "$1" in 1) echo "$B1";; 2) echo "$B2";; 3) echo "$B3";; 4) echo "$B4";; esac; }
getname() { case "$1" in 1) echo "$B1_NAME";; 2) echo "$B2_NAME";; 3) echo "$B3_NAME";; 4) echo "$B4_NAME";; esac; }

if [ "$1" = "list" ] || [ -z "$1" ]; then
  for n in 1 2 3 4; do
    echo "=============== $(getname $n)"
    T=0
    for p in $(getvar $n); do
      SZ=$(timeout 10 $ADB shell "du -sm $p 2>/dev/null | cut -f1" 2>/dev/null | tr -dc 0-9)
      [ -z "$SZ" ] && SZ=0
      T=$((T+SZ))
      printf "  %6sMB  %s\n" "$SZ" "$p"
    done
    echo "  ---------------- 小计 ${T}MB"
  done
  echo
  echo "保护名单(不会删): $(echo $PROTECT | tr ' ' ' ')"
  exit 0
fi

N="$1"
DRY="$2"
LIST=$(getvar "$N")
if [ -z "$LIST" ]; then echo "批次不存在: $N (只有 1/2/3/4)"; exit 1; fi

echo "=============== $(getname $N)"
echo "--- 将删除 ---"
T=0
for p in $LIST; do
  B=$(basename "$p")
  for q in $PROTECT; do
    if [ "$B" = "$q" ]; then echo "!!! 拒绝: $p 在保护名单里"; exit 1; fi
  done
  SZ=$(timeout 10 $ADB shell "du -sm $p 2>/dev/null | cut -f1" 2>/dev/null | tr -dc 0-9)
  [ -z "$SZ" ] && { echo "  跳过(不存在): $p"; continue; }
  T=$((T+SZ))
  printf "  %6sMB  %s\n" "$SZ" "$p"
done
echo "  合计 ${T}MB"
[ "$DRY" = "--dry" ] && { echo "(--dry 未执行)"; exit 0; }

if [ "${FORCE:-0}" = "1" ]; then
  echo "FORCE=1，跳过确认"
else
  read -r -p "确认删除以上 ${T}MB? 输 yes 继续: " A
  [ "$A" = "yes" ] || { echo "取消"; exit 0; }
fi

echo "--- 挂载 /system rw ---"
timeout 20 $ADB shell 'mount -o rw,remount / 2>&1; mount | grep " / " | head -1'

echo "--- 删除 ---"
for p in $LIST; do
  timeout 20 $ADB shell "[ -e $p ] && rm -rf $p && echo \"已删 $p\" || echo \"跳过 $p\""
done

echo "--- 结果 ---"
for p in $LIST; do
  timeout 10 $ADB shell "[ -e $p ] && echo \"仍在 $p\" || echo \"已清 $p\""
done
echo "--- /system 剩余空间 ---"
timeout 10 $ADB shell 'df -h /system | tail -1'
echo
echo ">>> 现在重启验证: adb reboot   然后确认 sys.boot_completed=1 且桌面正常"
