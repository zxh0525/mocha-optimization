# 小米平板1 音频最低频率312MHz开机持久化

日期：2026-12-13（Asia/Shanghai）。用户重启后再次出现杂音，实机CPU最低频率回读204000kHz，要求将此前有效的312MHz写成持久化配置。本节取代之前“仅运行时试听、不持久化”的当前状态，历史试验记录不改写。

## 本次实际改动

在已有 `/system/etc/init/perf-tune.rc` 的 `on property:sys.boot_completed=1` 动作内新增：

```text
write /sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq 312000
```

含义是开机完成后设置CPU最低312MHz，**不是将CPU最高频率也锁在312MHz**。最高频率仍2218000kHz，governor/其他调优保留。没有增加轮询服务、保活或唤醒锁，没有改boot/内核/音频HAL。

先备份原rc到本机及设备 `/data/local/tmp/perf-tune-before-audio-floor-20261213.rc`；本机修改后推送暂存文件，再以临时文件+rename原子替换。root:root、0644、SELinux标签system_file已回读。system-as-root所在mmcblk0p26已重新挂载只读。

本次同时立即写入运行时值，连续两次回读均最低312000、最高2218000。最终rc SHA256：`dbb9c83da7adeb3b979c05736eb5b83016c7f6e0dca48827e02134ae9ef56034`。

## 验收边界

开机规则文件及当前运行时值已回读确认；为不打断用户使用，**本次没有再次重启**，所以“下一次真实开机自动执行成功”仍待验收，不标已完成。不要通过切换sys.boot_completed模拟验收，这会触发无关系统动作。

此前312MHz已在运行时对照中降低内核欠载，且用户确认听感改善；本次未重新做长时音频或功耗测试。提高最低频率可能增加亮屏/浅空闲能耗，真实待机耗电和长时稳定性仍待观察。

## 证据与回滚

目录：`evidence/audio-floor-persist-20261213/`。原文件perf-tune.original.rc、新文件perf-tune.with-audio-floor.rc、readback.txt与rollback.sh都在该目录。

回滚需同时恢复原rc并把当前最低频率恢复204000；仅运行先前restore-min-204.sh只会修改运行时，重启仍会被新开机规则设置为312000。新rollback.sh会先验证当前rc哈希，避免覆盖后续别的修改。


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
