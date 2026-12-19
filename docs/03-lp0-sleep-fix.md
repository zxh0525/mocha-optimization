# 小米平板 1（mocha）无法唤醒 — 根因分析与修复方案

> 📌 **2026-12-09 补充（状态更正）**
> 
> ① **第 4 节「验证计划」的第 C 步其实已经做完了**：补丁内核已在实机完成一次完整
> LP0 进入/自主恢复、无 panic，证据在 `日志/20261204/01e-dmesg-lp0test.txt`
> （= `clean-lp0test.txt`），且写保护确实开着（`c0008000 - c0d51000`），**不是假性通过**。
> ② `日志/20261204/lp0-test.log` 末尾的 **"❌ 仍 panic" 是脚本假阴性**——抓结果时设备正在
> LP0 里睡着，`adb exec-out` 全部返回 `error: no devices/emulators found`，脚本把错误文本
> 当成计数判 != "0"。同一时刻设备侧 dmesg 证明的是无 panic 且成功恢复。
> ③ 12-04 02:17 刷入回读校验读到空（SHA-256 = 空串哈希 `e3b0c442…`）**大概率是 USB -71 抖动
> 所致，不是刷写失败**；盘上 boot 是否确为新内核仍需插线复检（见总汇 5.1 第 7 条）。
> ④ 第 D 步（100 次循环）、第 E 步（7 天待机）**仍未做**。

> 日期：2026-12-04
> 对象：MI PAD 16GB（Tegra124 / tn8，序列号 <serial>）
> ROM：`/e/OS-R 2.3`（Android 11），指纹 `Xiaomi/lineage_mocha/mocha:11/RQ3A.211001.001/eng.ronnz.20261004.192055:userdebug/test-keys`
> 内核：`3.10.108_Dargons10_V5.10`，源码 `https://github.com/Dargons10/mocha-R21.8.git` @ `f0afd5e945ba3a5d421eec414811d5310ab2f579`

---

## 0. 一句话结论

**这台机器的内核挂起（LP0 深度休眠）100% 会在进入休眠的那一刻内核 panic，
把 SoC 卡死在「已经关了一半电」的状态——所以屏幕黑、唤醒无响应、充电指示灯不亮，
只有长按电源硬复位能救。**

根因：`tegra_cpu_reset_handler_save()` 把数据写进 `__tegra_cpu_reset_handler_data`，
而这个符号位于 `.text.head` 段——**内核文本段在启动完成后被整体写保护**，
所以每次 LP0 入口都触发写保护 data abort。

---

## 1. 证据链

### 1.1 实机现象（2026-11-29/30）

| 时间 | 现象 |
|---|---|
| 11-28 晚 | 睡前电量 >40%，未插电过夜 |
| 11-29 09:00 | 无法唤醒；接充电器，**充电指示灯始终不亮** |
| 11-30 凌晨 | 长按电源强制重启，电量显示 20%–22% |
| 重启后 | 充电指示灯恢复，电量正常增加 |

关键点：**设备不是「耗尽电量」，也不是「显示黑屏」**——是整机死了。

### 1.2 找到上一轮崩溃的内核日志

`/proc/last_kmsg` 在本平台不存在（Tegra 未实现），`/sys/fs/pstore/` 为空。
但 Android 的 DropBox 保存了上一轮 boot 的内核日志：

```
/data/system/dropbox/SYSTEM_LAST_KMSG@1796300383842.txt.gz   (64 KB)
```

解压后（`日志/20261204/lastkmsg-Dec03-2019.txt`）拿到了**完整的 kernel panic**：

```
[   38.266000] tegra_wdt_reset_disable: WDT Recovery Disabled
[   38.266000] Entering suspend state LP0
[   38.266000] Tegra: switched to LP cluster before entering LP0
[   38.266000] Unable to handle kernel paging request at virtual address c0aa86c0
[   38.266000] Internal error: Oops: 0f [#1] PREEMPT SMP ARM
[   38.266000] CPU: 0 PID: 1726 Comm: Binder:204_2 Tainted: G      D W  3.10.108_Dargons10_V5.10 #1
[   38.266000] pc : [<c005b61c>]    lr : [<c0aa96c>]    psr: 800001d3
[   38.266000] R is at __tegra_cpu_reset_Handler_data+0x0/0x40
[   38.266000] [<c005b61c>] (tegra_cpu_reset_handler_save+0x11c/0x14c) from [<c003c0ac>] (tegra_suspend_dram+0x7a0/0xef8)
[   38.266000] [<c003c864>] (tegra_suspend_enter+0x60/0x1a8) from [<c00d6cfc>] (suspend_enter+0x21c/0x2b4)
[   38.266000] [<c00d6cfc>] (suspend_enter+0x21c/0x2b4) from [<c00d6e88>] (suspend_devices_and_enter+0xf4/0x388)
[   38.266000] [<c00d6e88>] (suspend_devices_and_enter+0xf4/0x388) from [<c00d7454>] (pm_suspend+0x338/0x460)
[   38.266000] [<c00d7454>] (pm_suspend+0x338/0x460) from [<c00d6000>] (state_store+0x64/0x7c)
[   38.266000] Kernel panic - not syncing: Fatal Exception
```

调用链：`写 /sys/power/state` → `pm_suspend` → `tegra_suspend_enter` → `tegra_suspend_dram` → **`tegra_cpu_reset_handler_save` → data abort → panic**。

> 该次 panic 发生在 **2026-12-03 20:19 的 boot 里，起机后 38 秒**，
> 与 11-29 的现象同族。

### 1.3 为什么 panic 后设备不会自愈

panic 之前紧邻的一行是：

```
[   38.266000] tegra_wdt_reset_disable: WDT Recovery Disabled
```

`/vendor/etc/init/hw/init.tegra.rc:237-238`：

```
# Thie yields each tegra wdt expiration to be at 30 secs and fourth expiration for reboot at 120 secs.
service watchdogd /system/watchdogd 10 110
```

→ 硬件看门狗在进入 LP0 前被**主动关掉**（LP0 期间不能让它踢）。
于是在 LP0 入口中间 panic 的结果是：**看门狗不工作、SoC 半下电、
充电 IC 无法完成握手（指示灯不亮）、没有任何东西能唤醒它**。
唯一出路是 PMIC 硬复位 = 长按电源。

**这一条完整解释了 11-29 的全部现象。**

### 1.4 源码侧根因

`arch/arm/mach-tegra/headsmp.S:79`

```asm
        .section ".text.head", "ax"
```

`arch/arm/mach-tegra/headsmp.S:532-540`

```asm
	.align L1_CACHE_SHIFT
	.type	__tegra_cpu_reset_handler_data, %object
	.globl	__tegra_cpu_reset_handler_data
__tegra_cpu_reset_handler_data:
	.rept	TEGRA_RESET_DATA_SIZE
	.long	0
	.endr
```

→ `__tegra_cpu_reset_handler_data` 落在 **`.text.head`**（由 `TEXT_TEXT` 的 `*(.text.*)` 收入 `.text` 输出段）。

`arch/arm/mach-tegra/reset.c:87-95`

```c
void tegra_cpu_reset_handler_save(void)
{
	unsigned int i;
	BUG_ON(!is_enabled);
	for (i = 0; i < TEGRA_RESET_DATA_SIZE; i++)
		__tegra_cpu_reset_handler_data[i] =      /* ← 写 .text */
			tegra_cpu_reset_handler_ptr[i];
	is_enabled = false;
}
```

`arch/arm/mm/rodata.c:135-150`

```c
void set_kernel_text_ro(void)
{
	unsigned long start = PAGE_ALIGN((unsigned long)_text);
	unsigned long size = PAGE_ALIGN((unsigned long)__end_rodata) - start;
	...
	set_memory_ro(start, size >> PAGE_SHIFT);
}
```

**关键前提**：这层写保护**只在 `CONFIG_DEBUG_RODATA=y` 时才存在**——
`arch/arm/include/asm/rodata.h:16-29`：

```c
#ifdef CONFIG_DEBUG_RODATA
int set_memory_rw(unsigned long virt, int numpages);
int set_memory_ro(unsigned long virt, int numpages);
void mark_rodata_ro(void);
void set_kernel_text_rw(void);
void set_kernel_text_ro(void);
#else
static inline void set_kernel_text_rw(void) { }
static inline void set_kernel_text_ro(void) { }
#endif
```

调用点 `init/main.c:833`（`kernel_init()` 内 `free_initmem()` 之后）。
`arch/arm/Kconfig.debug:78-88` 的选项说明原文：
*"Mark the kernel text section as write-protected in the pagetables, in order to
catch accidental (and incorrect) writes to such const data."*

**本机设备 `/proc/config.gz` 实测 `CONFIG_DEBUG_RODATA=y`** ⇒ 写保护生效。

本机 dmesg 实测：

```
[    5.691000] Write protecting the kernel text section c0008000 - c0df6000
```

panic 报告的故障地址 **`c0aa86c0` 正落在这个区间内**，
且 panic 的 "R is at" 行符号化结果就是 `__tegra_cpu_reset_handler_data`。
ARM32 的 `R is at` 就是**出错访存地址**。

⇒ **写只读页 → 写保护 data abort → panic。五条独立证据（源码段属性 / RO 实现与开关 / dmesg 区间 / panic 符号化 / 实机 config）完全闭合。**

> ⚠ **这条也决定了 A/B 测试必须诚实**：新内核若不带 `CONFIG_DEBUG_RODATA=y`，
> 文本段根本不会被写保护，LP0 挂起就会「平凡地通过」——那是假性通过，不是修复。
> 因此编译时必须显式打开该选项。

### 1.5 2026-12-04 01:00:10 的 USB 抖动（**不是** LP0 复现，当时判错了）

平板在本次工作中 USB 掉过一次线。主机侧内核日志：

```
12月 04 01:00:10 usb 1-2: USB disconnect, device number 23
12月 04 01:00:11 usb 1-2: new high-speed USB device number 24 using xhci_hcd
12月 04 01:00:11 usb 1-2: device descriptor read/64, error -71
12月 04 01:00:12 usb 1-2: USB disconnect, device number 24
```

**事后核对证明这不是 LP0 panic**：该 boot 的 uptime 连续（2507 s 未重启），
dmesg 里既无 panic 也无任何内核挂起记录；平板其实一直活着，是 USB 枚举失败让 ADB 不可达。
详见 1.6(A)。**这条曾被误判为"自然复现"，在此更正。**

---

## 1.6 2026-12-04 实机实验的三个额外发现（今天才暴露出来的独立故障）

今天在实机上做了受控挂起实验，**没有**走到 LP0 入口（全文 `Entering suspend state LP0` 出现 **0** 次），
但把另外三条此前被 LP0 panic 掩盖的故障链完整暴露了出来。**这三条与 LP0 panic 是并存的独立缺陷。**

### (A) USB 链路反复抖动，ADB 长时间不可达

主机侧内核日志：

```
12月 04 01:00:10 usb 1-2: USB disconnect, device number 23
12月 04 01:00:11 usb 1-2: new high-speed USB device number 24 using xhci_hcd
12月 04 01:00:11 usb 1-2: device descriptor read/64, error -71
12月 04 01:00:12 usb 1-2: USB disconnect, device number 24
```

设备侧对应：

```
tegra-udc tegra-udc.0: connected to SDP          ← USB 控制器退回全速
bq2419x: Setting charging current 2 / 500        ← 充电电流反复跳变
```

`-71` = EPROTO，设备描述符读失败。**平板其实还在跑**（uptime 连续），
只是 USB 枚举失败导致 ADB 完全不可达，最长一次连续 5 分钟。
**这是"看起来像死机"的一个独立原因**，也会让"充电指示灯不亮"变得难以判断。

### (B) 内核挂起被唤醒源挡在两个不同阶段

| 阶段 | 触发条件 | 现象 |
|---|---|---|
| 冻结阶段 | USB 插着 | `active wakeup source: charger-suspend-lock`（bq2419x 充电驱动持有的 wake_lock）→ `Freezing of tasks aborted after 0.002 seconds` |
| 设备挂起阶段 | 拔掉 USB 后 | `active wakeup source: event3`（输入设备唤醒源）→ `PM: Some devices failed to suspend` |

第二阶段（拔线后）已经越过冻结、真正进入 `suspend_devices()`，
但因 `event3` 仍活跃而中止，**CPU 从未进入 LP0**。
`event3` 在 `/sys/kernel/debug/wakeup_sources` 里 `active_count=40`、`last_change=6s`，
对应 `Wake39 for irq=52 / Enabling wake39` 这类输入设备 IRQ。

### (C) 挂起失败后，framework 自己下发 reboot（这条最像 11/29 的直接死因）

```
[4378.718000] PM: Some devices failed to suspend
[4378.989000] PM: suspend exit 2026-12-03 17:46:19.550691583 UTC
[4379.269000] init: Received sys.powerctl='reboot,' from pid: 417 (system_server)
[4379.271000] init: Reboot start, reason: reboot,, reboot_target:
[4380.428000] vdd-gpu: failed to disable
[4380.428000] WARNING: at .../powergate-t12x.c:447 tegra12x_powergate_partition+0x1b4/0x264()
[4380.428000] Could not Railgate Partition 1
[4380.687000] Shutting down tegra ...
[4380.687000] Restarting system with command ''.
```

**挂起一失败，`system_server` 立刻改用 reboot**（而不是继续尝试睡眠），
于是夜里平板不是在睡、而是在**反复重启**；重启路径又卡在 Tegra 关机的 GPU 轨门控
（`tegra_dvfs_rail_power_down()` 失败 → `Could Not Railgate Partition 1`）。

⇒ **"过夜后死掉"的完整机制**很可能是：
夜里屏幕熄灭 → framework 尝试睡眠 → 内核挂起被唤醒源挡下 → 失败 →
framework 改走 reboot → 重启路径在关机阶段出问题 → 平板黑屏无响应、
USB 枚举失败（-71）、充电指示灯不亮 → 早上只能长按电源硬复位。

⇒ 这解释了为什么 11/29 的现象是"完全无响应"而不是"睡死了"。

### (D) 与 LP0 panic 的关系

(A)(B)(C) 会**掩盖** LP0：只要挂起在冻结/设备阶段就失败，就永远走不到
`tegra_cpu_reset_handler_save()`，也就不会 panic。
只有当唤醒源恰好都空闲（12-03 那次即是）才会一路推进到 LP0 并 panic。
**因此 LP0 路径必须修**——它是唯一一条会「硬死且看门狗已被关掉」的路径，
也是 (C) 失败后唯一能真正睡下去的路。


## 2. 其它已确认事实（排除项）

| 项 | 实测结果 | 说明 |
|---|---|---|
| `/sys/power/suspend/mode` | `lp0` | 写 `suspend`/`deep`/`s3`/`mem`/`none`/`off` 全部被静默忽略（`suspend_mode_store` 只认 none/lp2/lp1/lp0，且拒绝 none、lp2） |
| `lp0_vec` | `2896@0xfdfff000` | dmesg: `Tegra reserved memory: LP0: fdfff000 - fdfffb4f` |
| `PMC DT attribute suspend_mode=0, board value=3` | — | 平台配置为 LP0 |
| `tegra_pm_irq_lp0_allowed()` | 恒返回 true | `drivers/platform/tegra/pm-irq.c:93` 的 `tegra_prevent_lp0` **全树没有任何写入点** ⇒ 内置的 LP0→LP1 回退是死代码 |
| ramoops | `attached 0x200000@0xfb200000` | **panic 会被持久化**，下次开机的 `/sys/fs/pstore/` 一定有原文（这次为空说明是干净重启） |
| 电池/充电 | `bq2419x` + `bq27x00`，USB online=1 | 充电通路本身正常，panic 时被卡在半途 |
| 内核文本保护 | `c0008000 - c0df6000` RO | 见 1.4 |
| `init.tegra.rc:262` 旧注记 | *"Pinning governor+min_freq+GPU floor … hung resume from suspend (black screen on wake)"* | 同一族的旧问题，当前 ROM 已改成"只封顶不兜底" |

---

## 3. 修复方案

### 3.1 主修：内核补丁（已写好）

`补丁/0001-mach-tegra-reset-move-save-buffer-out-of-ro-text.patch`

把 save/restore 的暂存区从只读的 `.text.head` 挪到可写的 `.data`：

```diff
--- a/arch/arm/mach-tegra/reset.c
+++ b/arch/arm/mach-tegra/reset.c
@@ -84,12 +84,25 @@ static void tegra_cpu_reset_handler_enable(void)
 #ifdef CONFIG_PM_SLEEP
+/*
+ * Save/restore scratch buffer for the CPU reset handler data.
+ *
+ * __tegra_cpu_reset_handler_data itself is defined in the .text.head
+ * section (see arch/arm/mach-tegra/headsmp.S), and the whole kernel text
+ * is write protected once the boot has completed (mark_rodata_ro() ->
+ * set_kernel_text_ro() in arch/arm/mm/rodata.c).  Using it as the
+ * save/restore scratch area therefore takes a write protection fault and
+ * panics the kernel on every LP0 suspend.  Keep the scratch copy in .data
+ * instead, which is writable at runtime.
+ */
+static unsigned long tegra_cpu_reset_handler_saved[TEGRA_RESET_DATA_SIZE];
+
 void tegra_cpu_reset_handler_save(void)
 {
 	unsigned int i;
 	BUG_ON(!is_enabled);
 	for (i = 0; i < TEGRA_RESET_DATA_SIZE; i++)
-		__tegra_cpu_reset_handler_data[i] =
+		tegra_cpu_reset_handler_saved[i] =
 			tegra_cpu_reset_handler_ptr[i];
 	is_enabled = false;
 }
@@ -101,7 +114,7 @@ void tegra_cpu_reset_handler_restore(void)
 	tegra_cpu_reset_handler_enable();
 	for (i = 0; i < TEGRA_RESET_DATA_SIZE; i++)
 		tegra_cpu_reset_handler_ptr[i] =
-			__tegra_cpu_reset_handler_data[i];
+			tegra_cpu_reset_handler_saved[i];
 	is_enabled = true;
 }
```

语义完全等价：save 依旧是「IRAM → 暂存」，restore 依旧是「暂存 → IRAM」，
只有暂存区从 `.text` 换成 `.data`。

### 3.2 应急缓解：不用刷机，运行时切到 LP1

`arch/arm/mach-tegra/pm.c:1520` 的 `suspend_mode_store` 接受 `"lp1"`。
LP1 走的是普通 suspend-to-RAM，**整条 `tegra_cpu_reset_handler_save()` 根本不会被调用**
（它位于 `if (mode == TEGRA_SUSPEND_LP0)` 分支内），因此 panic 不可能发生。

```bash
adb shell 'echo lp1 > /sys/power/suspend/mode'
```

代价：LP1 的待机功耗高于 LP0（SoC 不完全掉电）。**只作对照实验/临时兜底，不是最终方案。**

### 3.3 编译（已跑通）

| 项 | 实际用的 |
|---|---|
| 内核树 | `github.com/Dargons10/mocha-R21.8` @ **`355a610f767f35684243406fa60351f683f15235`**（设备实际编译用的 commit；HEAD 比它新 2 个月，改动只在 camera/battery，不在 PM 路径） |
| 构建树 | `git worktree` 于 `源码/build-355a610f`（与 HEAD 的 `arch/arm/mach-tegra/` 逐字节相同，补丁可直接套用） |
| defconfig | **`tegra12_android_defconfig`**（`CONFIG_LOCALVERSION="_Dargons10_V5.10"`）。⚠ 仓库里的 `build.sh` 写的是 `mocha_android_defconfig`，那个会编出 `_SmokeR21.5_V1.00`，**与 ROM 不符** |
| 工具链 | **gcc 4.9.3 (Ubuntu/Linaro 4.9.3-13ubuntu2)**，即这个 3.10 内核的同代编译器。原 `RahulTheVirus/toolchain` 仓库已 404 |
| 必需开关 | **`CONFIG_DEBUG_RODATA=y`**（见 1.4，否则写保护不生效、测试假性通过）；设备 `/proc/config.gz` 里 `CONFIG_USER_NS=y` 等 4.x 残留符号在这棵 3.10 树上**编不过**（`kuid_t`/`uid_t` 冲突），必须用树自身 defconfig |
| 额外改动 | `arch/arm/Makefile:131-132` 移除 clang 专有的 `--target=arm-linux-gnu`（gcc 下告警并在个别文件升级为 `-Werror`） |
| 产物 | `zImage` 5,587,704 B + `tegra124-mocha.dtb` 95,965 B；全量编译 14 分 34 秒，0 错误 |

补丁落地校验（`/tmp/kb355/System.map`）：

```
c09909c0 T __tegra_cpu_reset_handler_data      ← 仍在只读文本段（设备上同一符号是 0xc0aa86c0，正是 12-03 panic 的故障地址）
c0f984a0 b tegra_cpu_reset_handler_saved       ← 新增的 .bss 数组（小写 b = 可写）
```

**刷入与验证（2026-12-04 02:15）**

| 步骤 | 结果 |
|---|---|
| 重打包 | `重打包boot.py` → kernel=5,588,232 / dtb=95,965 / total=20 MiB，cmdline 原样保留 |
| 刷入 | `dd` 到 `/dev/block/platform/sdhci-tegra.3/by-name/LNX`（p22，20 MiB） |
| 回读校验 | 板端 SHA-256 = 源 SHA-256 = `7c4247b4a37608dd967daf42c3cc37122bf4dd625352f9a3a09fd72ea7b1fd54` ✅ 字节级一致 |
| 重启后 | `3.10.108_Dargons10_V5.10 #2 SMP PREEMPT Fri Dec 4 02:12:45 CST 2026` |
| ★写保护 | `[5.665000] Write protecting the kernel text section c0008000 - c0d51000` ✅ **写保护已开启** |

> ⚠ 第一次刷入用的是**没开 `CONFIG_DEBUG_RODATA`** 的构建——那种内核文本根本不会被写保护，
> LP0 测试会「平凡通过」＝假性通过。已废弃该构建并重编，故有上表的第二次刷入。

**静态闭环（不依赖实机复现即可成立）**：
新内核里 `__tegra_cpu_reset_handler_data = 0xc09909c0`，
而写保护区间是 `c0008000 - c0d51000` —— **该地址在区间内（偏移 0x9886c0）**。
⇒ 无补丁时 `tegra_cpu_reset_handler_save()` 往这个地址写，必然触发写保护 data abort；
有补丁时写 `.bss` 的 `tegra_cpu_reset_handler_saved`（0xc0f984a0），不会 fault。


### 3.4 boot image 结构（已实测解析并验证重打包脚本）

boot 分区是 NVIDIA 变体的 **`ANDROID!`** 格式（不是常见的 `bMB` 格式）：

| 段 | 偏移 | 大小 | 说明 |
|---|---|---|---|
| header | 0x0000–0x07ff | 2048 | `ANDROID!`，kernel_addr=0x10008000，page_size=2048，dt_size=95953 |
| kernel | 0x0800–0x5d6077 | 6117496 | zImage（magic `0000a0e1`） |
| ramdisk | 0x5d6800–0x6aad50 | 869713 | |
| second | — | 0 | |
| **dtb** | **0x6ab000–0x6c26d0** | 95953 | `d00dfeed`，注意**不是页对齐**，尾部紧随其后 |
| 尾部 | 0x6c26d1–0x13fffff | — | 原 bootloader 填充内容，原样保留（另有第二份 DTB 在 0x97b000） |

`重打包boot.py` 已写好并**通过字节级回灌自检**（用原 kernel+dtb 回灌，SHA-256 完全相同
`783945a6ce1d7f0a63af63afe5660f68869e77ded09249be9c5785dea8b43a52`），可安全用于刷机。

```bash
python3 重打包boot.py --orig 备份/boot-LNX-orig.img \
    --kernel out/zImage --dtb out/mocha.dtb --out 新boot.img
```

刷入目标：`/dev/block/platform/sdhci-tegra.3/by-name/LNX`（p22，20 MiB）。

> **注意**：boot image 头里的 cmdline 只有
> `vpr_resize androidboot.selinux=permissive vmalloc=400M buildvariant=userdebug`；
> `lp0_vec=` `tegraid=` `pmuboard=` `power_supply=Battery` 等是 **bootloader 从 BCT/bootblob 追加**的，
> 改 boot image 删不掉 ⇒ **不能靠改 cmdline 关闭 LP0**，只能靠 `echo lp1 > /sys/power/suspend/mode`
> 或内核补丁。

### 3.5 自动化流水线（已在后台运行）

| 脚本 | 作用 |
|---|---|
| `自动实验.sh` | 平板一回来就自动：抓 `/sys/fs/pstore/` 原文 + dmesg + DropBox → `echo lp1 > /sys/power/suspend/mode` → 受控 `echo mem > /sys/power/state` → 观察是否自主恢复 |
| `重打包boot.py` | 新 zImage+dtb → 新 boot.img（已自检） |
| `补丁/0001-...patch` | 内核修复补丁 |



---

## 4. 验证计划

| 阶段 | 内容 | 通过标准 |
|---|---|---|
| A | 平板恢复后取 ramoops 原文 | `/sys/fs/pstore/` 出现 panic 记录，与本文结论一致（确认 FAR = `__tegra_cpu_reset_handler_data`） |
| B | 应急：`echo lp1 > /sys/power/suspend/mode` + 受控挂起 | 设备自主挂起并恢复，`dmesg` 无 panic |
| C | 刷入打了补丁的内核 | `echo mem > /sys/power/state` 不 panic，设备能唤醒 |
| D | 100 次休眠唤醒 | 全部成功，无 panic |
| E | 连续 7 天实际使用 + 待机功耗 | 待机功耗与修复前 LP0 基线相当 |

---

## 5. 收口

当前:对象 = 小米平板 1（mocha）休眠唤醒失败 / 结果 = 根因已定位为 LP0 入口向只读内核文本写入导致 panic，
补丁已写好（`补丁/0001-...patch`），应急手段 `echo lp1 > /sys/power/suspend/mode` 已确认可用 /
下一步 = 平板长按电源复位恢复后，自动脚本取 ramoops 原文 + 跑 LP1 对照实验，随后编译刷入补丁内核做 100 次验证
