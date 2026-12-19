# 文档索引

文档按调查顺序整理，路径已去除个人目录、设备序列号与局域网地址；证据文件在 `evidence/`。**要下载并刷写系统包与内核，直接看根目录的 [FLASHING.md](../FLASHING.md)。**

| 文档 | 内容 |
|---|---|
| [01-overview](01-overview.md) | 项目总览与各阶段记录（到 2026-12-18 为止的时间线） |
| [02-system-changelog](02-system-changelog.md) | 系统与内核改动总账：ROM、内核、启动项、性能节点、设置、应用层 |
| [03-lp0-sleep-fix](03-lp0-sleep-fix.md) | LP0 睡死根因链、内核补丁、boot 重打包与验证 |
| [04-android11-upgrade](04-android11-upgrade.md) | 升级 /e/OS-R 2.3 / Android 11 与 16 GB 重分区最终报告 |
| [05-performance-ten-rounds](05-performance-ten-rounds.md) | 十轮性能对照：候选为何未采纳，最终恢复原值 |
| [06-desktop-jank-audio](06-desktop-jank-audio.md) | Launcher 设置切换卡顿实测（45.35% → 21.875%）与音频初查 |
| [07-ncrust-xrun](07-ncrust-xrun.md) | ftrace 抓到 ALSA PCM XRUN，204 vs 312 MHz 对照 |
| [08-audio-floor-persist](08-audio-floor-persist.md) | 历史方案：312 MHz 写入开机规则 |
| [09-adaptive-cpu-floor](09-adaptive-cpu-floor.md) | 最终方案：播放时 312 MHz / 空闲 204 MHz，重启后验证 |
| [10-baseline-report](10-baseline-report.md) | Phase 1 只读基线报告（设备、CPU/GPU/内存/存储/包） |
| [11-bottleneck-analysis](11-bottleneck-analysis.md) | 瓶颈分析 |
| [12-touch-calibration](12-touch-calibration.md) | atmel_mxt_ts 触摸校准日志刷屏调查 |
| [13-bootloop-framework-restart](13-bootloop-framework-restart.md) | 框架反复重启：charging_started_sound 空指针 |
| [14-composer-nvmap-root-cause](14-composer-nvmap-root-cause.md) | composer 崩溃真正根因：bootanimation + NvMap 自锁 |
| [15-delivery-overview](15-delivery-overview.md) | 2026-11-28 交付总览：修复、调优、精简、应用栈 |
| [16-memguard](16-memguard.md) | 用户态内存守护脚本设计与标定 |
| [17-rom-clean](17-rom-clean.md) | CLEAN 刷机包删除清单与注入文件 |
| [18-app-stack](18-app-stack.md) | 输入法、浏览器、媒体应用部署记录 |
