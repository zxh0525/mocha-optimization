# system/ 说明

所有文件都在真机上验证过，但**只适用于 mocha + /e/OS-R 2.3（userdebug，adb root）**。改动 `/system` 前先备份原文件；本目录全部提供回滚路径。

| 目录 | 作用 | 当前/历史 |
|---|---|---|
| `adaptive-floor/` | 最终态 `perf-tune.rc`（开机 204 MHz + 属组 10071）+ `apply.sh install/rollback` | **当前最终态**（2026-12-17 起） |
| `audio-floor-312mhz/` | 常驻 312 MHz 的 `perf-tune.rc`、原文件与 `rollback.sh` | 历史（2026-12-13，已被自适应方案替代） |
| `inject/` | CLEAN 镜像里注入的 `chgfix`、`nobootanim`、`perf-tune`、`ui-tune`、`nvmap-watch` 启动脚本 | 刷机包内容 |
| `sleep-fix/` | LP0 内核补丁 `0001-...patch` 与 Tegra `ANDROID!` boot 重打包脚本 | LP0 修复 |
| `rom-tools/` | `debugfs` 编辑 system.img 的工具（`apply-clean.py`、`romedit.py`、`sdat2img.py`） | 镜像制作 |
| `upgrade/` | 16 GB 重分区经审查脚本（破坏性，默认 `--dry-run`） | 升级阶段 |
| `tools/` | 频率突发测试、XRUN 测试、NvMap 采样、`/e/` 组件删除脚本 | 诊断/实验 |

## 使用原则

1. 先读对应 `docs/` 与脚本，确认设备已连接（`adb devices`）、已开 root（`adb root`）。
2. 涉及 `/system` 的脚本（`adaptive-floor/apply.sh`）会 `adb remount`，失败自动 `mount -o remount,ro /`，并校验替换前后哈希。
3. `upgrade/` 会清空 p26–p29；`tools/rm-eos.sh` 会删除系统应用；`inject/` 用于做镜像，不是直接推送的脚本。
4. 所有路径与序列号已去个人化，脚本默认读取当前连接的设备，也可用 `MOCHA_SERIAL` / `ANDROID_SERIAL` 指定。
