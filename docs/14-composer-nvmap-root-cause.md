# SurfaceFlinger / composer 崩溃：真正根因与修复

设备：小米平板1（mocha，Tegra K1），`/e/OS 2.3-r`（LineageOS 18.1 / Android 11 底），
build `Xiaomi/lineage_mocha/mocha:11/RQ3A.211001.001/eng.ronnz.20261004.192055:userdebug/test-keys`

日期：2026-11-28
**本文更正 `反复重启-根因与修复.md` 里关于 NvMap 和 bootanimation 的两条错误结论。**

---

## 症状

进不了桌面。`system_server` / `SurfaceFlinger` 每 15–20 秒重启一次，`sys.boot_completed` 永远是空。
`logcat` 反复出现 `ComposerService remote (surfaceflinger) died`。

---

## 崩溃长什么样

`/data/tombstones/` 里 **50 个 tombstone，全部是 `composer@2.1-service`**，无一例外。

绝大多数调用栈**逐字节完全相同**（pc 偏移、`+74` / `+1114` / `+248` 这些加数也都一样）：

```
signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x18   (或 0x78)
  #00 libui.so                      android::GraphicBuffer::~GraphicBuffer()+74
  #02 libutils.so                   android::RefBase::decStrong()+68
  #03 hwcomposer.tegra.so           destroy_graphic_buffer+12
  #05 hwcomposer.tegra.so           glc_set+1114
  #06 hwcomposer.tegra.so           hwc_composite_set+248
  #08 libhwc2on1adapter.so          HWC2On1Adapter::setAllDisplays()+74
  #09 libhwc2on1adapter.so          HWC2On1Adapter::Display::present()+40
  #10 composer@2.1-service          HwcHalImpl::presentDisplay()+40
```

栈完全相同说明**这不是随机崩溃**，是在同一个确定点上必崩。
但 NVIDIA 那个空指针不是起因，是**内存耗尽后的表现形式**。

---

## 根因：一个自锁循环

NvMap（GPU 显存池）在 mocha 上初始很小，可以动态增长到约 400MB。
开机瞬间的**峰值需求**一旦超过当时已获得的 NvMap，就会踏进这个死循环：

```
1. 开机，bootanimation 启动，吃掉 58MB NvMap
2. 原生 1536x2048 下 一张 buffer = 12.6MB，
   composer / SF / systemui 同时初始化，峰值超过当下 NvMap 可用量
3. 分配失败 → composer 在 glc_set 里拿到无效 handle
   → destroy_graphic_buffer → ~GraphicBuffer() 解引用 → SIGSEGV
4. composer 死 → SurfaceFlinger 失去合成器也死 → boot 永远完不成
5. boot 完不成 → bootanimation 永远不退出 → 那 58MB 永久锁死
6. 回到 2 —— 从此峰值永远吃不下，每 15-20 秒循环一次
```

**关键：这是自锁，不是硬盘/显存不够。** 循环里实测到的曲线（每 3 秒采样）：

| 时刻 | SF | composer | bootanimation | NvMap 总用量 | NvMap 空闲 |
|---|---|---|---|---|---|
| 刚重启 | 6336K | 1440K | 0 | 82480K | 235816K |
| +3s | 32063K | 26271K | **58687K**（又起来了） | 191728K | 126568K |
| +6s | 57663K | 68143K | 58687K + systemui 45247K | 310112K | **8184K** ← 耗尽 |
| → | 崩，pid 换新 | | | | |

`free=8184K` 那一刻 composer 就死。

---

## 修复（已验证）

**一个文件，一行属性。** 不降分辨率、不动二进制。

```bash
# /system/etc/init/nobootanim.rc
on early-init
    setprop debug.sf.nobootanimation 1
```

属主/权限/上下文与同目录其它 rc 一致：`root:root 644 u:object_r:system_file:s0`。

`debug.sf.nobootanimation` 是被 `/system/bin/bootanimation` 自己读的（binary 里有这个字符串），
所以它启动后立刻退出，**一个字节的 NvMap 都不占**。

---

## 验证

冷启动（`adb reboot`）实测：

| 项 | 结果 |
|---|---|
| `sys.boot_completed` | **30 秒内变成 1**（修复前永远为空） |
| `bootanimation` 进程 | 全程不存在（`pidof` 空） |
| `composer` PID | **240，连续存活 7 分钟以上**（修复前每 15-20 秒换一个） |
| `surfaceflinger` PID | **265，同理** |
| 新 tombstone | **0**（最后一个还是 04:11，修复之前） |
| `system_server_crash` | 0 |
| `system_server_watchdog` | 0 |
| 分辨率 | **原生 1536×2048**，`wm size` 无 override |
| NvMap | used 258544K / free 135888K，稳定 |
| 内存 | MemFree 75MB、Cached 825MB（可回收充足） |

冷启动后唯一一条崩溃是 `system_app_crash`：`foundation.e.blisslauncher` 在后台调
`startService(WeatherSourceListenerService)` 被 Android 11 后台限制拦下抛
`IllegalStateException`。**是 /e/OS 自己 launcher 的 bug，与图形无关，不致命。**

---

## 降分辨率那条路（已弃用）

中途验证过 `wm size` 降分辨率确实能打破死锁，也确实能让 boot 完成：
1152×1536 一次成功。**但它只压峰值、不治自锁**，而且写的是
`Settings.Global.display_size_forced`，会被 settings XML 重建弄丢。
既然 `nobootanimation` 能让原生分辨率正常开机，就不要降分辨率。

抬高分辨率实测（热切换，都成功，SF 未崩）：

| 分辨率 | 占原生面积 | NvMap used | NvMap free |
|---|---|---|---|
| 1152×1536 | 56% | ~259MB | 54–60MB |
| 1200×1600 | 61% | ~277MB | 64MB |
| 1344×1792 | 77% | 309MB | 29MB |
| **1536×2048（原生）** | 100% | ~331MB | 65MB |

NvMap 堆会随需求增长（实测从 313MB 长到 396MB），所以原生分辨率在 boot 完成后完全够用。

---

## 更正旧文档的两条结论

`反复重启-根因与修复.md` 的「排除掉的说法」表里，有两条要改：

| 旧结论 | 为什么错 | 现在的结论 |
|---|---|---|
| 「NvMap 有 235MB 空闲时 composer 仍每 14 秒崩，**不是**内存」 | 235MB 是**刚重启完、还没来得及分配**时取的数。3 秒后就被吃到 126MB，6 秒后 8MB，崩溃正是发生在 8MB 那一刻 | **就是 NvMap 峰值耗尽**，只是取样时机错了 |
| 「bootanimation 占 58MB，停掉后仍崩，**不是**它」 | 只 `kill` 进程没用——boot 完不成，init 会把 bootanim 再拉起来（实测 pid 14417 → 15102 连续复活）。必须让它**从来没启动过** | **就是它**，但解法是 `debug.sf.nobootanimation=1`，不是 kill |

另外旧文档说「composer 是被 NPE 牵连的次级崩溃」——在 NPE 还被 chgfix 兜着的阶段这句话成立；
现在 NPE 已经彻底不犯了，composer 这条链被证明能独立形成死锁循环。

---

## 现在的完整配置（两块）

| 问题 | 修法 | 位置 | 持久性 |
|---|---|---|---|
| `charging_started_sound` 为 null → system_server NPE | `/system/bin/chgfix.sh` + `/system/etc/init/chgfix.rc`，`on post-fs-data` 改 XML | `/system` | 重启保留 |
| bootanimation 吃 58MB → composer 死锁循环 | `/system/etc/init/nobootanim.rc`，`on early-init` 设 `debug.sf.nobootanimation=1` | `/system` | 重启保留 |

两个都在 `/system` 上，**刷 CLEAN 包不会自动带上，解锁/重刷后要重新装**。
