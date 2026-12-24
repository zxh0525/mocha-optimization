# 刷机指南 · mocha CLEAN 最终包 + LP0 修复内核

> 适用：小米平板 1（`mocha`，16GB，Tegra K1）。其他机型/容量不要刷。刷机有变砖风险，请先备份；一切后果自负。

Release：[mocha-clean-v1](https://github.com/zxh0525/mocha-optimization/releases/tag/mocha-clean-v1)

## 一、下载哪个文件

| 资产 | 大小 | SHA-256 | 用途 |
|---|---|---|---|
| `e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip` | 863,941,729 B | `5c0adbed4f631629f07bb28c14b4e59e165f1e0760394e4aa7856981d81456ab` | TWRP 卡刷：最终 system + LP0 修复 boot |
| `boot-LP0-fix.img` | 20,971,520 B | `bd5316340def8c84cc820cca31dc1f0f400d3c025358519c773a26cec828a734` | fastboot 刷 LNX，含 LP0 修复内核 |
| `zImage` | 5,580,480 B | `54b375bd42c3a26c628e7342d860a68bf699debfe397080f6bd7f3c072de2faf` | 内核 |
| `tegra124-mocha.dtb` | 95,901 B | `707c60e2468fcf4eb9cb2dedfd912eb2aba1b04599b31e55016e2f7034c577e4` | 设备树 |
| `System.map` | 2,965,680 B | `097d48d776ec227a2addfb245347b4782fd4a840ad19f90cc4d6160ecf02ae32` | 内核符号表 |
| `kernel-config.txt` | 120,152 B | `8c692c054726bd9fdcf339e4a4e716c6626fae828f07e7ac0b88670602733f8a` | 本次构建 `.config` |
| `SHA256SUMS.txt` | — | — | 全量校验清单 |

- fastboot 用户可从同一 zip 里还原 `system.img`（3,001,024,512 字节，SHA-256 `3311ecba137a927f1c3c6b1fcd790f9f1bfd6cae94eee504b5a3e4a77efe8d2d`）：`pip install brotli && python3 tools/unpack_system_from_zip.py e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip ./out`（脚本会自动校验哈希）。
- 下载后先校验：`sha256sum -c SHA256SUMS.txt`。
- 本仓库**不分发 TWRP 镜像**（TWRP 官方只允许链接其页面、不允许镜像/直链文件）。mocha 仍是 TWRP 官方支持机型，请从官方页面下载：<https://twrp.me/xiaomi/xiaomimipad.html>。作为参考，本机 11 月 22 日备份的 recovery 启动信息为 `3.6.0-129-g3cae39166d1fc58873c5df3c0c96b45d49cb5778`（SHA-256 `2de002fa4f06a174f6d8172d8c05c95b67b18edf8db2c748517f4288be40406c`，仅记录，未上传）。

## 二、前置条件

1. 设备为 **16GB 版 mocha**，Bootloader 已解锁（`fastboot oem device-info` 查看；解锁会清空数据）。
2. **APP（system）分区必须已扩到 3 GiB**：本包 `system.img` 为 2.79 GiB，原厂约 1.25 GiB 的 system 分区放不下。没做过 16GB 重分区的机器请先重分区（会清空 p26–p29，即系统与全部数据）：
   - **一键脚本（推荐）**：Linux `system/upgrade/repartition-16gb.sh`；Windows 双击 `system/upgrade/windows/repartition-16gb.bat`。脚本会自动 `fastboot boot` TWRP、只读检查 + `sgdisk --pretend` 试运行、备份 GPT、输入 `REPARTITION` 确认、写表回读校验、重启 TWRP、校验节点并格式化。用法与前置条件见 [`system/upgrade/README.md`](system/upgrade/README.md)。Release 里也打包了 [`mocha-repartition-tools-v1.zip`](https://github.com/zxh0525/mocha-optimization/releases/tag/repartition-tools-v1)。
   - 也可用说明文档 [docs/04](docs/04-android11-upgrade.md) 与老的 `system/upgrade/repartition-16gb-reviewed.sh`（该老脚本把 TWRP 版本校验写死为 `3.4.x` 前缀且需手动先进 TWRP；新一键脚本接受任何带 `sgdisk/mke2fs/e2fsck/blkid` 的 TWRP，3.4 与 3.6 均验证过工具存在）。
3. 电脑装好 adb / fastboot；准备 TWRP 镜像（用于卡刷/重分区）。

## 三、方式 A：TWRP 卡刷（推荐）

1. 进入 bootloader 并临时启动 TWRP（不覆盖设备现有 recovery）：

   ```bash
   adb reboot bootloader
   fastboot boot twrp-<版本>-mocha.img
   ```

2. 在 TWRP 里确认 **Mount → Data** 已勾选（如刚做完重分区，data 已被格式化，需要能挂载），把 zip 推到 `/data/` 并校验：

   ```bash
   adb push e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip /data/
   adb shell sha256sum /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip
   ```

3. 安装。**本机升级实测中 TWRP 3.4.0-0 的 adbd 不支持 `adb sideload`**（3.6.0 未实测，建议统一用下面的方式），请用设备内的 `twrp` 命令或 TWRP 界面 **Install** 选择 `/data/` 下的 zip：

   ```bash
   adb shell twrp install /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip
   # 或在 TWRP 界面 Install -> 选 /data/ 下的 zip
   ```

   **本包未签名**：如 TWRP 提示签名校验，请先关闭 *Zip signature verification*。安装日志应出现 `script succeeded: result was [1.000000]` 与 `Updater process ended with RC=0`（无 E1001）。

4. 刷完重启。包内脚本只写两个分区：APP（system）与 LNX（boot），不改分区表与 data。
   - 从 MIUI / LineageOS 14.1 / 其他 ROM 过来，或刚做完重分区：开机前需要格式化 data；重分区脚本已把 data 格式化为干净的 ext4，可直接刷包。若还是开不了机，在 TWRP 里执行 `adb shell twrp wipe data` 后再重启。
   - 从 `/e/OS-R 2.3` 同版本升级可保留 data；首次开机可能较久。

5. 开机后核对（userdebug ROM，`adb root` 可用）：

   ```bash
   adb root
   adb shell uname -a
   # 期望包含：3.10.108_Dargons10_V5.10 (mocha@mocha-build) ... #2 ...
   adb shell 'dmesg | grep "Write protecting the kernel text"'
   # 期望出现：Write protecting the kernel text section c0008000 - ...
   adb shell getprop ro.build.fingerprint
   # 期望：Xiaomi/lineage_mocha/mocha:11/RQ3A.211001.001/eng.ronnz.20261004.192055:userdebug/test-keys
   ```

   注：本次内核是重新编译的，写保护区间结束地址以实机 dmesg 输出为准（起始 `c0008000` 不变）。

## 四、方式 B：fastboot 直刷（不依赖 TWRP）

```bash
sha256sum -c SHA256SUMS.txt
pip install brotli
python3 tools/unpack_system_from_zip.py e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip ./out
# 输出 out/system.img（3,001,024,512 B，自动校验 3311ecba…）与 out/boot.img（= boot-LP0-fix.img）
adb reboot bootloader
fastboot devices
fastboot flash LNX boot-LP0-fix.img    # 或 out/boot.img
fastboot flash APP out/system.img
fastboot reboot
```

- mocha 的 Tegra bootloader 里：**LNX = boot 分区（p22）**、**APP = system 分区（p26）**；不要猜 `boot` / `system` 分区名。
- **两个都要刷**：只刷 APP 会保留旧内核（含 LP0 睡死缺陷）。
- 首次开机可能较久。

## 五、包内有什么 / 不在包内什么

**system.img（2.79 GiB，SHA-256 `3311ecba…`，2026-11-28 最终版，以 `system.img` 为准）**

- 基底：/e/OS-R 2.3（Android 11 / SDK 30，`eng.ronnz.20261004.192055`，userdebug）。
- 精简：删除 25 个 /e/ 组件路径 + 8 个权限/overlay 残留，`/system` 已用从 1.95 GiB 降到 1.20 GiB；保留 WebView、BlissLauncher、Quickstep、LatinIME 等关键项。清单见 [docs/17](docs/17-rom-clean.md)。
- `fstab.tn8`：`/data` 改为 `data=ordered`。
- 注入 7 个文件：`chgfix.rc/sh`（修 `charging_started_sound` 空指针导致的框架重启循环）、`nobootanim.rc`（关开机动画，避免 NvMap 自锁崩溃）、`perf-tune.rc`（11-28 基础调优：交互式升频、触控加速 1.734 GHz/200 ms/2 核、I/O）、`ui-tune.rc/sh`、`nvmap-watch.rc`。
- 注意：包里的 `perf-tune.rc` 是 **11-28 基础版**（SHA-256 `0afab0f9b13c5c913f67af5bbd7a3210194d61ad4c54b5ae8b7a061b21b15e02`），**不是** 12-17 的自适应下限版本。

**boot-LP0-fix.img（20 MiB，SHA-256 `bd531634…`）**

- 内核 `3.10.108_Dargons10_V5.10` + `arch/arm/mach-tegra/reset.c` 补丁：把复位处理器的暂存区从只读 `.text.head` 移到可写 `.bss`，修复 LP0 挂起时的写保护 data abort。
- `CONFIG_DEBUG_RODATA=y`；`System.map`：`__tegra_cpu_reset_handler_data = 0xc0990940 (T)` 仍在只读文本段，`tegra_cpu_reset_handler_saved = 0xc0f824a0 (b)` 在 `.bss`。
- **验证状态**：2026-12-04 刷入的同源内核（当时哈希 `7c4247b4…`）在真机上通过写保护检查与 LP0 进入/恢复、随后连续多日休眠正常（[docs/03](docs/03-lp0-sleep-fix.md)）。本次发布的 `boot-LP0-fix.img` 是用**同一源码 commit、同一补丁、同一 gcc 4.9.3 工具链**在 2026-12-19 重新编译的，并把构建者字符串脱敏为 `mocha@mocha-build`；因此哈希与 12-04 版本不同，**尚未在新的真机刷写中复测**；静态校验（配置、符号、boot 结构）已通过。
- 原版未打补丁的 boot 备份哈希为 `783945a6…`（不随包分发，可自行备份）。

**需要自己叠加、不在镜像里的后续工作**

- 12-13 → 12-17 的音频自适应 CPU 下限（播放 312 MHz / 空闲 204 MHz）：需要 Little AI OS 0.15（Release `little-ai-os-v0.15`）+ `system/adaptive-floor/new.rc`（把 `/system/etc/init/perf-tune.rc` 换成它，属组设为 Launcher UID；步骤见 [docs/09](docs/09-adaptive-cpu-floor.md) 与 `system/adaptive-floor/`）。`system/adaptive-floor/apply.sh` 的哈希校验是按“已装 312 MHz 持久化版”设计的，全新刷机后不能直接运行，请手动替换或先参考 [docs/08](docs/08-audio-floor-persist.md)。
- memguard 内存守护：`scripts/memguard.sh` + `scripts/memguard.conf`（[docs/16](docs/16-memguard.md)）。
- 第三方应用（NCRust、Firefox、Fcitx5、PiliPlus、Legado 等）不随 ROM 分发，请从各自来源安装。

**历史产物**

- `e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN.zip`（2026-11-28 10:51，861,748,763 B，SHA-256 `380eda37…`）是**中间产物**：缺 7 个注入文件、仍含 `Browser`/`Backgrounds`，boot 也是旧内核。它不再提供下载；请使用上面的 `CLEAN-final.zip`。

## 六、内核源码与复现

- 源码：<https://github.com/Dargons10/mocha-R21.8>，commit `355a610f767f35684243406fa60351f683f15235`。
- 补丁：`system/sleep-fix/0001-mach-tegra-reset-move-save-buffer-out-of-ro-text.patch`。另需从 `arch/arm/Makefile` 去掉 gcc 不支持的 clang `--target=arm-linux-gnu` 选项（见 [docs/03](docs/03-lp0-sleep-fix.md)）。
- 配置：`tegra12_android_defconfig`，然后必须显式打开 `CONFIG_DEBUG_RODATA=y`（defconfig 默认 `is not set`；不开启则文本段无写保护，LP0 测试会假性通过）。打开新选项时执行一次 `make oldconfig`（`CONFIG_DEBUG_RODATA_TEST` 默认 n）。
- 工具链：gcc 4.9.3（Ubuntu/Linaro 4.9.3-13ubuntu2，arm-linux-gnueabihf）。
- 构建与重打包：

  ```bash
  export ARCH=arm CROSS_COMPILE=<toolchain>/bin/arm-linux-gnueabihf-
  make tegra12_android_defconfig
  # 编辑 .config：CONFIG_DEBUG_RODATA=y，然后 make oldconfig
  make -j8 KBUILD_BUILD_USER=mocha KBUILD_BUILD_HOST=mocha-build KBUILD_BUILD_VERSION=2 zImage
  make -j8 tegra124-mocha.dtb
  python3 system/sleep-fix/repack_boot.py --orig boot-LNX-orig.img \
      --kernel arch/arm/boot/zImage --dtb arch/arm/boot/dts/tegra124-mocha.dtb \
      --out boot-LP0-fix.img
  ```

- 本次构建的版本串：`Linux version 3.10.108_Dargons10_V5.10 (mocha@mocha-build) (gcc version 4.9.3 (Ubuntu/Linaro 4.9.3-13ubuntu2) ) #2 SMP PREEMPT Sat Dec 19 18:13:32 CST 2026`。
- 重打包需要一份 mocha 的 20 MiB 原始 boot 作为模板（保留 header / ramdisk / cmdline）。本机使用的是设备 LNX 分区备份 `boot-LNX-orig.img`（未打补丁，SHA-256 `783945a6ce1d7f0a63af63afe5660f68869e77ded09249be9c5785dea8b43a52`，不随包分发）；也可以直接拿发布包里的 `boot-LP0-fix.img` 作为 `--orig` 模板（它保留了原 ramdisk 与 cmdline，只替换 kernel/dtb 即可）。

## 七、回滚

- 刷回原始 /e/OS-R 2.3 对应包会同时恢复 system 与 boot（注意官方包 boot 含 LP0 问题）。
- 只回滚 boot：`fastboot flash LNX <自备份的 boot.img>`。
- 重分区后的分区表逆操作风险高，不建议；需要时按 [docs/04](docs/04-android11-upgrade.md) 的备份恢复说明处理。
- 刷本包只覆盖 system 与 boot，不动 data；但重分区/解锁/格式化 data 会清空用户数据。
