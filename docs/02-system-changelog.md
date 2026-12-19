# 小米平板 1 · 系统与内核改动总账

更新日期 2026-12-12。设备 mocha / <serial>，16GB、Tegra K1、ARMv7。依据 Obsidian 历史交付记录、本机工程文件和本次 ADB 只读核对。历史动作缺少完整回读时保留待核实状态。

## 当前结论

早晨再次出现疑似睡死，已恢复调查。09:59:55 的 system_server watchdog 显示 PowerManagerService 卡在 ColorFade.draw、eglMakeCurrent 和显示缓冲 Binder 等待路径。当前运行 12 月 4 日补丁内核，当前开机 LP0 进入和退出各 257 次。缺少早晨首次异常前的遗留内核日志，无法确认该次是否发生内核 panic。

本轮已将系统属性动画时长从 0.5 设为 0，完成五轮屏幕 OFF → Awake 对照，boot_id 和 system_server PID 保持一致。尚未通过新的过夜观察。ROM 的 ColorFade 仍 enabled，零动画时长并未彻底移除 EGL 初始化路径。插 USB 的熄屏对照也不能当作 LP0 深睡验收。

## 1. ROM 与分区

| 日期 | 动作 | 记录与状态 |
|---|---|---|
| 11-23 | LineageOS 14.1 / Android 7.1.2 升至 /e/OS-R 2.3 / Android 11 | 升级报告确认成功，SDK 30 |
| 11-23 | 重建 16GB 的 p26–p29 分区 | APP 3 GiB、AP1 5 MiB、CAC 402 MiB、UDA 约 11.026 GiB |
| 11-23 | GPT 改为标准 128 条目布局 | 原备份 GPT CRC 异常修复，报告中的 sgdisk verify 通过 |
| 历史 | Recovery 使用 TWRP 3.4.0-0 | 备份见 mipad1-backup/recovery-original.img |
| 11-28 | 制作精简 system.img 和 CLEAN.zip | 历史报告明确最终 system.img 比 ZIP 更新，重刷时需重新核验内容与哈希 |

升级伴随数据格式化，分区恢复会涉及数据丢失。应使用升级工程的实际分区记录，不能套其他容量设备布局。

原始报告和审查脚本位于 。镜像工程位于 rom/。

## 2. 内核与 Boot

| 项目 | 记录 |
|---|---|
| 当前实机版本 | 3.10.108_Dargons10_V5.10 #2，2026-12-04 02:12:45 CST |
| 基础源码 | Dargons10/mocha-R21.8，构建参考 commit 355a610f767f35684243406fa60351f683f15235 |
| 配置 | tegra12_android_defconfig，验证构建启用 CONFIG_DEBUG_RODATA=y |
| 工具链 | gcc 4.9.3 Ubuntu/Linaro |
| 源码改动 | reset.c 的 tegra_cpu_reset_handler_save/restore 改用 tegra_cpu_reset_handler_saved 暂存 |
| 段属性 | 新静态未初始化数组实际在可写 .bss。补丁注释写 .data，二者应以符号表为准 |
| 目的 | 避免 LP0 入口向 .text.head 中只读符号写入引发 data abort |
| 构建适配 | 移除 ARM Makefile 中 gcc 不支持的 clang --target 参数 |
| Boot 写入目标 | LNX，mmcblk0p22，20 MiB |
| 历史验收 | 12-04 新内核日志中写保护生效，并完成一次完整 LP0 进出 |
| 证据差异 | 自动 pipeline 有一次空回读并停止；后续独立日志能证明新内核运行。不能把失败那次回读当成成功凭证 |

补丁文件 system/sleep-fix/0001-mach-tegra-reset-move-save-buffer-out-of-ro-text.patch。

原 Boot 备份 ~/项目/小米平板-休眠故障/备份/boot-LNX-orig.img。另一份 11-28 备份在 backups/boot-LNX-20261128.img，两者时点不同。

重打包工具 ~/项目/小米平板-休眠故障/重打包boot.py。原 zImage 与补丁 Boot 曾位于 /tmp，近期盘点未找到成品，应从源码复编并核验。bootloader 追加 lp0_vec 等参数，修改 boot header cmdline 不能将它们删除。

历史首次关闭写保护的构建已废弃。触控 Calibration 日志改 dev_dbg 仅列为计划，未找到落地验证。

## 3. 系统文件与启动项

以下文件存在情况已在 12-12 实机核对。

| 文件/配置 | 用途 | 当前状态 |
|---|---|---|
| /system/etc/init/chgfix.rc、/system/bin/chgfix.sh | zygote 前修复 charging_started_sound、charging_sounds_enabled、database_creation_buildid | 文件存在，关键设置已读到 |
| /system/etc/init/nobootanim.rc | debug.sf.nobootanimation=1 | 文件存在，属性当前为 1 |
| /system/etc/init/perf-tune.rc | 开机后写 CPU、触控和 I/O 参数 | 文件存在，八项实际值见下一节 |
| /system/etc/init/memguard.rc | 启动用户态内存守护 | 文件存在，init.svc.memguard=running |
| /system/etc/memguard.sh、/system/etc/memguard.conf | 基于匿名页压力清理可回收进程 | 文件存在 |
| /system/etc/init/nvmap-watch.rc | 开机后采集 NvMap 内存 | 文件存在，脚本 /data/local/tmp/nvmap-watch.sh 存在 |
| /system/vendor/etc/fstab.tn8 | /data 由 writeback/noauto_da_alloc 改 ordered | 当前挂载确认 data=ordered |
| ui-tune.rc、ui-tune.sh | 历史最终镜像中列入，补写界面设置 | 本次实机在历史所列路径均不存在 |

memguard 当前参数为 ANON_HIGH_KB=614400、MEMFREE_HARD_KB=131072、INTERVAL=15、INTERVAL_SLEEP=60、COOLDOWN=120、ONLY_AWAKE=1、HEARTBEAT_EVERY=20。原脚本、参数、回滚说明见 Phase3-内存守护脚本。

## 4. 性能调优

| 节点 | 历史基线 | 本次实机 |
|---|---|---|
| interactive/go_hispeed_load | 90 | 70 |
| interactive/above_hispeed_delay | 40000 | 20000 |
| interactive/min_sample_time | 20000 | 40000 |
| input_cfboost/boost_freq | 1326000 | 1734000 |
| input_cfboost/boost_time | 75 | 200 |
| input_cfboost/boost_cpus | 1 | 2 |
| mmcblk0/queue/rq_affinity | 原值需备份核对 | 2 |
| mmcblk0/queue/read_ahead_kb | 128 | 256 |

历史调优保留 interactive governor。SELinux 当前为 Permissive，ROM cmdline 原本带该选项，不能将其算成本轮新改动。

当前 debug.hwui.renderer=opengl、debug.hwui.use_buffer_age=false。设置来源与初次修改时间待核实。全量 ART speed 编译是否完成缺少验收，本账不标为已完成。

## 5. 系统组件精简

历史最终镜像报告列出 25 个删除路径。此清单来自镜像交付，本轮未对每个包重新做设备路径和版本比对。

- system/app 下 eDrive、Mail、WebCalendarManager、Notes、Tasks、AccountManager、Apps、OpenKeychain、PwaPlayer、GsfProxy、Message、MagicEarth、Talkback。
- system/priv-app 下 GmsCore、FakeStore、DroidGuard、AdvancedPrivacy、Seedvault、WeatherProvider。
- system/product/app 下 Browser、Backgrounds、EasterEgg、Traceur、OpenWeatherMapWeatherProvider。
- system/product/overlay 下 mapsOverlay.apk。
- 删除 microG、FakeStore、AdvancedPrivacy、Seedvault 等对应权限与 sysconfig 残留，详细路径见 刷机包-改动说明。
- 停用包阶段有回滚和作废基准。当前 pm list packages -d 未列出停用包，不能把早期停用状态当成现在的最终状态。
- 保留 Quickstep / com.android.launcher3。本次已确认最近任务组件为其 RecentsActivity。
- 历史已知 Advanced Privacy 设置入口可能仍残留。

镜像删除的恢复需用匹配 ROM 的系统文件或镜像，普通 pm enable 无法恢复已删除文件。

## 6. 设置与临时实验

| 项目 | 当前或最终记录 | 持久性/恢复 |
|---|---|---|
| LP1 对照 | 12-04 曾切 lp1 并短测，当前已回 lp0 | sysfs 运行时设置，重启可能重置 |
| 属性动画时长 | 12-12 从 global 0.5 改 0 | 已保留，影响部分应用和按压动画。恢复 settings put global animator_duration_scale 0.5 |
| 窗口/过渡动画 | global 当前均为 0.5 | system 命名空间对应值为 null，勿混淆 |
| 旋转 | 本次盘点 auto rotation=0、user_rotation=0 | 早期横屏测试曾临时改动并恢复。当前值按实机记录 |
| 插电常亮 | global stay_on_while_plugged_in=3 | 当前实机 |
| 屏保 | secure screensaver_enabled=0 | 当前实机 |
| 息屏时间 | system screen_off_timeout=60000 | 与历史 1800000 不一致，以当前实机为准 |
| 浏览器开关/JDWP 等 | 历史 Chromium 排障多轮尝试 | 不能把临时命令当常驻配置，原会话记录有清理动作 |
| ColorFade 资源覆盖 APK | 12-12 尝试安装失败，系统拒绝 | 未部署、未生效；源文件留在取证目录 |

12-12 动画对照的五轮均确认 Display Power OFF，再唤醒到 Awake。早先十轮仅检查 Asleep，实际可能为 Dozing，应以五轮详细状态记录为准。此次没有重刷系统或内核。

## 7. 应用层改动

- 安装 Little AI OS 原生 Launcher，历次 APK 与代码见 little-ai-os/。本次最终确认设备已装 0.10；日程汇总功能仍待完成端到端验收。
- 默认桌面在 Launcher 安装/系统选择器期间曾变化，多轮测试已恢复 BlissLauncher。本次最终 resolve-activity 确认默认桌面已为 Little AI OS；切换发生时间未核实。
- Firefox 68、PiliPlus、Legado、NCRust 等应用有安装/配置历史，详见 应用栈-交付。
- 筷字输入法已按用户要求卸载。Fcitx5 Android 0.1.3 ARMv7 官方构建已校验哈希并安装，当前设为默认，实测拼音 nihao 上屏「你好」。LatinIME 仍启用作备用。
- Trime 两版历史失败，旧 fcitx APK 为 x86_64，不能据此认定 ARMv7 不支持。
- 音乐元数据使用通知访问授权，历史测试有临时授权及恢复，本次最终实机确认 BlissLauncher 与 Little AI OS PlaybackAccess 均在授权列表。

## 8. 证据与恢复入口

本次原始核对 ~/项目/小米平板-休眠故障/日志/20261212/system-change-audit.txt。原始 panic、DropBox、tombstone、watchdog 与动画对照分别位于同目录及 colorfade 子目录。

本次工程文件哈希清单同目录 artifact-hashes.json。历史分区和镜像报告与当前回读相互补充，不应仅按文档中的旧哈希重刷。

只恢复本次动画设置可执行 ~/项目/小米平板-休眠故障/日志/20261212/colorfade/恢复动画.sh。更换回旧 Boot 会重新引入已知 LP0 问题，内核回退须结合恢复环境评估。

## 相关笔记

- 小米平板1-项目总览
- 小米平板-休眠故障根因分析-20261204
- 优化总览-交付
- 刷机包-改动说明
- Phase2-总账
- Phase3-内存守护脚本
- 应用栈-交付


## 2026-12-13 十轮性能续测

已连续完成十轮，详见 小米平板1-性能第二阶段续测-20261213。候选降低触控加速至1.53GHz/120ms、min_sample_time至20000；设置启动中位数278ms，原配置两组合并269ms，短空闲高频驻留未改善。最终恢复全部六项原值并逐项回读，没有写system/boot、解锁、超频或修改热保护。五轮USB熄屏唤醒通过，不代表过夜/LP0验收。NCRust未播放，爆裂声未验收。Phase2历史已执行，工程README状态已修正。证据：`evidence/ten-rounds-20261213/`。下一步先测Launcher实际帧时间和离线待机功耗，而不是盲刷内核。


## 2026-12-13 桌面与音频续测

详见 小米平板1-桌面卡顿与音乐爆裂声实测-20261213。保留Launcher0.14：设置面板复用、文字去重、应用/图标缓存。音乐同时播放、20次设置切换场景，原版三组合并卡顿帧161/355（45.35%），新版两组42/192（21.875%）；不是全场景流畅度或音频提升承诺。壁纸预合成收益不稳已撤回，D1/D2重叠采样作废保留证据。

音乐亮屏/熄屏/再亮屏各60秒，正常混音empty增量1/0/0，熄屏边界另有1；活动Ncrust客户端Underruns均0，仍未找到可听爆裂声根因，不标已解决。未写system/vendor/boot、未改音频参数或CPU/GPU；测试临时横屏恢复原值0，音乐最终恢复暂停。暂停/播放/拖动回归通过。原始证据、源码备份、回滚APK：`evidence/desktop-audio-20261213/`。


## 2026-12-13 Ncrust音频专项

详见 小米平板1-Ncrust爆裂声定位与低频对照-20261213。内核ftrace抓到PCM XRUN，正常混音/客户端计数0不能排除底层欠载；无数字采集40秒也有27次。用户正常播放时报告像喇叭破音，实时204MHz最低频率20秒16次XRUN；312MHz120秒0次，24次回读稳定。当前仅保留运行时312MHz试听候选，未持久化、未宣称所有破音已解决，听感及功耗验收待继续。首批频率被临时提升干扰的样本作废；后批完整窗口同样严格标记，补充中段分析单列。

临时数字播放捕获仅Ncrust、无麦克风；诊断app已卸载，Media Projection=null，ftrace恢复nop/0，旋转恢复0。无音频HAL/功放/boot/system改写。音乐保持播放供用户确认。证据与回滚：`evidence/ncrust-isolation-20261213/`。


### Ncrust试听用户确认

针对本轮312MHz窗口，用户明确反馈“杂音明显减少或没有了”。欠载指标与听感改善均得到本轮支持，运行时312MHz继续保留；仍不持久化，不宣称长时完全根治，后续验收耗电与稳定性。


## 2026-12-13 音频312MHz开机持久化

用户重启后杂音重现，实机最低204MHz。已在原perf-tune.rc的boot_completed动作中写入最低312000，并立即应用；最高2218000不变。原rc已备份、替换原子化、权限标签正确、system重新只读，无新增轮询服务/唤醒锁、未动boot/内核。当前312MHz与文件回读通过；为不打断使用未再次重启，下一次真实开机验收待完成。详见 小米平板1-音频312MHz开机持久化-20261213。此记录更新此前“未持久化”的当前状态。


## 2026-12-17｜影音自适应 CPU 下限（替代常驻 312 MHz）
- Little AI OS 0.15 已覆盖安装。复用 PlaybackAccess，收到播放状态变化后检查活动 USAGE_MEDIA 音轨。播放时最低 312 MHz，所有媒体音轨停止后等待 1.5 秒再复查，仍空闲则恢复 204 MHz。无新增周期轮询或唤醒锁。纯画面、无音轨视频不触发。
- Ncrust 锁屏下两轮播放/暂停均读到 312000 → 204000 kHz；第二轮最高频率两次均为 2218000 kHz。结束时暂停，最低 204 MHz。仅验证切换，未重新测爆音、续航；按用户要求跳过视频测试，未重启。
- /system/etc/init/perf-tune.rc 已写入开机默认 204000；仅 cpu0/cpufreq/scaling_min_freq 属组从 system 调整为桌面 GID 10071，模式仍为 0664。已核对文件哈希，系统分区恢复只读。未改内核、boot、最高频率、SELinux 或音频参数。
- 依赖桌面通知访问权限。卸载前先回滚，重装后需核对 UID，避免旧 GID 被复用。若桌面异常退出，可能直到重连才恢复下限。下次正常重启后复核。
- 备份和测试日志：evidence/adaptive-20261217/ 。在该目录用 root ADB 执行 bash apply.sh rollback 可还原旧开机规则、属组及常驻 312 MHz，保留桌面 0.15。

## 2026-12-17｜重启后影音调频验证通过
- adb reboot 后一度黑屏、USB 断开超过两分钟，用户确认开机解锁后继续。启动 ID 由 5b086129 变为 55d7c149（前八位），未判定黑屏原因。
- 未手动写频率或权限。启动后属组 10071 自动恢复，桌面 MediaFloor 初始下限 204 MHz。Ncrust 两次播放、两次暂停，媒体会话与下限读数一致：204 → 312 → 204 → 312 → 204 MHz。播放/暂停测试时上限 2218 MHz，最终暂停。仅验证切换，不代表音质或续航验证。
- 本地记录：evidence/adaptive-20261217/ 下 boot-settled.txt、reboot-play1.log、reboot-cycle.log。

## 2026-12-18｜OpenListApp 网课试装
已安装 2025.7.29 armeabi-v7a，发布 SHA-256 与 APK 签名校验通过。登录页 PSS 约 104 MiB。两次点击本地登录均 RenderThread SIGTRAP，栈在 Trichrome，另有 EGL_BAD_MATCH；Firefox 68.11.0 管理页面空白。未授权百度、未播放、未测续航。已停止本地服务，保留安装包，未放开后台电池限制。

## 2026-12-18｜OpenList 软件渲染管理页
安装独立管理页 io.littleai.courseview 0.1，仅自身关闭硬件加速，访问 127.0.0.1:5244，未改变系统 WebView。可显示登录界面。空闲主进程 PSS：OpenList 104610 KiB、管理页 79394 KiB，不含独立渲染进程。原版进程 RenderThread 再次崩溃后 5244 消失，用户看到 Network Error。重新启动并切回管理页后公共设置接口两次返回 200。源码及日志：~/mocha-optimization/logs/openlist-20261217/soft 及上级目录。回滚可卸载独立管理页。

## 2026-12-18｜百度网盘全盘挂载完成
OpenList 的 /Courses 对应百度网盘根目录 /，BaiduNetdisk 状态 work。实机从主页进入 Courses 后列表已显示。guest 禁用，5244 监听所有接口，并非仅本机。已移除平板端临时填写与验证工具。未记录令牌及网盘文件名。播放、掉帧与电池对照待选课后测试。

## 2026-12-18｜百度网课播放闪退：独立播放路径实测
- 网课页原先在 MediaCodec_loop 因 SoftwareRenderer.cpp:286 的 mapper.lockYCbCr 检查失败 SIGABRT，随后原版 OpenList 在 RenderThread/Trichrome SIGTRAP，服务退出。不是同一处崩溃。
- 重启本地服务，覆盖安装 io.littleai.courseview 0.2「网课 · 百度网盘」，保留登录，默认打开 /Courses，匹配的本机视频请求交给 libVLC 3.6.5 软件解码及独立 SurfaceView。未改系统、内核、调频和网盘挂载。原版界面闪退问题仍在。
- 720p 合成测试片最后采样显示 569 帧、丢 0。用户确认同一网课有画面有声音；61.7 秒时显示 1541 帧、丢 2，主进程 PSS 241200 KiB，OpenList 108668 KiB，未计独立渲染进程。播放下限 312 MHz。USB 充电中，未测断电续航。
- 代码、APK、日志：~/mocha-optimization/logs/openlist-20261217/vlc/；旧版在相邻 soft/ 目录。
