# mocha 定制刷机包 · 改动说明

> **2026-12-19 发布说明**：仓库 Release `mocha-clean-v1` 提供的 `e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip` 是用**最终 `work/system.img`** 与重新编译的 LP0 修复 boot 重新打包的版本（离线校验通过，未重新真机刷写）。本文档里 11-28 10:51 的旧 `CLEAN.zip` 是中间产物，缺少后来注入的 7 个文件，不再提供下载。刷机步骤以 [FLASHING.md](../FLASHING.md) 为准。

生成时间：2026-11-28
基础包：`~/下载/e-2.3-r-20261004-UNOFFICIAL-mocha.zip`
（`post-build=…eng.ronnz.20261004.192055`，与设备当前系统同版本）

## 产物

| 文件 | 大小 | sha256 |
|---|---|---|
| `rom/dist/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN.zip` | 861,748,763 B | `380eda37135c19f1b730c1758fb4a5c78fc5511cb0d61c0dc2aaaeb4dcc234b8` |
| `rom/work/system.img`（fastboot 直刷用，最终版） | 3,001,024,512 B | `3311ecba137a927f1c3c6b1fcd790f9f1bfd6cae94eee504b5a3e4a77efe8d2d` |

> 最终版已在原基础上补入 `chgfix.rc`、`nobootanim.rc`、`chgfix.sh`、`ui-tune.rc`、`ui-tune.sh`、`nvmap-watch.rc`、`perf-tune.rc` 共 7 个文件，并删净 `product/app/Browser`、`product/app/Backgrounds`。上面 zip 那份是更早的中间产物，与最终 `system.img` **不再一致**，以 `system.img` 为准。

`unzip -t` 通过；zip 里的 `system.new.dat.br` 解压后与 `system.img` **逐字节一致**（sha256 相同）。

## 镜像事实

```
文件系统         ext4, 4096 B/块
总块数           732672  → 3,001,024,512 B = 2.79 GiB
改动前已用       476049 块 = 1.95 GiB
改动后已用       315690 块 = 1.20 GiB   （释放 749 MB）
文件数           4007 → 3949
e2fsck -fn       干净（零错误）
```

## 删掉的组件

25 个删除路径，逐个 `debugfs` 复查全部返回 `File not found`，零残留。完整清单与保留项见 `优化总览-交付.md`。

## 新增的 7 个文件

`/system/etc/init/`：`chgfix.rc`、`nobootanim.rc`、`perf-tune.rc`、`ui-tune.rc`、`nvmap-watch.rc`（均 0644，`system_file`）
`/system/bin/`：`chgfix.sh`（0755，0:2000）、`ui-tune.sh`（0755，0:0）

> 写文件时 **mode 必须带文件类型位**：`0100644` 而非 `0644`。传 `0644` 会让 inode 变成 `bad type`，e2fsck 报「无效的模式」。

## 改掉的文件

1. **`/system/vendor/etc/fstab.tn8`** —— 核心改动，`/data` 行：
   `noatime,nosuid,nodev,data=writeback,noauto_da_alloc` → `noatime,nosuid,nodev,data=ordered`
   其余参数（`wait,check,formattable,encryptable=…MDA,reservedsize=128M`）原样保留。
   `/cache` 未动（cache 坏了只是丢缓存，不影响开机）。
2. 删除残留配置（8 个）：
   - `/system/etc/permissions/privapp-permissions-com.android.vending.xml`
   - `/system/etc/permissions/privapp-permissions-com.google.android.gms.xml`
   - `/system/etc/permissions/privapp-permissions-foundation.e.advancedprivacy.xml`
   - `/system/etc/permissions/permissions_com.stevesoltys.seedvault.xml`
   - `/system/etc/sysconfig/eos-allowlist.xml`
   - `/system/etc/sysconfig/whitelist_com.stevesoltys.seedvault.xml`
   - `/system/etc/microg.xml`
   - `/system/product/overlay/mapsOverlay.apk`

`ro.control_privapp_permissions` 未设置，userdebug 默认 `log` 不 `enforce`，所以这些权限 XML 残留本身无害，删除只为干净。

## 保留的关键项（删了会开不了机 / 没法用）

- `product/app/TrichromeLibrary`(96.5M) + `product/app/BrowserWebView`(4.5M)：Android System WebView 运行时
- `product/app/LatinIME`(61.9M)：唯一输入法
- `priv-app/BlissLauncher` + `app/BlissIconPack`：桌面
- `priv-app/SettingsIntelligence`、`LineageParts`、`LineageSettingsProvider`、`SettingsProvider`
- `priv-app/NetworkStack`、`Shell`、`MediaProviderLegacy`、`PackageInstaller`、`DocumentsUI`、`DownloadProvider`、`MtpService`、`ExternalStorageProvider`、`ProxyHandler`、`FusedLocation`、`DynamicSystemInstallationService`、`NetworkPermissionConfig`、`LocalTransport`
- `Telecom`、`TeleService`、`TelephonyProvider`、`MmsService`（`Message` 删了但电话框架留着）
- `KeyChain`、`CertInstaller`、`ManagedProvisioning`、`Bluetooth`、`CompanionDeviceManager`、`CaptivePortalLogin`、`SecureElement`、`VpnDialogs`、`BackupRestoreConfirmation`、`SharedStorageBackup`、`TimeKeep`
- `app/PdfViewer`(28.7M)：看 PDF 用

## 打包链路踩的两个坑（复现时会遇到）

1. **`system.transfer.list` 第 2 行的数字不是镜像大小。** 原包这里是 `473586`，但它等于 `new 块 + zero 块`之和；真实镜像大小要按所有范围里最大的块号取，得到 `732672`，与 ext4 超级块 `Block count` 一致。按 473586 建镜像，`e2fsck` 会在「读取块 720896 的位图」处失败。
2. **`transfer.list` 里有 3 条超界的旧布局残留指令**（`new 720896,720897`、`zero 720384,720831` 等），来源是上一个更大的镜像布局。必须钳到 `[0, 732672)`，且跳过 `new` 时仍要从 `new.dat` 消费对应字节，否则后续流会错位。

校验方式：`new.dat` 字节数必须严格等于 `Σ new 范围 × 4096`（原包 464817×4096 = 1,903,890,432，吻合）。

## 刷机流程

**前置：解锁 bootloader（会清空 /data），电量必须 >50%。**

### 方案 A：fastboot 直刷（推荐，最少变量）

```bash
adb reboot bootloader
fastboot oem device-info          # 只读确认
fastboot oem unlock               # Tegra 老 bootloader，屏上确认
fastboot flash LNX boot.img
fastboot flash APP system.img
fastboot reboot
```

不走 zip、不碰 transfer.list、不需要 TWRP，最省事。

### 方案 B：TWRP 卡刷（备用）

```bash
fastboot boot ~/下载/twrp-3.4.0-0-mocha.img
# TWRP 起来后关闭 Zip signature verification（本包未签名）
adb sideload rom/dist/e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN.zip
```

宿主脚本：`rom/flash.sh`（默认只读检查，`check|unlock|flash-fastboot|flash-twrp`）。

## 回滚

回滚物就是原始包本身，不是 TWRP 备份：

```
~/下载/e-2.3-r-20261004-UNOFFICIAL-mocha.zip
```

它会同时恢复 system 和 boot，且是签名过的原厂 OTA。另有 `backups/boot-LNX-20261128.img`（20,971,520 B，md5 `2bd2f84356a7f3b436db1b8aa25c44eb`）可单独恢复 boot。

## 这个包做不到的三件事

1. **ART 编译不会进包。** `dex2oat` 产物在 `/data/dalvik-cache`，刷完才生成。要全量 speed 得刷完跑 `pm compile -m speed -a`。
2. **插拔数据线重启改不了。** 触发点在 `boot.img` 里 6.1 MB 的 zImage（bq2419x / palmas PMU 逻辑），要内核源码 + 交叉编译器。
3. **触摸驱动每秒 16.8 条 `dev_info` 刷屏改不了。** 同样在内核。

## 附带发现

`build.prop` 里 `ro.secure=0`、`ro.adb.secure=0`、`ro.debuggable=1`、`persist.sys.root_access=2` —— **设备在线时 `adb root` 直接就是 root**。所以 fstab 那条改动其实不必等解锁：`adb root` + `adb disable-verity` + `adb remount` 就能直接改 `/system/vendor/etc/fstab.tn8`。改包和解锁是两条独立的路，可以并行。
