# 小米平板1：桌面卡顿与音乐爆裂声实测

日期：2026-12-13（Asia/Shanghai）。设备 mocha / <serial>，Android 11，USB供电。延续系统/内核改动总账。

## 结果与保留项

保留 Little AI OS 0.14：设置面板按需创建、复用；避免每次展开/收起设置都重建首页；文字内容不变时不再重复setText；应用列表/图标缓存，返回桌面时失效；排序时每个应用名称只读取一次。

原版0.10三组设置切换测试，卡顿帧分别46.43%、40.87%、48.44%；0.14两组25.00%、18.75%。按帧数合并：原版161/355=45.35%，新版42/192=21.875%。该结论仅针对这组展开/收起设置的场景，不是整台平板流畅度或所有应用提升比例。

每组慢UI线程计数从原版24/24/25降到新版1/0；帧耗时中位数从13–16ms降为9ms。尾部仍有57–61ms，未达到全面消除卡顿。保留现有配色、壁纸、点击逻辑和主页音乐播放器。

音乐已实际开始Ncrust播放并采集AudioFlinger、媒体会话和ALSA；尚未完成可听爆裂声的录音/人工对应验证，不能宣称修复。没有凭计数强改音频HAL、混音缓冲、音量、CPU最低频率或热保护。

## 条件与方法

- 测试前无音乐播放，本轮点击Ncrust库中一首歌开始播放；期间有自动换曲，不同曲目不能作为严格相同音源音频A/B。
- 原始设备锁定旋转为0，实机呈竖屏；为匹配项目4:3横屏，测试临时将user_rotation改为1，accelerometer_rotation保持0。结束后恢复user_rotation=0，不把旋转更改当性能优化保留。
- 音量保持原值（speaker13/25）；不清空logcat、不改用户歌曲库和账号。
- 每组gfxinfo先reset，再20次点击右上设置/收起按钮，间隔0.7秒，结束等5秒；ADB命令开销使每组约37秒。音乐同时播放。
- 记录Total frames、Janky frames及分位数；老Tegra驱动GPU直方图有4950ms异常桶，不将该项直接解释为真实GPU耗时。
- 同机顺序测试，没有盲测、随机化或统计显著性验证；持续播放、后台任务、编译和温度变化都是限制。

## 全部有效短测

A=原版0.10；B=0.11（文字去重+RGB565壁纸预合成）；C=0.12（ARGB预合成+应用缓存）；D=0.13（再加设置界面复用）；E=最终0.14（撤回壁纸预合成，保留文字去重、缓存和界面复用）。

| 组 | 帧数 | 卡顿帧 | P50ms | P90ms | P95ms | 慢UI线程 | 正常混音partial/empty增量 |
|---|---|---|---|---|---|---|---|
| A1 | 112 | 52 (46.43%) | 14 | 57 | 65 | 24 | [0, 0] |
| A2 | 115 | 47 (40.87%) | 13 | 53 | 65 | 24 | [0, 0] |
| A3 | 128 | 62 (48.44%) | 16 | 53 | 61 | 25 | [0, 1] |
| B1 | 114 | 43 (37.72%) | 10 | 57 | 69 | 26 | [0, 0] |
| B2 | 111 | 53 (47.75%) | 15 | 48 | 53 | 23 | [0, 0] |
| C1 | 122 | 56 (45.90%) | 14 | 53 | 61 | 25 | [0, 1] |
| D3 | 96 | 21 (21.88%) | 8 | 44 | 46 | 0 | [0, 0] |
| E1 | 96 | 24 (25.00%) | 9 | 61 | 61 | 1 | [0, 4] |
| E2 | 96 | 18 (18.75%) | 9 | 53 | 57 | 0 | [0, 0] |

D1/D2因测试进程意外重叠、相互重置gfxinfo，已标为valid=false并排除，原始数据保留。D3是单独顺序复测。B/C阶段没有稳定收益，壁纸预合成还增加位图内存/存在RGB565色阶风险，最终撤回，未为指标牺牲原有视觉。

## 音频已知事实与不能推出的结论

- Ncrust的活动AudioTrack为44100Hz、立体声、PCM16；系统混音输出和ALSA为48000Hz、PCM16。存在采样率转换，但这本身不等于故障根因。
- ALSA card1 tegra-rt5671，period_size=256、buffer_size=1024（48kHz时约21.3ms总缓冲）；读取时RUNNING。
- FastMixer策略为SCHED_FIFO，普通混音线程为正常调度；没有修改线程优先级和CPU亲和性。
- FastMixer总underruns/overruns是循环时序统计，不等于听到了同等次数爆音；正常混音raw empty与活动track的Underruns需另看。参考[AOSP FastMixer实现](https://android.googlesource.com/platform/frameworks/av/+/b46eb8d9f8bff2e6ddec1902acc9d2ad65147d68/services/audioflinger/FastMixer.cpp)。该来源用于指标语义，不证明本机厂商HAL的具体根因。
- A3的正常混音empty增量1，E1增量4，E2增量0；表明存在偶发下游供给缺口线索，也说明不能声称新版改善了音乐音质。不同时间、曲目和启动状态限制因果比较。
- dumpsys显示活动Ncrust轨道客户端Underruns需结合后续原始文件核对；快照不能排除PCM内容本身毛刺、HAL/功放或实际声学问题。

## 改动边界与恢复

保留改动仅Launcher APK/源码。没有写system、vendor、boot，没有重启audioserver、修改音频效果、采样率或缓冲大小；原有CPU/GPU参数和动画对照不变。

原始证据：`evidence/desktop-audio-20261213/`。包括各组gfxinfo framestats、音频前后快照、媒体会话、ALSA状态、logcat、源码备份、构建日志和decision.json。

源码：`little-ai-os/android/src/LauncherActivity.kt`。最终包：`little-ai-os/releases/Little-AI-OS-0.14.apk`。

回退APK且保留应用数据：`evidence/desktop-audio-20261213/rollback-launcher.sh`。原版APK、源码、Manifest、构建脚本均在证据目录。若回退源码，需对应恢复四份文件/版本，不要只改版本号。不得使用卸载再安装方式回退，以免清空日程/待办/壁纸设置。

## 待继续的重点

1. 真实滑动、所有应用展开、首次返回主页仍需独立场景测试；当前优化只验收设置切换。
2. 音乐爆裂声需在发作时间点关联日志/录音，再决定是数据供给、音源、HAL还是扬声器链路；当前未解决。
3. 亮屏/熄屏/再亮屏各60秒的音乐观察结果见下方追加，不能替代过夜稳定或真实续航验收。


## 连续音乐观察补充（各60秒）

| 条件 | 正常混音partial增量 | empty增量 | 活动Ncrust客户端Underruns | 播放/ALSA |
|---|---|---|---|---|
| home-idle | 0 | 1 | 活动轨道前后均0 | 两端均PLAYING / RUNNING |
| screen-off | 0 | 0 | 活动轨道前后均0 | 两端均PLAYING / RUNNING |
| home-return | 0 | 0 | 活动轨道前后均0 | 两端均PLAYING / RUNNING |

亮屏静置empty增加1，熄屏60秒增加0，再亮屏60秒增加0；熄屏边界处另有累计值10→11，位于正式60秒窗口之外，不能漏记成全程零缺口。三个区间FastMixer循环时序计数仍持续增加，活动Ncrust轨道客户端Underruns均0。这些结果不能把爆裂声简单归因于Ncrust断流，也不能证明熄屏能修复。音频问题保持未解决，没有保留任何系统音频参数试改。


## 功能回归与最终状态

主页暂停、播放、进度拖动已实机验证。第一次恢复播放的2秒快照碰到换曲/缓冲，状态6/2，不计作通过；随后独立复测等待5秒，两会话均为PLAYING，暂停后均为PAUSED。未把短暂缓冲直接当播放器故障或虚报首次通过。测试结束恢复暂停（测试前亦暂停），旋转锁定user_rotation=0已恢复；测试改变了当前播放曲目/队列进度，没有改歌曲库或账号。

最终回读：版本0.14；CPU最低204000kHz、触控加速1734000kHz/200ms、min_sample_time=40000；animator_duration_scale=0、sound_effects_enabled=1、accelerometer_rotation=0。电量23%、电池29.3°C。无系统/内核新增持久化调参。

最终截图见证据目录final-landscape.png（恢复暂停、旋转之前抓取），不是最终暂停状态证明；以controls-and-final-state.json和pause-final-retest-session.txt为准。直接cmd media_session dispatch pause曾被ROM以packageName为空拒绝，改用主页按钮完成恢复。
