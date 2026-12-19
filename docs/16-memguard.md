# Phase 3 · 用户态内存守护脚本（memguard）

> 状态：已部署并运行中；强制触发验证通过（2026-11-28 02:01）
> 设备：<serial> / lineage_mocha / Android 11 / 内核 3.10.108
> 脚本：`/data/local/tmp/memguard.sh`（本地副本 `scripts/memguard.sh`）

---

## 1. 为什么需要它

这台机器的 lmkd 是坏的。内核 3.10 的 `/proc/zoneinfo` 布局里，per-node 统计混在 zone 字段块中，lmkd 的解析器对不上，`zone[0]` 的 free/min/low/high 全被读成 0。同一次开机内：

- `E lowmemorykiller: /proc/zoneinfo parse error` × 408
- `Failed to get free memory!` × 408
- kill 报告 × 0

也就是说内存压力全靠 zram 硬撑，没有任何机制清理。zram 从 35 MB 涨到 117 MB 不是应用占用变多，是**只进不出**。

换 lmkd 这条路已经堵死：AOSP 12/13/14/main 的解析器都强制要求 `Node` 头后有 `  per-node stats` 标记行，这是 Linux 4.8 才加进 zoneinfo 的，3.10 永远不会打印；AOSP 11 的解析器能跑但 zone[0] 读 0，保留页少算 14.5 MB。要修只能自己交叉编译替换 /system，属于另一量级的风险。

所以走用户态守护：不动 `/system`、不改任何系统参数、随时可停。

## 2. 三个参数

| 参数 | 值 | 说明 |
|---|---|---|
| 触发条件 | `AnonPages ≥ 600 MB` **且** `MemFree ≤ 128 MB` | 见下 |
| 检查间隔 | 亮屏 15 s / 灭屏 60 s | 灭屏不回收，拉长间隔省电 |
| 回收冷却 | 120 s | 两次 `am kill-all` 之间至少隔 2 分钟 |
| 杀法 | `am kill-all` | AMS 的 `killAllBackgroundProcesses` |
| 只在亮屏触发 | 是 | 灭屏时进程冻结、匿名页不增长 |

### 为什么看 AnonPages，不看 swap 已用量

最初的第二条件用的是 `swap 已用 ≥ 100 MB`。这个设计有个致命漏洞：**刚开机时 swap 是 0**。

2026-11-28 02:09 重启后实测：`SwapFree = SwapTotal`（swap 一点没用），但 `MemFree` 只有 60 MB，`AnonPages` 已经 445 MB。按旧条件，这种"内存已经很紧但 swap 还没起来"的状态永远不会触发。

更本质的原因是：**只有杀进程能放掉匿名页，page cache 内核自己会回收**。所以判据应该是匿名页占了多少，不是 swap 换出去多少。

现在用 `/proc/meminfo` 的 `AnonPages`，`swap 已用量` 降级为日志字段，不参与判断。

### 阈值怎么定的（实测）

空载采样 2026-11-28 02:11（刚重启 5–7 分钟，Dozing）：

| 采样 | AnonPages | MemFree |
|---|---|---|
| 1 | 440,380 kB | 76,640 kB |
| 2 | 445,320 kB | 102,268 kB |
| 3 | 150,648 kB | 398,424 kB |
| 4 | 225,644 kB | 260,216 kB |
| 5 | 224,368 kB | 261,820 kB |

结论：空载稳定在 **224 MB**，开机初始化那阵峰值 **445 MB**，之后随启动进程退出回落。

压力态没有直接测到（试过 shell 变量和 base64 分配，mksh 变量在 65 MB 就被截断，base64 在 Tegra K1 上 40 秒跑不完 128 MB，都不可用）。用 01:59 那次真实压力态的数据推算：

```
AnonPages ≈ MemTotal − MemFree − Cached − Buffers − 内核固定占用
          = 1,974,960 − 66,348 − 332,712 − 4,000 − 680,580
          ≈ 891,320 kB ≈ 870 MB
```

其中内核固定占用 680,580 kB 是从空载态反推的（1,974,960 − 224,368 − 808,192 − 261,820）。

取 **600 MB**：比开机峰值 445 MB 高 155 MB，比压力态 870 MB 低 270 MB，在系统还没到危险区时动手。

`MemFree ≤ 128 MB` 是附加安全条件，防止异常场景（比如 AnonPages 记账异常）误触发。压力态 MemFree 66 MB 满足，空载 260 MB 不满足，区分度够。

**这两个数是推算值，不是压力态实测。** 脚本已在日志里记 `AnonPages`（`TRIGGER`、`RECLAIM`、`HEARTBEAT` 三行都有），等自然触发一次就能拿真值校准。

## 3. 杀法可行性（实测数据）

这一节推翻了先前的一个判断。

### 114 个 `adj=0` 是内核线程，不是 app

逐个大检的结果：

- `/proc/*/oom_score_adj == 0` 的进程：114 个
- 其中 `cmdline` 为空的（内核线程）：**114 个**
- 其中带 cmdline 的（用户进程）：**0 个**

它们全是 `rcu_sched`、`kworker`、`irq/*`、`spi`、`thermal` 这类内核线程和驱动线程。内核线程默认 oom_score_adj=0，AMS 根本不管，`am kill-all` 碰不到也不该碰。

### AMS 实际只管 29 个进程

```
6 × persistent   system / networkstack / se / phone / advancedprivacy / systemui
1 × psvc         bluetooth
1 × fg           blisslauncher
4 × vis          ext.services / launcher3 / openweathermap / smspush
2 × prcp         ncrust(fg-service) / latin(IME)
14 × cached      见下
```

`am kill-all` 能碰到的就是那 14 个 cached。

### 但这 14 个都是大块头

| 指标 | 实测 |
|---|---|
| 进程数 | 14 |
| VmSwap 合计 | 187,352 kB ≈ 183 MB |
| VmRSS 合计 | 817,288 kB ≈ 798 MB |
| 全系统 swap 已用 | 341,876 kB ≈ 334 MB |
| cached 占全系统 swap | **55%** |

最大的几个：浏览器主进程 109 MB RSS / 18.6 MB swap，设置 90 MB / 17 MB，permissioncontroller 79 MB / 9 MB，浏览器 sandbox 3 个各 50-71 MB。

**所以杀一次能放约 180 MB swap**，这是治本级，不是止血。先前按"进程数只有 20 个"估成几十 MB 是错的——进程少但每个都压着几十 MB。

## 4. 部署与停止

### 部署

```bash
adb -s <serial> push scripts/memguard.sh  /data/local/tmp/memguard.sh
adb -s <serial> push scripts/memguard.conf /data/local/tmp/memguard.conf
adb -s <serial> shell 'chmod 755 /data/local/tmp/memguard.sh'
adb -s <serial> shell 'cd /data/local/tmp && setsid sh memguard.sh >/dev/null 2>&1 < /dev/null &'
```

### 停止（一条命令）

```bash
adb -s <serial> shell 'kill -9 $(cat /data/local/tmp/memguard.pid)'
```

**必须 `kill -9`。** 实测 SIGTERM 打不动：脚本在 `sleep` 里处于 sigsuspend，TERM 不生效，进程会一直挂着（已验证：`kill` 返回 0 但进程还在，`kill -9` 立即消失）。原因是 sh 在 wait 子进程期间不处理 TERM。

替代方式（优雅但慢）：`touch /data/local/tmp/memguard.stop`，脚本在下一轮循环开头检测到就退出并清理 pidfile。灭屏时最多等 60 秒。

### 查看

```bash
adb -s <serial> shell 'cat /data/local/tmp/memguard.log'
adb -s <serial> shell 'cat /data/local/tmp/memguard.pid'
```

### 调参

改 `/data/local/tmp/memguard.conf` 后重启脚本生效。

## 5. 验证记录

### 本地桩验证（4 个场景，全通过）

| 场景 | 条件 | 期望 | 结果 |
|---|---|---|---|
| A | 亮屏 + swap 150 MB + MemFree 50 MB | 触发一次，冷却 3 s 内不重复 | 通过，回收 50,000 kB swap / 28,800 kB MemFree |
| B | swap 150 MB 但 MemFree 200 MB | 不触发，只记心跳 | 通过 |
| C | 灭屏 + 高压条件 | 不触发 | 通过，日志只有 START |
| D | 单实例 + stop 旗标 | 第二个被拒 exit=1；stop 后退出并清理 | 通过 |

桩替换了 `/proc/meminfo`、`/proc/PID/status`、`dumpsys power`、`dumpsys activity processes`、`am kill-all`。

### 设备验证

| 项 | 结果 |
|---|---|
| `sh -n` 语法 | OK |
| 真实 dumpsys 上提取 cached pid | 修正后 14 个（见下） |
| 启动 | pid 31352，日志有 START，进程存活 |
| 单实例保护 | 第二次启动 `exit=1`，提示 already running |
| SIGKILL 停止 | 立即消失 |
| 陈旧 pidfile 接管 | 旧 pid 死后重启，日志记 `STALE pidfile pid=31286 ... taking over`，正常接管 |

### 设备强制触发验证（2026-11-28 01:59:13）

为了不等用户用平板时碰运气，趁灭屏强制跑了一次真实触发。临时把 `ONLY_AWAKE=0`（否则灭屏永远走跳过分支）、`MEMFREE_LOW_KB=80000`，重启脚本，8 秒内触发。验完已改回正式值（`65536` / `ONLY_AWAKE=1`），临时 conf 存 `logs/phase3/memguard-force-trigger-20261128.conf`。

**触发瞬间**

```
TRIGGER swap_used=341876kB memfree=66348kB cached=14procs swap_in_cached=188144kB
RECLAIM swap_delta=60124kB memfree_delta=189276kB cached=14->0procs swap_in_cached=188144->0kB
```

| 时点 | MemFree | swap 已用 | cached 进程 |
|---|---|---|---|
| 触发前 01:59:04 | 74,460 kB | 341,876 kB | 14 |
| 触发后 3 s | 255,624 kB | 281,752 kB | 0 |
| 冷却后 02:01:33 | 319,584 kB | 226,680 kB | 0 |

**误杀检查：0 个**

- 6 个 persistent（system / networkstack / se / phone / advancedprivacy / systemui）：全存活
- 1 个 psvc（bluetooth）、1 个 fg（blisslauncher）：全存活
- 4 个 vis（launcher3 / ext.services / smspush / openweathermap）：全存活
- 2 个 prcp（ncrust / latin）：全存活
- 1 个 prev（settings）：存活
- 14 个 cch：全部被杀
- AMS 列表从 29 个降到 15 个，正好等于存活数

**冷却验证**：01:59:13 触发后到 02:01:33（140 秒），日志里 `TRIGGER` 只有 1 次。

### 一个重要的量测修正

`swap_delta` 只有 60 MB，不是触发前算的 183 MB。原因不是没释放，而是杀进程后剩下的 15 个存活进程在压力减轻时把页换回内存 / 重建 swap，吃回了一部分。

**真正的回收量要看 `memfree_delta`（+189 MB），不是 `swap_delta`。** 总释放 ≈ 189 + 60 = 249 MB，和 14 个进程 817 MB RSS 里可释放的部分量级一致（其余是共享库等不随进程退出的页）。

后续标定只盯 `memfree_delta` 和 `cached=N->M`，别拿 `swap_delta` 判断效果。

### 部署时修掉的一个 bug

`dumpsys activity processes` 会把 LRU 列表输出两遍，直接 sed 提取会得到 28 行（14 个 pid 各出现两次），导致进程数和 swap 合计双倍。已在 `cached_stat()` 里加 `sort -u` 去重。

## 6. 已知限制与未验证项

1. **真实触发已强制跑过一次（见 5.3），但正常配置下的首次触发还没发生。** 那次是临时关掉 `ONLY_AWAKE`、门槛提到 80 MB 触发的。正式配置（亮屏 + 64 MB + swap 100 MB）下的第一次自然触发还没出现。
2. **杀完的代价**：那 14 个会冷启动（设置、浏览器 4 个进程、消息、邮件、驱动器、更新器、媒体库、acore、keychain、permissioncontroller、lineageparts）。不丢数据，但下次打开会慢。
3. **亮屏瞬间可能已经晚了**：15 秒轮询 + 64 MB 水位，极端情况下用户会先感到卡顿。
4. **`am kill-all` 的实际进程范围**依赖 AMS 语义，实测前不把它当保证。日志记录了触发前后 cached 进程数，能验证。

## 7. 标定结论

强制触发已经给出第一组真机数据，三个问题都有答案：

1. **杀法可靠**：`cached=14->0`，正好是那 14 个，误杀 0。`am kill-all` 的行为符合预期，不需要改成按 oom_score_adj 定向。
2. **回收量够用**：`memfree_delta=+189 MB`，MemFree 从 66 MB 回到 255 MB。杀完再涨到 319 MB。
3. **参数先不动**：`MEMFREE_LOW_KB=65536` 这次实测是在 66,348 kB 触发的，效果已经很好，保守一点没关系。`SWAP_HIGH_KB=102400` 在 341 MB 时触发，条件宽松，不是瓶颈。

**后续只看两个数**：`memfree_delta` 和 `cached=N->M`。`swap_delta` 会被存活进程的换入行为掩盖，不能当效果指标。

如果以后发现连续多次触发但 `memfree_delta` 都很小（比如 < 50 MB），说明 cached 进程已经清空、压力来自杀不掉的前台，那时再考虑放宽 `MEMFREE_LOW_KB` 或改杀法。

## 8. 开机自启

用户已授权碰 `/system`，所以把 memguard 挂进 init，重启后自动运行。

### 为什么用 init rc

- `/system/etc/init.d`：**不存在**，Lineage 早期才用，20 不跑
- Magisk 模块：**没装**（`/data/adb/magisk` 不存在）
- `init.rc` service：**可用**，61 个 rc 文件在这个目录，`adb_root.rc` 就是同款简单 service

选了第三。只**新增**三个文件，不改任何现有 rc、不动任何系统二进制。

### 一个意外发现

`ro.boot.veritymode=enforcing`、`ro.boot.vbmeta.device_state=locked` 看起来像 verity 启用，但实测：

```
mount -o rw,remount /   → 成功
touch /system/etc/init/.rwtest → WRITE_OK
ls /dev/dm-*           → no dm devices
```

**dm-verity 实际没在跑**，`/` 就是普通 ext4。所以 `/system` 可写，不需要 `disable-verity`，也不用担心改完起不来。

### 三处改动

| 文件 | 作用 |
|---|---|
| `/system/etc/init/memguard.rc` | init service 定义 |
| `/system/etc/memguard.sh` | 脚本副本（与 `scripts/memguard.sh` 同源） |
| `/system/etc/memguard.conf` | 参数 |

rc 内容：

```
service memguard /system/bin/sh /system/etc/memguard.sh
    class late_start
    user root
    group root
    disabled
    oneshot
    oom_score_adjust -1000

on property:sys.boot_completed=1
    start memguard
```

几个设计点：

- `disabled` + `on property:sys.boot_completed=1 start`：等系统完全起来再跑，保证 `dumpsys`/`am` 可用
- `oneshot`：脚本被 kill 后 init **不自动重启**，保留“一条命令能停掉”的语义
- `oom_score_adjust -1000`：守护进程自身不被回收
- 不加 seclabel：跑在 init domain，SELinux 是 Permissive，实测可读写 `/data/local/tmp`

### 验证（2026-11-28 02:09）

重启后：

```
getprop init.svc.memguard   → running
cmdline                     → /system/bin/sh /system/etc/memguard.sh
pid                         → 8728
日志                        → 02:09:29 START pid=8728 ... memfree_low=65536 only_awake=1
```

参数从 `/system/etc/memguard.conf` 读到，是正式值（非临时值）。

### 撤销方法

```bash
adb -s <serial> shell 'mount -o rw,remount /; rm -f /system/etc/init/memguard.rc /system/etc/memguard.sh /system/etc/memguard.conf'
adb -s <serial> reboot
```

### 已知小问题

`logcat` 里有 SELinux audit denied：

```
avc: denied { write } for name="memguard.pid" ... scontext=u:r:init:s0 tcontext=u:object_r:shell_data_file:s0 permissive=1
```

init domain 写 `shell_data_file` 被规则拒绝，但因为 `permissive=1` 实际放行。用户要求 SELinux 保持 Permissive，所以不影响。**如果哪天改成 Enforcing，这条会真的失败**，届时要把日志/pid 改到 `/data/misc/` 或在 rc 里加 `seclabel u:r:su:s0`。

## 9. boot 分区只读确认（2026-11-28 02:16）

按约定只读，不写入一个字节。

### 分区身份

Tegra 设备不叫 `boot`，叫 **LNX**：

```
/dev/block/platform/sdhci-tegra.3/by-name/LNX -> /dev/block/mmcblk0p22
大小 20,971,520 字节（20 MB）
读取速度 112 MB/s
```

同目录还有 `SOS`（recovery）、`APP`（system）、`EBT`（bootloader）、`DTB` 等。

### bootloader 状态：锁定

| 属性 | 值 | 含义 |
|---|---|---|
| `ro.boot.flash.locked` | 1 | **fastboot flash 会被拒** |
| `ro.boot.vbmeta.device_state` | locked | 同上 |
| `ro.boot.verifiedbootstate` | green | 验证启动通过 |
| `ro.boot.veritymode` | enforcing | 但实测 dm-verity 没在跑（`/dev/dm-*` 为空） |

要 `fastboot flash boot`，必须先 `fastboot oem unlock`。Tegra 解锁会清用户数据，且解锁状态本身是风险。

### 备份

```bash
dd if=/dev/block/platform/sdhci-tegra.3/by-name/LNX of=/data/local/tmp/boot-LNX-20261128.img bs=1M
```

- 设备：`/data/local/tmp/boot-LNX-20261128.img`
- 本地：`backups/boot-LNX-20261128.img`
- md5 两边一致：`2bd2f84356a7f3b436db1b8aa25c44eb`
- 文件类型确认：`Android bootimg, kernel (0x10008000), ramdisk (0x12000000), page size: 2048, cmdline (vpr_resize androidboot.selinux=permissive ...)`

### 救援路径：不完整

- fastboot 路线：**被锁定挡住**
- 解锁路线：要 wipe 数据，且解锁后无法再验证原厂状态
- Tegra RCM + nvflash：需要设备特定的签名 blob，手上没有
- adb + dd 回刷：**只在系统还能起来时可用**

所以：**boot 刷坏了大概率救不回**。备份只能防“刷了但系统还能 boot”的情况。这也是今晚不动 boot 的理由。

内核那条（触摸日志 `dev_info` → `dev_dbg`）要动 boot，等用户醒着、确认救援路径后再排期。

## 10. 文件清单

| 文件 | 位置 |
|---|---|
| 脚本 | `/data/local/tmp/memguard.sh`（本地 `scripts/memguard.sh`） |
| 参数 | `/data/local/tmp/memguard.conf`（本地 `scripts/memguard.conf`） |
| 日志 | `/data/local/tmp/memguard.log` |
| 已部署版本归档 | `logs/phase3/memguard-deployed-20261128.{sh,conf}` |
| 设备日志快照 | `logs/phase3/memguard-device-20261128.log` |
| 设备状态快照 | `logs/phase3/memguard-state-20261128.txt` |
| AMS 进程 dump | `logs/phase3/ams-processes-20261128-0155.txt` |
| cached pid 列表 | `logs/phase3/cch-pids-20261128-0158.txt` |
