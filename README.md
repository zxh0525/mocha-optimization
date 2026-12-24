# mocha-optimization

把一台 2014 年的小米平板 1（NVIDIA Tegra K1 · 2 GB RAM · 16 GB eMMC，代号 `mocha`）改造成可日常使用、可当桌面中控的 Android 11 平板：升级与 16 GB 重分区、修掉 LP0 睡死、系统精简与性能调优、定位 Ncrust 音频爆裂声，并配套原生 Launcher 与局域网中控页。

> 仓库只包含可公开的源码、脚本、文档与精选实测证据。ROM 镜像、第三方 APK、完整原始日志与设备备份不随仓库分发。

![Little AI OS Launcher](little-ai-os/screenshots/0.14-首页横屏.png)

## 成果速览

| 方向 | 结果 | 入口 |
|---|---|---|
| 升级与重分区 | LineageOS 14.1 → /e/OS-R 2.3（Android 11，SDK 30）；p26 APP 扩到 3 GiB、p29 UDA 11.03 GiB；GPT 改为标准 128 条目，`sgdisk --verify` 通过 | [docs/04](docs/04-android11-upgrade.md) |
| LP0 睡死 | 定位为 `tegra_cpu_reset_handler_save()` 向只读 `.text.head` 写入触发 data abort；补丁把暂存区移到 `.bss`，重编内核并重打包 boot；实测写保护仍开启且完成 LP0 进入/恢复 | [docs/03](docs/03-lp0-sleep-fix.md) |
| 启动循环 | 定位并绕过两条根因：`charging_started_sound` 为 null 导致 `system_server` NPE 循环；开机动画占用 58 MB NvMap 造成 composer 自锁崩溃 | [docs/13](docs/13-bootloop-framework-restart.md) · [docs/14](docs/14-composer-nvmap-root-cause.md) |
| 系统精简 | 移除 25 个 /e/ 组件与残留，`/system` 从约 2.4 G 降到约 1.2 G，保留 Quickstep 最近任务；开机脚本 memguard / perf-tune / chgfix / nobootanim | [docs/15](docs/15-delivery-overview.md) · [docs/17](docs/17-rom-clean.md) |
| 性能调优 | interactive 升频门限 90→70、触控加速 1.326 GHz/75 ms/1 核 → 1.734 GHz/200 ms/2 核、I/O 与预读调整；十轮候选对照未证明收益，已逐项恢复原值 | [docs/05](docs/05-performance-ten-rounds.md) · [docs/10](docs/10-baseline-report.md) |
| 音频爆裂声 | ftrace 抓到 ALSA PCM XRUN：204 MHz 下 20 s 16 次，312 MHz 下 120 s 0 次；最终做成“播放时 312 MHz、空闲 204 MHz”的自适应 CPU 下限（Launcher 0.15 + perf-tune.rc） | [docs/07](docs/07-ncrust-xrun.md) · [docs/09](docs/09-adaptive-cpu-floor.md) |
| 原生 Launcher | Little AI OS 0.15：单文件 Kotlin 原生桌面，4:3 横屏，时钟/待办/本地 AI 指令/音乐控件/壁纸/深色浅色跟随；设置切换卡顿帧 45.35% → 21.875% | [little-ai-os/](little-ai-os/README.md) |
| 局域网中控 | 纯静态 HTML/CSS/JS 原型，Firefox 68 可用，待办存 localStorage，支持本地指令 | [mocha-dashboard/](mocha-dashboard/README.md) |

## 下载：系统包与内核

Release **[mocha-clean-v1](https://github.com/zxh0525/mocha-optimization/releases/tag/mocha-clean-v1)** 提供可下载、可刷写的成品：

| 资产 | 用途 |
|---|---|
| `e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip` | TWRP 卡刷：最终 `system.img`（精简 + 修复注入）+ LP0 修复 `boot` |
| `boot-LP0-fix.img` | fastboot 刷 `LNX`（boot），含 LP0 修复内核 |
| `zImage` / `tegra124-mocha.dtb` / `System.map` / `kernel-config.txt` | 内核产物（源码 + 补丁 + 命令见 FLASHING.md） |
| `SHA256SUMS.txt` | 全部资产校验和 |

不想用 TWRP 的 fastboot 用户可在仓库内用 `tools/unpack_system_from_zip.py` 从 zip 还原 `system.img` 并自动校验（详见 FLASHING.md）。

适用：**mocha 16GB、已解锁 Bootloader、已完成 16GB 重分区（APP 3 GiB）**。原厂 1.25 GiB system 分区放不下本包的 2.79 GiB 镜像。刷机前必读 **[FLASHING.md](FLASHING.md)**：前置条件、TWRP/fastboot 两种刷法、校验、包内容与未包含项、回滚。

**第一次刷机 / 不会分区**：用一键重分区脚本（会清空 p26–p29 数据）——Linux：`system/upgrade/repartition-16gb.sh`；Windows：双击 `system/upgrade/windows/repartition-16gb.bat`；说明与前置条件见 [system/upgrade/README.md](system/upgrade/README.md)。也可直接下载 Release [repartition-tools-v1](https://github.com/zxh0525/mocha-optimization/releases/tag/repartition-tools-v1) 的 `mocha-repartition-tools-v1.zip`。

TWRP 镜像请从官方页面下载：<https://twrp.me/xiaomi/xiaomimipad.html>（TWRP 不允许镜像其下载文件，本仓库只放链接）。

## 仓库结构

```
mocha-optimization/
├── FLASHING.md             # 刷机指南：系统包、内核、TWRP、校验与回滚
├── docs/                   # 18 份调查与实测记录（先看 01 / 02）
├── scripts/                # ADB 诊断、备份、优化、回滚、基准测试、memguard
├── system/
│   ├── adaptive-floor/     # 当前最终态：播放时 312 MHz / 空闲 204 MHz 的 init 规则与切换脚本
│   ├── audio-floor-312mhz/ # 历史方案：常驻 312 MHz 开机规则与回滚
│   ├── inject/             # chgfix / nobootanim / perf-tune / ui-tune / nvmap-watch 开机脚本
│   ├── sleep-fix/          # LP0 内核补丁 + Tegra boot 重打包工具
│   ├── rom-tools/          # system.img 编辑/精简工具（debugfs，无需 root）
│   ├── upgrade/            # 16 GB 重分区经审查脚本（破坏性，含干跑）
│   └── tools/              # 频率突发测试、XRUN 测试、NvMap 采样、/e/ 组件删除
├── little-ai-os/           # 原生 Launcher 源码、构建脚本、0.15 APK 与截图
├── mocha-dashboard/        # 局域网中控原型
├── evidence/               # 精选实测 JSON / 回读 / 日志摘录
├── LICENSE                 # MIT（代码）；文档与截图为 CC BY 4.0
└── .gitignore
```

## 快速开始

**Little AI OS Launcher**（需 JDK 17、Android platform 34、build-tools 34、Kotlin 1.9.24）：

```bash
# 把 JDK / android-14 / android-34 / kotlin 放到 $LITTLE_ANDROID_TOOLS（默认 ~/.cache/little-ai-android）
cd little-ai-os
./build-apk.sh            # 产出 releases/Little-AI-OS-0.15.apk
adb install -r releases/Little-AI-OS-0.15.apk
```

**局域网中控页**（无依赖）：

```bash
cd mocha-dashboard
python3 -m http.server 8765
# 平板 Firefox 打开 http://<电脑局域网 IP>:8765/
```

**只读诊断**（默认自动识别已连接设备，可 `--serial` 指定）：

```bash
scripts/diagnose.sh --dry-run
scripts/diagnose.sh --out logs/diag-$(date +%Y%m%d-%H%M)
```

**开机调优规则**（需要 userdebug ROM 的 root adb；先读 `system/README.md`，均带回滚）：

```bash
bash system/adaptive-floor/apply.sh install   # perf-tune.rc 改为自适应下限版本
bash system/adaptive-floor/apply.sh rollback  # 还原
```

## 已验证与未解决

**实测通过**（详见 docs 与 evidence）：

- 补丁内核 `3.10.108_Dargons10_V5.10 #2`：启动时 `Write protecting the kernel text section c0008000 - c0d51000`，LP0 进入/恢复各一次无 panic，之后连续多天休眠正常。
- 16 GB 重分区后成功启动 Android 11，GPT 校验通过。
- `animator_duration_scale=0`：五轮熄屏/亮屏唤醒 `boot_id` 与 `system_server` PID 不变（仅短测，不等同过夜验收）。
- Launcher 0.15 重启后自动生效：Ncrust 播放/暂停两次均读到最低频率 `204 → 312 → 204 → 312 → 204 MHz`，最高频率未动。
- 312 MHz 对照：实时听音 204 MHz 20 s 16 次 XRUN；312 MHz 120 s 0 次。
- 十轮性能候选未证明收益，最终六项参数已恢复原值并逐项回读。
- 发布用 `CLEAN-final.zip` 由最终 `system.img`（SHA-256 `3311ecba…`）与重新编译的 LP0 修复 boot（SHA-256 `bd531634…`）重新打包，离线校验（brotli 解压后哈希、transfer list 覆盖 732672 块、boot 哈希、zip 完整性）通过；**未在当前无 ADB 连接的状态下重新真机刷写验收**。12-04 刷入的同源内核已通过写保护与 LP0 验证。

**已知问题与未验收项**：

- Chromium/WebView（含 Firefox 以外的 WebView 应用）在该 ROM 上存在 EGL fence 兼容问题，`EGL_BAD_MATCH` → `SIGTRAP`；Skia/HWUI 路径正常。属于闭源 GPU/HAL 层，未修复。
- Ncrust 爆裂声：用户确认 312 MHz 下“杂音明显减少或没有了”，但未做长时、全曲目、声学级验收，不能宣称根治。
- 提高 CPU 下限可能增加亮屏能耗；续航、长时间稳定性未测。
- 十轮调优、Launcher 设置切换、熄屏唤醒均为短时同机顺序测试，无盲测/统计显著性。
- 后续的 OpenList 网课播放实验不在本仓库范围内。

## 安全与回滚

- 目标设备是 **mocha（小米平板 1 / SHIELD Tablet K1）**，ROM 为 `/e/OS-R 2.3`（userdebug、`adb root`）。其他设备或 ROM 不要直接套用。
- 刷 boot、改分区、删系统组件均可能导致设备无法启动。`system/upgrade/repartition-16gb-reviewed.sh` 会清除 p26–p29 数据，必须先用 `--dry-run` 并自行备份。
- 多数系统脚本会写 sysfs 或 `/system`，请先读脚本与对应 docs，确认已备份并保留回滚路径。
- 本仓库已去除设备序列号、局域网地址、Wi‑Fi 名称与个人目录；脚本默认自动读取当前连接设备的序列号。
- `little-ai-os` 中的 Little Home 按钮指向作者自部署的 Tailscale 服务，fork 时可改 `android/src/LauncherActivity.kt` 中的地址。

## 致谢与参考

- ROM 基础：[/e/OS](https://e.foundation/) / LineageOS 18.1。
- 内核源码：[Dargons10/mocha-R21.8](https://github.com/Dargons10/mocha-R21.8)（commit `355a610f767f35684243406fa60351f683f15235`）。
- 界面方向参考 [UI UX Pro Max](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill)。
- FastMixer / AudioFlinger 指标语义参考 [AOSP](https://android.googlesource.com/platform/frameworks/av/)。
- 工具链与第三方应用版权归各自作者所有；本仓库不包含第三方 APK 或 ROM 镜像。

## License

- 代码（`scripts/`、`system/`、`little-ai-os/` 源码、`mocha-dashboard/`）：MIT，见 [LICENSE](LICENSE)。
- 文档、实测记录、截图：CC BY 4.0。
