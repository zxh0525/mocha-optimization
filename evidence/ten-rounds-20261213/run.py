import os
import subprocess,time,json,re,statistics
from pathlib import Path
out=Path(__file__).parent
serial=os.environ.get('ANDROID_SERIAL') or __import__('subprocess').check_output(['adb','get-serialno'],text=True).strip()
def shell(command,timeout=25):
    result=subprocess.run(['adb','-s',serial,'shell',command],text=True,capture_output=True,timeout=timeout)
    if result.returncode: raise RuntimeError(result.stderr+result.stdout)
    return result.stdout.strip()
knobs={
'go_hispeed_load':'/sys/devices/system/cpu/cpufreq/interactive/go_hispeed_load',
'above_hispeed_delay':'/sys/devices/system/cpu/cpufreq/interactive/above_hispeed_delay',
'min_sample_time':'/sys/devices/system/cpu/cpufreq/interactive/min_sample_time',
'boost_freq':'/sys/module/input_cfboost/parameters/boost_freq',
'boost_time':'/sys/module/input_cfboost/parameters/boost_time',
'boost_cpus':'/sys/module/input_cfboost/parameters/boost_cpus'}
original={key:shell('cat '+node) for key,node in knobs.items()}
(out/'original.json').write_text(json.dumps(original,indent=2))
subprocess.run(['adb','-s',serial,'pull','/system/etc/init/perf-tune.rc',str(out/'perf-tune-original.rc')],capture_output=True,check=True)
identity=shell('cat /proc/sys/kernel/random/boot_id; pidof system_server')
results={}
def save(): (out/'results.json').write_text(json.dumps(results,ensure_ascii=False,indent=2))
def finish(number,title,data):
    results[str(number)]={'title':title,'data':data};save();print(f'第 {number} 轮完成 {title}',flush=True)
def apply(values):
    for key,value in values.items():
        shell(f'echo {value} > {knobs[key]}')
        if shell('cat '+knobs[key])!=str(value):raise RuntimeError('readback '+key)
def safe():
    temp=int(shell('cat /sys/class/power_supply/battery/temp'))
    level=int(shell('cat /sys/class/power_supply/battery/capacity'))
    if temp>=420 or level<=15:raise RuntimeError(f'电池阈值 temp={temp} level={level}')
def residency():
    return dict(tuple(map(int,line.split())) for line in shell('cat /sys/devices/system/cpu/cpu0/cpufreq/stats/time_in_state').splitlines())
def idle():
    safe();a=residency();time.sleep(15);b=residency()
    delta={k:b[k]-a[k] for k in a};total=sum(delta.values())
    return {'time_in_state_delta':delta,'high_freq_fraction':sum(v for k,v in delta.items() if k>=1734000)/max(1,total),'battery_temp':shell('cat /sys/class/power_supply/battery/temp'),'battery_current_now':shell('cat /sys/class/power_supply/battery/current_now')}
def launches():
    samples=[]
    for _ in range(5):
        safe()
        shell('am force-stop com.android.settings')
        raw=shell('am start -W -n com.android.settings/.homepage.SettingsHomepageActivity')
        match=re.search(r'TotalTime: (\d+)',raw)
        if not match:raise RuntimeError(raw)
        samples.append(int(match.group(1)))
        shell('am start -n io.littleai.launcher/.LauncherActivity')
        time.sleep(1)
    return {'settings_ms':samples,'median_ms':statistics.median(samples)}
candidate=dict(original,boost_time='120',boost_freq='1530000',min_sample_time='20000')
keep=False
try:
    finish(1,'备份和边界检查',{'identity':identity,'original':original,'battery':shell('dumpsys battery')})
    shell('input keyevent 224; am start -n io.littleai.launcher/.LauncherActivity')
    finish(2,'原配置空闲频率',idle())
    finish(3,'原配置应用冷启动',launches())
    apply(candidate)
    finish(4,'平衡候选参数和空闲频率',{'candidate':candidate,'idle':idle()})
    finish(5,'平衡候选应用冷启动',launches())
    apply(original)
    finish(6,'恢复原配置反向复测',launches())
    baseline=statistics.median(results['3']['data']['settings_ms']+results['6']['data']['settings_ms'])
    trial=results['5']['data']['median_ms']
    # Only retain a modest runtime trial when cold launch stays within 10% plus 40ms.
    keep=trial<=baseline*1.1+40
    apply(candidate if keep else original)
    finish(7,'选择本轮配置',{'baseline_median_ms':baseline,'candidate_median_ms':trial,'keep_candidate':keep,'note':'仅冷启动短测，不能据此证明触控、功耗或长期稳定性收益。'})
    before=shell('dumpsys media_session')
    (out/'media-before.txt').write_text(before)
    # Preserve playback state, collect counters without starting user media.
    (out/'audio-1.txt').write_text(shell('dumpsys media.audio_flinger'))
    time.sleep(5)
    (out/'audio-2.txt').write_text(shell('dumpsys media.audio_flinger'))
    finish(8,'媒体和内存状态核对',{'music_playing':'state=3,' in before,'memory':shell('cat /proc/meminfo'),'note':'未改变音乐播放状态，未播放时不能验收爆裂声。'})
    cycles=[]
    for i in range(5):
        safe();shell('input keyevent 223');time.sleep(3)
        off=shell('dumpsys power')
        shell('input keyevent 224');time.sleep(2)
        on=shell('dumpsys power')
        cycles.append({'display_off':'Display Power: state=OFF' in off,'awake':'mWakefulness=Awake' in on,'same_boot_framework':shell('cat /proc/sys/kernel/random/boot_id; pidof system_server')==identity})
        if not cycles[-1]['awake'] or not cycles[-1]['same_boot_framework']:raise RuntimeError('screen cycle failed')
    finish(9,'五轮熄屏唤醒',cycles)
    # Save a candidate apply script and original rollback script without changing boot persistence.
    for name,values in [('apply-balanced.sh',candidate),('rollback.sh',original)]:
        lines=['#!/bin/sh','set -eu']
        lines += [f"adb -s {serial} shell 'echo {value} > {knobs[key]}'" for key,value in values.items()]
        (out/name).write_text('\n'.join(lines)+'\n')
        (out/name).chmod(0o755)
    (out/'display-after.txt').write_text(shell('dumpsys display'))
    (out/'dropbox-after.txt').write_text(shell('dumpsys dropbox'))
    finish(10,'配置回读和恢复资料',{'active':{key:shell('cat '+node) for key,node in knobs.items()},'identity_unchanged':shell('cat /proc/sys/kernel/random/boot_id; pidof system_server')==identity,'boot_persistence':'未写启动脚本，重启回到既有 perf-tune 配置'})
except Exception as error:
    apply(original)
    results['failure']=str(error);save()
    print('已回滚 '+str(error),flush=True)
    raise
