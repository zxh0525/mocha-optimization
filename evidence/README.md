# evidence/ 说明

这里是精选的、可直接复核的实测证据（JSON 结果、回读、关键日志摘录），体积控制在数 MB 内。完整原始日志、截图、APK 历史版本与设备备份保留在作者本机，不随仓库分发。

| 目录 | 对应文档 | 内容 |
|---|---|---|
| `adaptive-20261217/` | [docs/09](../docs/09-adaptive-cpu-floor.md) | 自适应下限的 rc 新旧文件、切换脚本、重启后读数 |
| `audio-floor-persist-20261213/` | [docs/08](../docs/08-audio-floor-persist.md) | 312 MHz 开机持久化的原/新 rc 与回读 |
| `ten-rounds-20261213/` | [docs/05](../docs/05-performance-ten-rounds.md) | 十轮实验脚本、结果与最终回读 |
| `ncrust-isolation-20261213/` | [docs/07](../docs/07-ncrust-xrun.md) | 数字捕获/频率/XRun/听感对照分析与决策 |
| `desktop-audio-20261213/` | [docs/06](../docs/06-desktop-jank-audio.md) | 各组 framestats 摘要、最终状态与回滚脚本 |
| `phase2-20261213/` | [docs/02](../docs/02-system-changelog.md) | 第二阶段基线 |
| `diag-20261128-0001/` | [docs/10](../docs/10-baseline-report.md) | 只读诊断摘要表 |
| `sleep-fix/` | [docs/03](../docs/03-lp0-sleep-fix.md) | LP0 测试日志与 dmesg 关键行摘录 |

`*.sh` / `*.py` 中的序列号已改为自动识别；路径已改为仓库相对路径。
