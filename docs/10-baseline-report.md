# Mocha 性能基线报告（Phase 1）

采集时间 2026-11-28 00:01，设备 `<serial>`，脚本 `scripts/diagnose.sh` 共 85 项，85/85 rc=0、10,702 行，全程只读。
原始数据：`logs/diag-20261128-0001/`（首轮 `-partial/` 保留作对照）。

## 一、设备与环境

| 项 | 值 |
|---|---|
| 型号 | SHIELD Tablet K1（`mocha` / MI_PAD），序列号 <serial> |
| SoC | NVIDIA Tegra K1，4×Cortex-A15 |
| GPU | Kepler `gk20a`，GLES 3.1 / 驱动 `NVIDIA 343.00` |
| 内存 | MemTotal 1,974,960 kB（1.88 GiB） |
| 存储 | 16 GB eMMC `016GE2`（2014-03） |
| 屏幕 | 1536×2048 @320dpi（渲染面 1536×1952） |
| ROM | /e/OS-R 2.3，Android 11 / SDK 30，内核 `3.10.108_Dargons10_V5.10` |
| 构建 | `e_mocha-user 11 RQ3A.211001.001 ... test-keys`，`userdebug`，`ro.debuggable=1` |
| SELinux | **Permissive** |

## 二、基线数字

### CPU
| 项 | 值 |
|---|---|
| 在线核心 | 0–3（4 核全开） |
| governor / driver | `interactive` / `tegra` |
| 地板 / 天花板 | **204 MHz / 2.218 GHz** |
| 硬件极限 | 51 MHz – 2.2185 GHz，21 档 |
| 采瞬间频率 | 1428 / 960 / 1428 / 1428 MHz |
| 负载 | 2.77 / 2.81 / 2.72（4 核） |
| 温度 | CPU-therm 49.5 °C，GPU 44 °C，PLL 50.5 °C，电池 35 °C |
| cpuidle | `clock-gated` 79.4% / `powered-down` 20.6%（`mc-clock` 未用） |

> 注：Phase 1 首轮汇总里的「`scaling_min_freq=1400000` 地板 1.4 GHz」是**读错字段**（把 `scaling_cur_freq` 当成了 `scaling_min_freq`），已核对纠正，见第三节。

### GPU
| 项 | 值 |
|---|---|
| GLES | 3.1，`NVIDIA 343.00` |
| 频率 | 72–852 MHz，实跑 72 MHz（空闲） |
| 合成 | gralloc-2-0 + HWC 2.1 在跑，SurfaceFlinger 正常 |
| 帧时间 | **未采到**（`--latency` 无数据，需单独测） |
| 已知缺陷 | Chromium/WebView 的 `gl_fence_egl` EGLSync 报 `EGL_BAD_MATCH`，GPU 合成路径崩；Skia/HWUI 路径正常（blbl、NCRust 实测完整渲染） |

### 内存（本机最大瓶颈所在）
| 项 | 值 |
|---|---|
| MemTotal / MemFree | 1,974,960 / 162,676 kB（空闲 159 MB） |
| Cached | 514,584 kB（可回收） |
| Shmem | 159,992 kB |
| Swap（zram） | 786,428 kB，已用 168,836 kB（21%） |
| zram | 768 MB，`lz4`，压缩比约 3.37 |
| 换页累计 | `pswpin 8,100` / `pswpout 44,267` 页（约 173 MB 换出） |
| 回收压力 | `pgsteal_kswapd_high 662,112` 页、`pgscan_kswapd_high 799,307` 页 |
| **MemAvailable** | **不存在**（内核 3.10，3.14 才引入） |
| LMKD | `use_minfree_levels=true`，六级 18/22.5/27/31.5/36/45 MB，`kill_heaviest_task=true` |

内存大户（RSS）：`system` 240 MB、**`ncrust` 232 MB**、`systemui` 175 MB、**`blisslauncher` 117 MB**、`settings` 103 MB、`advancedprivacy` 84 MB、`packageinstaller` 73 MB、**`launcher3` 57 MB**、`accountmanager` 51 MB、`drive` 49 MB、`browser` 47 MB、`gms:persistent` 47 MB、`gms` 41 MB。

> 更正（Phase 2 核查）：进程名里的 `gms`、`gms:persistent` 是 **microG GmsCore** 的进程，不是 Google 官方 GMS。

### 存储
| 项 | 值 |
|---|---|
| eMMC | `016GE2`，2014-03，scheduler `deadline` |
| `/data` | 11 GB，用 532 MB（5%） |
| `/cache` | 389 MB，用 12 MB（4%） |
| 挂载 | ext4，`noatime,nodelalloc,data=writeback`（/cache）；`noauto_da_alloc,resgid=1065`（/data） |
| 寿命指标 | `life_time` / `pre_eol_info` 读不到 |

存储**不是**瓶颈：空间充足，文件系统参数也合理。

### 后台与预装
| 项 | 值 |
|---|---|
| 包总数 | 244 |
| 第三方 | 仅 1 个（`com.takahashirinta.ncrust`） |
| /e/ 应用 | 18 个 |
| **GMS / microG** | **只有一套 microG，没有真 GMS**：`com.google.android.gms`→`/system/priv-app/GmsCore`（`0.3.2.240913-22`）、`com.android.vending`→`/system/priv-app/FakeStore`（假商店）、`com.google.android.gsf`→`/system/app/GsfProxy`、`org.microg.gms.droidguard`→`/system/priv-app/DroidGuard`。GmsCore 与 FakeStore 同签名键 `b4addb29`，`privapp-permissions` 白名单了 `FAKE_PACKAGE_SIGNATURE` —— 是 /e/OS 的签名欺骗，用 microG 顶 Google 包名 |
| 桌面 | 默认 `foundation.e.blisslauncher`；`com.android.launcher3` 是 `TrebuchetQuickStep`，**它提供最近任务**，不是多余的重复 launcher，不能停 |
| 壁纸 | `com.android.systemui/.ImageWallpaper`（静态图），**没有动态壁纸在跑**；`com.android.wallpaper` 实为 ThemePicker（`/system/system_ext/priv-app/ThemePicker`），空缓存仍占 PSS 106 MB、原生私有脏页 65 MB，疑似泄漏 |
| 常驻的 /e/ 服务 | `advancedprivacy`、`browser`、`drive`、`accountmanager`、`splitinstall.service` |
| 进程数 / 线程 | 214 进程，load 2.77 |

### 电源
| 项 | 值 |
|---|---|
| 电量 | **14%** |
| 电流 | **−453 mA（实际在放电）**，状态栏仍显示 Charging |
| 电池 | 3.749 V，35 °C，`health=2`(Good) |
| 异常 | 读 `/sys/power/wakeup_count` 会**挂死**（首轮卡在这一点 90 秒） |

### 内核日志
- `dmesg` 共 23,420 行，其中 **22,967 行是 `atmel_mxt_ts 3-004a: Calibration start!`**（98%）；实测速率 **16.81 条/秒**（固定周期 ~57 ms，非触摸事件驱动），详见 `p1-1-touch-calibration.md`
- 触摸 IRQ 累计 98,909 次
- 后果：历史 OOM / 异常日志被冲掉，`mem.oom-dmesg` 采到 0 行是**日志被冲**，不是没发生过

## 三、测量限制（必须写进对照表口径）

1. **无 `MemAvailable`**：任务书对照表该项只能标「无法测量」，或用 `MemFree + Buffers + Cached` 替代并注明口径不同。
2. **`wakeup_count` 读会挂**：已改为设备端 `timeout 5` 单列一项，不能作为唤醒统计来源。
3. **帧时间未采到**：`dumpsys SurfaceFlinger --latency` 返回空，UI 掉帧率需用 `gfxinfo` 另建测法。
4. **dmesg 已被冲**：OOM 历史不可回溯，后续若要看 OOM 必须先解决触摸刷屏。
5. **电池 14% 且在放电**：任何功耗/温度/性能对照在充满电前都不可信，Phase 5/9 前必须先充满并固定插电状态。

## 四、对任务书七问的初步回答（Phase 1 结论）

1. **卡顿主因**：内存不足 + 后台包袱过重，**不是** CPU/GPU 性能不够。证据：MemFree 仅 159 MB、已换出约 173 MB、kswapd 持续回收；而 CPU 温度 49.5 °C 正常、GPU 空闲 72 MHz、存储只用了 5%。
2. **瓶颈定位**：内存 ≫ 后台服务 > 触摸驱动异常 > 存储 I/O；CPU 与 GPU 均**不是**瓶颈。
3. **ROM 驱动适配**：存在一处确定缺陷——Chromium/WebView 的 EGLSync 路径；其余 GPU 合成、Skia、HWC 正常。SELinux 为 Permissive，来源已查明：内核 cmdline 里 `androidboot.selinux=permissive`，属构建自带、重启自动保持（init 脚本零处 setenforce）。
4. **可释放空间**：停用整套 microG + 停用 /e/ 云服务 + 处理 ThemePicker 泄漏，保守估计可释放 **200–300 MB** 常驻内存，对 1.88 GiB 设备是数量级改善。（重复 launcher 那条已撤销——`launcher3` 是 recents 提供者。）
5. **优化后提升**：待 Phase 9 对照，Phase 1 不下结论。
6. **Android 11 是否值得继续**：暂定值得。理由是原生渲染链路完好（blbl/NCRust 验证），内存瓶颈可通过减负解决；待 Phase 2–4 验证后再定。
7. **更适合的 ROM**：待 Phase 8 验证 MiPadLinux 两个仓库的分支与当前 ROM 匹配度后回答。

## 五、下一步

- Phase 2（可逆停用）是最低风险、最高收益的一步，直接打内存。
- Phase 5 分辨率对照前，必须先建立可靠的帧时间测法。
- 所有对照测试前需：充满电、固定插电、固定温度窗口、固定后台集合。
