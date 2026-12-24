# 16GB 重分区 · 一键脚本（Linux / Windows）

适用于 **小米平板 1（mocha，16GB 版）**。把 `APP(system)` 从原厂约 1.25 GiB 扩到 3.000 GiB，重建 `p26..p29` 并格式化为 ext4，使 2.79 GiB 的 Android 11 系统包放得下。

> ⚠️ **有破坏性**：会清除 p26 APP(system)、p27 AP1、p28 CAC、p29 UDA(data) 上的全部内容（系统 + 所有用户数据）。p1..p25 不会动。请先备份，务必只连接这台平板。

## 它做什么

1. **进入 TWRP**：如果你已经在 TWRP，直接使用；如果设备在 Android 且 Bootloader 已解锁，会自动 `adb reboot bootloader` + `fastboot boot twrp.img`（临时启动 TWRP，不写 recovery 分区）。
2. **只读检查 + 试运行**（不写盘）：校验设备为 mocha、16GB 容量三方一致、TWRP 工具齐备；记录 p1..p25 基线；`sgdisk --backup` 把原 GPT 备份到平板 `/tmp/mocha-gpt-backup.bin` 并由电脑拉回本地；`sgdisk --pretend` 干跑新分区表并逐项比对（p26 APP 3.000 GiB、p27 AP1 5 MiB、p28 CAC 402 MiB、p29 UDA 11.026 GiB；p1..p25 不变）。
3. **确认后写入**：只有输入大写 `REPARTITION` 才会真正写 GPT（或用 `--yes` / `-Yes` 跳过确认）。写完立即回读校验、确认磁盘 GUID 未变、`sgdisk --verify` 无问题。
4. **重启回 TWRP**：约 3 分钟，期间不要拔线。
5. **格式化**：确认 p26..p29 节点大小与 by-name 映射正确后，用 `mke2fs -T ext4` 格式化（p26/p28/p29 用 4096 块，p27 用 1024 块），`blkid` + `e2fsck -fn` 校验。
6. 完后提示如何用 TWRP 刷入 `CLEAN-final.zip`（见 [FLASHING.md](../../FLASHING.md)）。

所有核心逻辑都在设备端脚本 `repartition-device.sh`（在 TWRP 里运行），Windows/Linux 只是引导与确认的外壳，两个平台执行的是同一套检查。

## 前置条件

- 小米平板 1 **mocha 16GB**，Bootloader 已解锁，只连接这一台设备。
- 电脑上有 `adb` 与 `fastboot`（Android SDK Platform-Tools）。
- 一个 mocha 的 TWRP 镜像：从官方页面下载 <https://twrp.me/xiaomi/xiaomimipad.html>（TWRP 不允许镜像其下载文件，本项目不分发）。设备**已经在 TWRP 里时不需要镜像**。
- TWRP 内需有 `sgdisk`、`mke2fs`、`e2fsck`、`blkid`（官方 3.4.0-0 与 3.6.0 的 ramdisk 里都确认存在这些工具；一键脚本不再写死 TWRP 版本号）。
- 建议电量 50% 以上并插着 USB；Windows 需允许 PowerShell 运行（脚本通过 `.bat` 以 `-ExecutionPolicy Bypass` 启动，不改系统策略）。

## Windows 用法

1. 下载 `mocha-repartition-tools-v1.zip`（Release `repartition-tools-v1`）并解压，或从仓库取 `system/upgrade/` 下文件。
2. 准备 `adb.exe` / `fastboot.exe`：把 Android SDK Platform-Tools 解压后的 `platform-tools` 文件夹放到 `windows\` 目录里（或把 `adb.exe`、`fastboot.exe` 直接放到 `windows\`，或加入 PATH）。
3. 把 TWRP 镜像改名为 `twrp.img` 放到 `windows\` 目录（也可以运行时按提示输入路径）。
4. **双击 `windows\repartition-16gb.bat`**。
   - 先自动完成只读检查与备份（此时不会写盘），显示摘要；
   - 按提示输入大写 `REPARTITION` 回车；
   - 等待自动写分区表 → 重启回 TWRP（约 3 分钟）→ 格式化；看到绿色“完成”即可。
5. 命令行可选项（在 `cmd` 里执行）：

   ```bat
   powershell -ExecutionPolicy Bypass -File windows\repartition-16gb.ps1 -DryRun
   powershell -ExecutionPolicy Bypass -File windows\repartition-16gb.ps1 -Twrp D:\twrp-3.6.0-mocha.img
   powershell -ExecutionPolicy Bypass -File windows\repartition-16gb.ps1 -Yes -BackupDir D:\mocha-backup
   ```

   - `-DryRun`：只检查 + 备份 GPT，不写盘。
   - `-Twrp PATH`：指定 TWRP 镜像。
   - `-Yes`：跳过 `REPARTITION` 确认（危险）。
   - `-BackupDir DIR`：GPT 备份保存目录（默认当前目录 `mocha-repartition-backup-<时间>`）。

## Linux 用法

```bash
cd system/upgrade
chmod +x repartition-16gb.sh repartition-device.sh

# 1) 先只读检查（不写盘）
./repartition-16gb.sh --dry-run

# 2) 正式执行（自动进入 TWRP，若不在 TWRP 需要 twrp.img 或 --twrp 路径）
./repartition-16gb.sh
# 或： ./repartition-16gb.sh --twrp /path/to/twrp-3.6.0-mocha.img
```

- 如果平板已经手动进了 TWRP：不需要 TWRP 镜像，直接运行即可。
- 如果平板在 Android：脚本会 `adb reboot bootloader` 并 `fastboot boot` 指定的 TWRP；也可自动读取脚本同目录或当前目录的 `twrp.img`。
- 其他选项：`--yes`（跳过确认）、`--backup-dir DIR`、`--twrp PATH`、`--help`。
- 需要 `adb`、`fastboot` 在 PATH 里；脚本只用了 bash + coreutils + adb/fastboot。

## 完成后刷系统

脚本只做分区与格式化，不自动刷 ROM。完成后按屏幕/脚本提示，在 TWRP 里：

```bash
adb push e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip /data/
adb shell sha256sum /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip
adb shell twrp install /data/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip
adb shell twrp wipe data
adb shell reboot
```

（本机升级实测 TWRP 3.4.0-0 的 adbd 不支持 `adb sideload`；3.6.0 未实测，建议统一用 `twrp install` 或 TWRP 界面 Install。Windows 下 `adb` 命令同样可用。）

## 失败与恢复

- **只读检查阶段失败**：尚未写盘，设备无变化；根据报错修正（例如设备不是 mocha、容量不符、未进 TWRP、TWRP 缺工具）。
- **写表后校验失败**：脚本会停止，不会格式化。设备上的原 GPT 备份在 `/tmp/mocha-gpt-backup.bin`，电脑上也有 `gpt-primary-backup.bin`。可在 TWRP 中恢复：`adb shell sgdisk --load-backup=/tmp/mocha-gpt-backup.bin /dev/block/mmcblk0`。
- **等 TWRP 重启超时**：等平板重新进入 TWRP 后**重新运行脚本**即可（它会重新做只读检查与试运行；GPT 已是新布局也没关系，脚本会幂等重写并通过校验，然后继续格式化）。
- 写入时设备端备份路径 `/tmp/mocha-gpt-backup.bin` 在重启后可能消失，电脑上的副本（`mocha-repartition-backup-*/gpt-primary-backup.bin`）是持久备份。

## 验证状态（如实说明）

- 分区边界、GUID、`--resize-table=128`、`p1..p25` 比对、格式化参数、`e2fsck` 判据均**照搬 2026-11-23 实机成功升级用的 `repartition-16gb-reviewed.sh`**。
- 新脚本在 2026-12-25 做了离线模拟测试：用模拟的 `sgdisk`/`mke2fs`/`e2fsck`/`blkid`/`getprop` 与模拟 `adb`，在 Linux 上验证了 `precheck → apply → post` 三阶段、`--dry-run` 不写盘、错误设备号拒绝；并分别在 **bash（Linux 外壳）** 与 **PowerShell 7.4（Windows 外壳）** 下完整跑通全流程；PowerShell 5.1 仅做了语法解析检查，未在真实 Windows 上实跑。
- **这套新脚本还没有在真机上重新跑过一次完整分区**（开发时平板未连接）。第一次真机使用请务必先 `--dry-run` / `-DryRun`，并保留 GPT 备份；如果真机出现与旧实测不一致，请反馈日志。

## 与老脚本的关系

- `repartition-16gb-reviewed.sh`：2026-11-23 实际升级时使用的原版（宿主机 bash 直接调用 adb shell 完成全部步骤）。保留作参考；它要求手动先进 TWRP，且写死 `TWRP 3.4` 前缀。
- `repartition-device.sh`：设备端三阶段脚本（新）。
- `repartition-16gb.sh`（Linux）/ `windows/repartition-16gb.bat` + `.ps1`（Windows）：一键外壳（新）。
