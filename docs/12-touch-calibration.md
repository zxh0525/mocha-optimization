# P1-1 触摸驱动 `Calibration start!` 调查（只读，未做任何改动）

- 设备：`<serial>`（NVIDIA SHIELD Tablet K1 / mocha），内核 `3.10.108_Dargons10_V5.10`
- 调查时间：2026-11-28 00:39–00:42
- 方式：**纯只读**。没有改任何 sysfs 属性、没有改内核参数、没有加载/卸载模块、没有重启。
- 结论先说：**这是硬打印的一条 `dev_info`，速率恒定 16.8 条/秒，已经吃掉内核日志缓冲区的 98.3%。当前状态下没有任何「不动驱动」的办法能压掉它。**

---

## 一、实测数据

### 1. 速率与周期

| 指标 | 值 |
|---|---|
| 全程速率 | 23,194 条 / 1,379.9 秒 = **16.81 条/秒** |
| 缓冲区最旧处 200 条 | 16.92 条/秒 |
| 缓冲区最新处 200 条 | 17.52 条/秒 |
| 相邻时间戳间隔分布 | 集中在 **48–49 ms**（115/400）与 **63 ms**（118/400），平均 ~57 ms |

**关键判据：23 分钟里用户玩过游戏（`com.takahashirinta.ncrust` 前台 + 音频 + surfaceflinger 忙），屏幕与负载状态都变过，但速率从 16.92 到 17.52 几乎没有起伏。**
说明它不是由触摸事件或状态变化驱动的，而是**固定周期的内部循环**。

### 2. 它与中断的关系

| 指标 | 值 |
|---|---|
| IRQ 320 `atmel_mxt_ts` 累计 | 170,928 次（仅 CPU0） |
| 中断速率（10 秒实测） | 419 次 / 10s = **41.9 次/秒** |
| 日志速率 / 中断速率 | **16.81 : 41.9 ≈ 1 : 2.5** |

**不是 1:1**。即：不是每次中断都打这条日志，而是每约 2.5 次中断打一次。

### 3. 日志的真实优先级（决定性证据）

从 `/dev/kmsg` 取原始记录：

```
6,68220,4307376000,-;atmel_mxt_ts 3-004a: Calibration start!
```

首字段 `6` = **KERN_INFO**，即 `dev_info()`。不是 `dev_warn`（4），也不是 `dev_dbg`（7）。

### 4. 这条日志是不是 `pr_debug`（能不能用 dynamic debug 关掉）

**不能。** 设备上 `CONFIG_DYNAMIC_DEBUG=y` 且 `/sys/kernel/debug/dynamic_debug/control` 可用，
里面 `atmel_mxt` 共有 18 个可调调用点，**逐个检查 flags 全部为 `_`（未启用）**：

```
atmel_mxt_ts.c:1145 mxt_proc_t6_messages  flags=_
atmel_mxt_ts.c:1159 mxt_proc_t6_messages  flags=_
atmel_mxt_ts.c:1214 mxt_proc_t9_messages  flags=_
atmel_mxt_ts.c:1396 mxt_proc_t15_messages flags=_
...（共 18 个，全部 flags=_）
```

并且在 control 文件里 **grep `Calibration` 完全没有这条**——命中的只有 `tegra_cl_dvfs` 和 `tegra_vi` 两处无关的同名日志。

结论：它不在 dynamic_debug 体系里，`+p` / `-p` 对它无效。

### 5. 其他相关属性（只读读取）

`/sys/bus/i2c/devices/3-004a/` 下的属性：

```
build  chg_state  chip_reset  debug_enable  diagnostic  driver  enable_keys
input  mem_access  modalias  name  pause_driver  power  self_tune  selftest
slowscan_enable  stylus  subsystem  uevent  update_fw  update_fw_flag
version  wakeup_mode
```

| 属性 | 值 | 说明 |
|---|---|---|
| `update_fw` | `family_id=0xa4, variant_id=0x04, version=0x10, build=0xaa, vendor=0x08` | 芯片固件版本 |
| `version` | `16`（0x10） | 与 update_fw 一致 |
| `build` | `170`（0xaa） | 与 update_fw 一致 |
| `debug_enable` | **0** | 驱动 debug 开关本来就是关的——进一步证明这条是硬打印 |
| `chg_state` | 1 | 充电中 |
| `wakeup_mode` | 0 | |
| `pause_driver` | 0 | |
| `enable_keys` | 1 | |
| `stylus` | 0 | |
| `slowscan_enable` | `disabled`（actv_cycle_time=120mS, idle_cycle_time=10mS） | 慢扫描没开 |

### 6. 有没有伴生错误

去掉 23,194 条 Calibration 后，缓冲区里只剩 408 行。逐类统计后：

- **I2C 错误：0**
- **芯片 reset / bootloader 消息：0**
- **`mxt` 相关的其他错误：0**

剩下的 408 行主要是：healthd 电池轮询（97+9）、BMS 电量（77+6）、binder 事务失败（28×3）、SELinux audit denied（多为 permissive 下的图形栈 ioctl）。

所以：**控制器没有报错，驱动没有报错误，纯粹是这条状态日志在刷。**

### 7. 真代价（实测，不是估算）

| 项 | 实测 | 折算 |
|---|---|---|
| `irq/320-atmel_m` 线程累计 CPU | 72.35 s / 5,758 s 运行 | **1.26% 单核**（RT 优先级，锁在 CPU0） |
| `logd` 累计 CPU | 33 s / 5,758 s 运行 | **0.57% 单核** |
| 内核日志缓冲区占用 | 23,194 / 23,596 行 = **98.3%** | 其他内核日志几乎全被挤掉 |
| logcat 占用 | 759 / 6,101 行 = **12.4%** | 应用日志被噪声淹没 |
| SELinux 审计 | `audit: rate limit exceeded` ×3、`audit_lost` | 审计记录也在丢（permissive 下仍生成记录） |

两条可归因的 CPU 合计约 **1.8% 单核**（约 0.45% 四核总算力）持续跑着。
真正致命的不是这 1.8%，是**第 3、4 行**：内核日志缓冲区只剩 1.7% 给别人，
以后 WiFi 掉线、温控、PMIC、OOM 这类问题发生时，日志里什么都看不到——
这等于关掉了整台设备的可观测性。而且它直接影响我们自己的 Phase 2 观测：
`clean-step.sh` 的崩溃检测只取 `logcat -d -t 500`，这 500 行里平均有 12% 是校准噪声。

---

## 二、三问结论

### (a) 是纯打日志，还是控制器真在反复重校准？

**能确定的部分：日志层面是同一个状态位在重复打印，且它以固定周期触发，不由触摸事件驱动。**

证据链：
1. 优先级 6（`dev_info`），不是动态调试
2. 速率 23 分钟恒定在 16.8–17.5 条/秒，与用户操作、负载、屏幕状态无关
3. 间隔集中在 48–49 ms 与 63 ms，是周期信号而非随机事件
4. 无任何 I2C 错误、无 reset、无信号错误伴生——如果芯片真在反复重校准且失败，必然会有其它状态位（SIGERR/OFL/CFGERR）跟着报
5. 上游内核曾经有一个专门的补丁（Nick Dyer, *Input: atmel_mxt_ts - decode T6 status messages*）就是为了解决「同一状态被重复打印」的问题，提交说明原文是 *multiple debug output of the same status can be suppressed (for example CFGERR)*——说明这段代码的原型确实会重复打印同一状态

**不能确定的部分：芯片内部是否真的在执行 17 次/秒的重新校准。**
只读条件下无法区分「驱动按周期轮询 T6 状态并打印」与「芯片自主按周期上报带 CAL 位的状态」。
区分它需要源码或插桩，而这两条都不在只读范围内。

不过这一点对结论没有影响：**无论是哪种，这条日志已经丧失信息量（同一状态重复 2.3 万次），它在生产设备上的唯一作用是吃掉日志缓冲区。**

参考：[上游 T6 状态解码补丁](https://lkml.rescloud.iu.edu/hypermail/linux/kernel/1302.2/03475.html)、[atmel_mxt_ts 中的 mxt_start 会在深睡唤醒后请求重新校准](https://github.com/atmel-maxtouch/linux/blob/7a81cb560ca60e1c72a069e04afe9ef49747c1d7/drivers/input/touchscreen/atmel_mxt_ts.c)

### (b) 它有没有真代价？

**有，而且有两类。**

可量化的 CPU 代价：
- `irq/320-atmel_m` **1.26% 单核**，且是 RT 优先级绑在 CPU0——它每次运行都会抢占同核上的普通任务，调度干扰大于它的 CPU 时间
- `logd` **0.57% 单核**
- 合计约 **1.8% 单核 / 0.45% 四核**，7×24 不中断

不可量化但更严重的代价：
- 内核日志缓冲区 **98.3%** 被这一条占满（23,194 / 23,596 行）
- logcat **12.4%** 被它占满
- 结果是**整机可观测性被关掉**：任何其他内核问题（WiFi、温控、PMIC、OOM killer、存储错误）发生时，
  日志窗口里只剩校准噪声；同时它也在拖累我们 Phase 2、Phase 3 自己的测量与崩溃检测精度

### (c) 有没有不动驱动就能压掉的手段？

**没有。现有的每一条路都实测无效或不可接受。**

| 候选手段 | 可行性 | 实测/理由 | 风险 |
|---|---|---|---|
| `dynamic_debug/control` 加 `-p` | **无效** | 已逐条核对 18 个 atmel 调用点均为 `_`，且 control 里根本没有 Calibration 这一条；它不是 `pr_debug` | — |
| `echo 0 > /proc/sys/kernel/printk`（降 console loglevel） | **无效** | `console_loglevel` 只控制**串口/控制台输出**，不控制内核环形缓冲区；`dmesg`、`logcat` 照样收 | 还会让真的内核报错上不了控制台。且本机 `console=none`，本来就没控制台 |
| 模块参数（`/sys/module/atmel_mxt_ts/parameters/*`） | **不存在** | `CONFIG_TOUCHSCREEN_ATMEL_MXT=y` 内建，无 parameters 目录 | — |
| `printk_ratelimit` / `printk_devkmsg` | **无效** | 只作用于用了 `printk_ratelimited()` 的调用点；这条是裸 `dev_info`。`printk_devkmsg` 本机为 NA | — |
| `echo N > /sys/.../pause_driver` | **能消日志，但不能用** | 它会挂起整个驱动 → **触摸直接失效** | 不可接受（等于把触摸屏关了） |
| `slowscan_enable` | **无效** | 只改扫描周期（当前 disabled，actv 120ms / idle 10ms），与这条日志的 57ms 触发周期无关；且改了会影响触摸响应 | 功能变更，且解决不了问题 |
| `debug_enable` | **无效** | 当前已是 `0`，日志照打 → 证明它不受这个开关控制 | — |
| 让 logd 不读 `/dev/kmsg` | **能省 CPU，但不能用** | 会毁掉全部 logcat（含我们自己的崩溃检测） | 不可接受 |
| **改驱动一行：`dev_info` → `dev_dbg`** | **有效，但需重编内核** | 改完还能通过 dynamic_debug 按需临时打开，可逆 | **高风险**：要重编内核 + 刷 boot 分区。属于 Phase 8（内核层）范畴，必须你点头 |

**唯一真正的解法是改驱动那一行**，而且要等 Phase 8 才有合适的窗口：

```c
/* drivers/input/touchscreen/atmel_mxt_ts.c, mxt_proc_t6_messages() */
-		dev_info(dev, "Calibration start!\n");
+		dev_dbg(dev, "Calibration start!\n");
```

或保留信息但限流：

```c
+		printk_ratelimited(KERN_INFO "atmel_mxt_ts: Calibration start!\n");
```

推荐前者：改成 `dev_dbg` 后，真要调试时用
`echo 'file atmel_mxt_ts.c +p' > /sys/kernel/debug/dynamic_debug/control` 临时打开，
不需要再刷机——既保住了可观测性，又把默认状态下的噪声彻底消掉。

**在此之前不动它。** 现在动它的唯一办法是改内核，不值得为一个日志问题冒刷机风险。

---

## 三、顺带发现（另一个独立的日志洪水源）

`SELinux` 当前是 Permissive，但**仍然在为每一次 denied 生成 audit 记录**，而且已经溢出：

```
audit: rate limit exceeded        （3 次）
audit: audit_lost=N  audit_rate_limit=N  audit_backlog_limit=N
```

其中量最大的是图形栈的 `/dev/nvmap`、`/dev/nvhost-*`、`/dev/tegra_dc_*` ioctl denied
（surfaceflinger / RenderThread / blisslauncher / ncrust 都有）。

这不是本次任务要解决的，但记录一笔：**Permissive 不等于「零代价」**，
它把本该静默的拒绝转成了持续的审计噪声。
以后如果决定彻底静默，方向是给这些设备节点补正确的策略，而不是 `setenforce 0`。
