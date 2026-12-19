#!/system/bin/sh
# 界面参数：动画 0.5、关屏保、常亮 —— boot_completed 后执行一次，幂等。
# 这些值在 /data 里，重刷 system 会丢，所以每次开机补一次。

i=0
while [ $i -lt 30 ]; do
    settings get system window_animation_scale >/dev/null 2>&1 && break
    i=$((i+1)); sleep 2
done

settings put system window_animation_scale 0.5
settings put system transition_animation_scale 0.5
settings put system animator_duration_scale 0.5
settings put secure screensaver_enabled 0
settings put system screen_off_timeout 1800000
settings put global stay_on_while_plugged_in 3

log -t ui-tune "applied: anim=0.5 screensaver=0 timeout=1800000 stayon=3" 2>/dev/null
