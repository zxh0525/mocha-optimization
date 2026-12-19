# Mocha 瓶颈分析（Phase 1 结论）

依据：`logs/diag-20261128-0001/`，85 项采集。全部数字可在原始文件复现。
原则：**内存不够，不是性能不够。** CPU 温度 49.5 °C、GPU 空闲 72 MHz、/data 只用 5%，三项都说明硬件没被压榨到极限。

## 分级总览

| 级别 | 问题 | 证据强度 | 预计收益 | 风险 |
|---|---|---|---|---|
| P0 | microG 整套常驻（顶 Google 包名） | 强 | 高（常驻内存） | 低（可逆） |
| P0 | /e/ 云服务常驻后台 | 强 | 中高 | 低（可逆） |
| P0 | ~~重复 launcher 常驻~~ 已撤销 | — | 无 | — |
| P1 | ThemePicker 空缓存占 106 MB（疑似泄漏） | 强 | 高 | 待查 |
| P1 | 触摸驱动每秒 16.8 条 KERN_INFO 刷屏 | 强 | 中（RT 线程+日志） | 改驱动，Phase 8 |
| P1 | 内存回收/交换参数 | 中 | 待测 | 中（需对照） |
| P2 | SELinux Permissive | 强 | 无（合规问题） | 无（构建自带，不改） |
| P2 | 电池实际在放电 | 强 | 阻塞项 | 硬件层面 |

---

## P0-1：microG 整套常驻（顶 Google 包名）

**现象**：四个包全是 microG，不是「GMS + microG 两套」。
- `com.google.android.gms` → `/system/priv-app/GmsCore`，`versionName 0.3.2.240913-22`
- `com.android.vending` → `/system/priv-app/FakeStore`，假商店，与 GmsCore 同签名键 `b4addb29`
- `com.google.android.gsf` → `/system/app/GsfProxy`，`v0.1.0`
- `org.microg.gms.droidguard` → `/system/priv-app/DroidGuard`，`0.1.0-15-g821d631`

真 GMS 的 `versionName` 是 `24.x` 形态，这里全是 microG 的 `0.3.2.x` / `0.1.0`；`privapp-permissions` 白名单了 `android.permission.FAKE_PACKAGE_SIGNATURE`，是 /e/OS 的签名欺骗做法。所以进程 `gms`、`gms:persistent` 是 microG 的进程。

**为什么是问题**：占用最贵的常驻配额（两进程合计约 88 MB RSS），持续后台唤醒，而用户完全不用。

**已执行**：`pm disable-user --user 0 com.google.android.gms`（2026-11-28 00:17）。MemFree 77,288 → 89,384 kB（三轮中位 79,924 → 87,300 kB），进程 209 → 206，`systemui` 存活、前台仍为 blisslauncher、30 秒内 0 FATAL/0 ANR。

**剩余动作**：`gsf` / `vending` / `droidguard` 三个是空转壳，停用收益主要是清残余唤醒。

**风险**：低。停用后依赖 Google 登录/推送的应用会失效（本机没有这类应用）。回滚 `pm enable <pkg>`。

## P0-2：/e/ 云服务常驻

**现象**：`foundation.e.drive` 49 MB、`browser` 47 MB、`accountmanager` 51 MB、`advancedprivacy` 84 MB 同时在内存。

**建议动作**：只保留真正在用的。`advancedprivacy` 是 /e/ 的隐私面板，若不用可停；drive/mail/calendar/notes/tasks 若不用 /e/ 云账户，可整组停用。

**风险**：停 accountmanager 可能影响 /e/ 账户同步。逐项停、逐项观察。

## P0-3：重复 launcher（**已撤销，不是问题**）

**原判断**：默认桌面是 `foundation.e.blisslauncher`（117 MB），但 `com.android.launcher3` 仍在内存（57 MB），以为是双 launcher。

**核查结果（2026-11-28）**：`com.android.launcher3` 的 `codePath` 是 `/system/system_ext/priv-app/TrebuchetQuickStep`，`versionName=11`，它是 **AOSP QuickStep**，当前**最近任务就是它在提供**——`com.android.launcher3/com.android.quickstep.RecentsActivity` 挂着 recents task 树（StackId=75），`mRecentsComponent` 为 `null`。

**结论**：停掉它会让最近任务键/手势直接失效。**从 P0 移除，不停用。** 57 MB 是 recents 的必要代价。

---

## P1-1：触摸驱动每秒 16.8 条 `Calibration start!`（已查清，当前无法压掉）

**现象**：`atmel_mxt_ts 3-004a: Calibration start!` 恒定 **16.81 条/秒**，占内核日志缓冲区 **98.3%**（23,194 / 23,596 行）。相邻时间戳集中在 **48–49 ms** 与 **63 ms**，平均 ~57 ms。

**不是**触摸事件驱动：23 分钟里用户跑过游戏（前台 + 音频 + GPU 忙），负载和屏幕状态都变过，速率从 16.92 到 17.52 几乎无起伏 → **固定周期的内部循环**。IRQ 320 实测 41.9 次/秒，日志:中断 ≈ **1 : 2.5**，不是每次中断都打。

**代价（实测）**：`irq/320-atmel_m` 累计 72.35 s / 运行 5,641 s ≈ **1.26% 单核**，但它是 **RT 优先级绑 CPU0**，抢调度比 CPU 时间更值得警惕；`logd` 另占 0.57%。控制器本身无 I2C 错误、无 reset、无 bootloader 消息。

**为什么压不掉（三条路全堵死）**：
1. 从 `/dev/kmsg` 取原始首字段为 `6` = **KERN_INFO**，是 `dev_info()` 硬打印，不是 `dev_dbg`
2. `dynamic_debug/control` 里 18 个 atmel 调用点 flags 全 `_`，且 **`Calibration` 这条根本不在列表里**，`+p/-p` 无效
3. `CONFIG_TOUCHSCREEN_ATMEL_MXT=y` 内建，无模块参数可调；降 printk 级别只影响控制台，不解决环形缓冲区被吃

**处置**：改驱动一行 `dev_info` → `dev_dbg`（改完还能用 dynamic_debug 临时开回来，可逆），需要重编内核 + 刷 boot 分区，**归入 Phase 8**。当前状态不动。

**次生影响**：日志缓冲区被完全占用，OOM 历史不可回溯；另发现 audit 也在溢出（`audit: rate limit exceeded`），主源是图形栈的 ioctl denied。完整报告见 `p1-1-touch-calibration.md`。

---

## P1-2：内存回收参数

**现象**：swap 用了 21%，`pswpout 44,267` 页，`pgsteal_kswapd_high 662,112` 页，kswapd 长期在工作。

**为什么先不动**：任务书明确禁止盲目扩 zram、禁用 LMKD、频繁清缓存。当前 zram 768 MB / lz4 / 压缩比 3.37 是合理配置。真正的问题是**常驻进程太多**，先减负再看参数。

**建议顺序**：先做 P0 三件（减负），再重新采一次内存基线；若压力仍高，才考虑 LMKD 阈值或 zram 对照实验。

## P1-3：ThemePicker 空缓存占 106 MB

**现象**：`com.android.wallpaper` PSS 106,616 kB，其中 **Native Heap 65,416 kB 私有脏页**；OOM 状态 `CRE`，`cached=true empty=true`。`codePath=/system/system_ext/priv-app/ThemePicker`，进程类 `com.android.customization.picker.CustomizationPickerApplication`。

**它不是什么**：不是动态壁纸。`mWallpaperComponent = com.android.systemui/.ImageWallpaper`、`mDefaultWallpaperComponent=null`，跑的是静态图像壁纸，没有 live wallpaper 在合成。

**为什么是问题**：一个已经被判定为空（empty）的缓存进程，仍持有 65 MB 原生私有脏页。正常空进程会被 LMKD 立刻回收，它没有——说明预览图缓存或原生分配没有释放路径。这是**泄漏型**占用，不是「打开设置就会 GC 掉」的临时缓存。

**处置**：先做 `am force-stop com.android.wallpaper` 看是否回落；若回落则确认泄漏，Phase 3 从这条切，不用动任何系统参数。

**风险**：极低。ThemePicker 只在「设置→个性化」里用得到，强停不影响桌面和壁纸显示。

---

## P2-1：SELinux Permissive（已查明，不需处理）

**现象**：`getenforce` = Permissive，`/sys/fs/selinux/enforce` = `0`，dmesg 有大量 `avc: denied ... permissive=1`。

**来源已查明**：`/proc/cmdline` 含 `androidboot.selinux=permissive`。`/system/etc/init/hw/init.rc`（1091 行）及 `/system /product /vendor /odm` 的 init 目录里 **selinux / setenforce 零命中**。

**结论**：不是被人为 `setenforce 0`，是 boot image 的 cmdline 带来的，**重启自动保持，不会回弹成 Enforcing**（除非刷 boot 分区）。

**处理**：用户明确要求保持关闭状态。当前状态就是所需状态，**不做任何改动**。任务书「不关 SELinux」的原意是防止在未评估的情况下把 Permissive 切成 Enforcing（那会立刻搞坏服务和 HAL），与此处方向相反，不构成冲突。想恢复 Enforcing 才需要刷 boot 分区改 cmdline，属高风险，不列入计划。

## P2-2：电池实际在放电

**现象**：电量 14%，`current_now = −453,000 µA`（−453 mA），但系统状态显示 Charging。

**影响**：插着 USB 仍在掉电，说明供电不足（USB 口 500 mA 级别撑不住 2 GB 平板的待机功耗）。这是硬阻塞：Phase 5/9 的所有功耗、温度、性能对照在充满电前都不可信。

**建议**：换 2A 以上充电器充满到 100%，测试期间保持插电并记录电流方向。

---

## 明确不做（按任务书约束）

- 不超频、不锁最高频、不关温控
- 不盲目扩大 zram、不禁用 LMKD、不频繁清缓存
- 不删除系统 APK，只用 `pm disable-user` 可逆停用
- 不关闭 SELinux（也不切回 enforcing；已查明是构建 cmdline 自带，保持现状）
- 不在未验证依赖的情况下停用系统组件

## 执行顺序建议

1. 先解决**电池**（充满电），否则所有对照测试无效。
2. Phase 2 做 P0 三件（microG 整套、/e/ 云服务、重复 launcher），每停一项重采一次内存。
3. P1-1 触摸刷屏单独诊断，与内存优化并行。
4. 内存参数（P1-2）等减负后重新评估，不要提前动。
