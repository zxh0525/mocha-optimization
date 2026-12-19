#!/system/bin/sh
# Phase 5 冷启动验证。只对不在前台使用的 app 做 force-stop。
# 用法：sh verify-phase5.sh [baseline|after]
# 输出：/data/local/tmp/phase5-verify.log
# 注意：不会动相册（用户可能正在用）、不动 systemui/输入法（不能 am start）

LOG=/data/local/tmp/phase5-verify.log
TAG="${1:-run}"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$LOG"; }

dexopt_status() {
  dumpsys package dexopt 2>/dev/null | grep -A2 "^  \[$1\]$" | grep -oE "status=[a-z-]+" | head -1
}

# 冷启动一次，输出 TotalTime
cold_start() {
  pkg="$1"; act="$2"
  am force-stop "$pkg" 2>/dev/null
  sleep 2
  r=$(am start -W -n "$act" 2>&1)
  tt=$(echo "$r" | awk '/TotalTime:/ {print $2}')
  wt=$(echo "$r" | awk '/WaitTime:/ {print $2}')
  echo "${tt:--} ${wt:--}"
}

measure() {
  pkg="$1"; act="$2"
  st=$(dexopt_status "$pkg")
  vals=""
  for i in 1 2 3; do
    set -- $(cold_start "$pkg" "$act")
    vals="$vals $1"
    sleep 3
  done
  log "$TAG | $pkg | $st | TotalTime(ms):$vals"
}

log "===== $TAG START ====="

# 设置
measure com.android.settings com.android.settings/.Settings
# 浏览器
measure foundation.e.browser foundation.e.browser/com.google.android.apps.chrome.Main
# Launcher（HOME intent，无 launcher activity）
if [ "$TAG" = "after" ]; then
  am force-stop foundation.e.blisslauncher 2>/dev/null
  sleep 2
  r=$(am start -W -a android.intent.action.MAIN -c android.intent.category.HOME 2>&1)
  tt=$(echo "$r" | awk '/TotalTime:/ {print $2}')
  log "$TAG | foundation.e.blisslauncher | $(dexopt_status foundation.e.blisslauncher) | TotalTime(ms): ${tt:--}"
fi

# 档位快照（不启动，只查）
for p in foundation.e.blisslauncher com.android.systemui com.android.inputmethod.latin \
         com.android.settings foundation.e.browser com.android.webview \
         com.android.gallery3d com.android.launcher3; do
  log "$TAG | STATUS $p = $(dexopt_status "$p")"
done

log "===== $TAG END ====="
