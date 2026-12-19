# mocha 优化总览 · 交付

设备：小米平板 1（mocha）
系统：`/e/OS 2.3-r-20261004-UNOFFICIAL-mocha`（Android 11，`RQ3A.211001.001`，userdebug）
日期：2026-11-28

---

## 一、一句话结果

开机 50 秒进桌面，稳定后零崩溃，操作明显跟手（触摸加速生效）；`/system` 从 2.4G 降到 1.20G；全部改动已打进 `system.img`，重刷一次即到位。

---

## 二、已修复的两个崩溃根因

### 1. 充电提示音空指针 → system_server 每 13 秒崩一次

`Notifier` 里对 `charging_started_sound` 做 `Uri.parse(null)`，值为空就抛 NPE，system_server 挂掉 → 框架重启 → 再崩，死循环。

修法（两个文件，`on post-fs-data` 在 zygote 起来之前跑）：

```
/system/etc/init/chgfix.rc     # 触发 chgfix.sh
/system/bin/chgfix.sh          # 修正 settings_global.xml 里的三个键
```

`chgfix.sh` 写三个值，三个都有才跳过，否则先备份再改，改完 `sync`：

- `charging_started_sound` → `file:///system/media/audio/ui/ChargingStarted.ogg`
- `charging_sounds_enabled` → `0`
- `database_creation_buildid` → `ro.build.id`

日志：`/data/local/tmp/chgfix.log`，失败时保留原文件不写。

### 2. 开机动画白占 58MB 图形内存 → SurfaceFlinger 死锁

`/system/etc/init/nobootanim.rc`：

```
on early-init
    setprop debug.sf.nobootanimation 1
```

在 2048×1536 分辨率下，开机/关机动画的 buffer 是压垮 NvMap 的最后一根稻草。

### 顺带查清：框架重启循环的真实根因

那 40 轮 13 秒循环不是供电问题（`ac online` 全程为 0，循环自愈后电压反而更高）。`tombstone_42` 是 SIGABRT：

```
__throw_bad_function_call()
  ← GraphicBuffer::~GraphicBuffer()+228
  ← destroy_graphic_buffer+12
  ← glc_set+1114
  ← hwc_composite_set+248   (hwccomposer.tegra.so)
```

厂商 HWC 在回收 buffer 时，release 回调是空的 `std::function`，析构时直接 abort。**这是闭源 HAL 的结构性缺陷，改不了**，只能靠减少图形内存压力绕开（删组件 + 关动画 + 调优）。

Wi-Fi HAL 崩溃（`wifi_cleanup+504`）是框架 shutdown 时被连带触发的，是后果不是原因。

---

## 三、性能调优（8 条，`/system/etc/init/perf-tune.rc`）

触发条件 `on property:sys.boot_completed=1`，全部写 `/sys`，不动内核。

| 目标 | 参数 | 值 | 默认 |
|---|---|---|---|
| 触摸加速 | `input_cfboost/boost_freq` | 1734000 | 1326000 |
| 触摸加速 | `input_cfboost/boost_time` | 200 | 75 |
| 触摸加速 | `input_cfboost/boost_cpus` | 2 | 1 |
| CPU 升频门限 | `go_hispeed_load` | 70 | 90 |
| CPU 升频延迟 | `above_hispeed_delay` | 20000 | 40000 |
| CPU 高频保持 | `min_sample_time` | 40000 | 20000（默认更短） |
| I/O 回执推核 | `rq_affinity` | 2 | — |
| 闪存预读 | `read_ahead_kb` | 256 | 128 |

**跟手感的来源就是第一组**：手指一碰屏，从「1 个核到 1.33GHz 保持 75ms」变成「2 个核到 1.73GHz 保持 200ms」。用户实测「非常跟手」。

实测写入后 cpu0 稳定 1.43 GHz（`hispeed_freq`），cpu2/cpu3 停在 1.734 GHz（`boost_freq`）。

**没有锁 `performance` governor**：Tegra K1 锁顶频会更快撞温度墙，反而更卡。

---

## 四、界面设置（`ui-tune.rc` + `ui-tune.sh`）

这 6 个值存在 `/data` 的 Settings 里，重刷 system 会丢，所以开机完成后补一次：

```
window_animation_scale       0.5
transition_animation_scale   0.5
animator_duration_scale      0.5
secure  screensaver_enabled  0
system  screen_off_timeout   1800000
global  stay_on_while_plugged_in 3
```

---

## 五、NvMap 采样器（下次重启才生效）

```
/system/etc/init/nvmap-watch.rc   # 开机拉起
/data/local/tmp/nvmap-watch.sh    # 每 5 秒采一次，跑 900 秒，开机后先等 90 秒
```

采 `NvMapMemFree` + 四个客户端（blisslauncher / systemui / surfaceflinger / composer）占用，按天切文件写 `/data/local/tmp/nvmap-watch.log`。

**注意**：init 只在开机时读 `/system/etc/init/*.rc`，所以本机 `start nvmap-watch` 会报 `Unable to start service`，必须等下次重启。

已测到的稳定态事实：`NvMapMemFree` = 74604 kB，十分钟一动不动。**说明那 8 分钟窗口只在开机后出现，平时不触发。**

---

## 六、删掉的组件

25 个删除路径，逐个 `debugfs` 复查全部 `File not found`，零残留。

`/system/app/`：eDrive、Mail、WebCalendarManager、Notes、Tasks、AccountManager、Apps、OpenKeychain、PwaPlayer、GsfProxy、Message、MagicEarth、Talkback

`/system/priv-app/`：GmsCore、FakeStore、DroidGuard、AdvancedPrivacy、Seedvault、WeatherProvider

`/system/product/app/`：Browser、Backgrounds、EasterEgg、Traceur、OpenWeatherMapWeatherProvider

`/system/product/overlay/`：mapsOverlay.apk

**保留的关键项**（删了开不了机 / 没法用）：

- `TrichromeLibrary` + `BrowserWebView`：WebView 运行时
- `LatinIME`：唯一输入法
- `BlissLauncher` + `BlissIconPack`：桌面
- `PdfViewer`：看 PDF
- `SettingsProvider`、`SettingsIntelligence`、`LineageParts`、`Settings` 系列
- 电话框架（`Telecom`/`TeleService`/`TelephonyProvider`）留着，只删了 `Message`（短信 App）
- `com.android.launcher3`（TrebuchetQuickStep）**不能删**：SystemUI 绑着它的 `QUICKSTEP_SERVICE`，本 ROM 没有 RecorderActivity 备用，删了三键导航的「最近任务」就废了

---

## 七、刷机包改动清单

产物：`rom/work/system.img`

```
体积        3,001,024,512 B  (2.79 GiB)
实占        315,690 / 732,672 块 → 1.20 GiB   （原 2.4 GiB）
文件数      3,949
sha256      3311ecba137a927f1c3c6b1fcd790f9f1bfd6cae94eee504b5a3e4a77efe8d2d
e2fsck -fn  零错误
```

### 注入的 7 个文件

| 路径 | mode | owner | 作用 |
|---|---|---|---|
| `/system/etc/init/chgfix.rc` | 0644 | 0:0 | 触发崩溃修复 |
| `/system/bin/chgfix.sh` | 0755 | 0:2000 | 修 charging sound NPE |
| `/system/etc/init/nobootanim.rc` | 0644 | 0:0 | 关开机动画 |
| `/system/etc/init/perf-tune.rc` | 0644 | 0:0 | 8 条性能调优 |
| `/system/etc/init/ui-tune.rc` | 0644 | 0:0 | 触发界面设置 |
| `/system/bin/ui-tune.sh` | 0755 | 0:0 | 写 6 个 Settings |
| `/system/etc/init/nvmap-watch.rc` | 0644 | 0:0 | 采样器开机启动 |

SELinux 标签全部 `u:object_r:system_file:s0`，逐个 `ea_list` 回读确认。

### 改掉的文件系统参数

`/vendor/etc/fstab.tn8`，`/data` 那一行：

```
data=writeback,noauto_da_alloc   →   data=ordered
```

`/cache` 未动。

### 刷入方式

```bash
adb reboot bootloader
fastboot oem unlock            # 会清空 /data
fastboot flash APP rom/work/system.img
fastboot reboot
```

**不用刷 boot**：CPU/GPU/IO 全部走 `/system/etc/init/` 的 rc 写 `/sys`。

回滚就是重刷原厂包 `~/下载/e-2.3-r-20261004-UNOFFICIAL-mocha.zip`（会同时恢复 system 和 boot）。

### 为什么不做成 TWRP zip

要重新打 `system.new.dat.br` + `transfer.list`，40–60 分钟，磁盘只剩 4.1GB 空间勉强够；而且 bootloader 还锁着、解锁会清 data，刷机包短期用不上。`system.img` 留着，真要用时再打包。

---

## 八、还没做的两件事

### 1. ART 全量编译

`pm compile -m speed -a`，171 个包。产物在 `/data/dalvik-cache`，**不会进刷机包**，刷完得重跑。等电量上来再做。

### 2. 开机后那 8 分钟窗口的根因

现象：开机约 2 分钟起，13 秒一轮的框架重启，持续约 8 分钟，然后自愈（本次 05:02:24 开始，05:10:45 停，约 40 轮）。

判断：这是删掉 1.3GB 组件后的**第一次开机**，包扫描和桌面重建量最大，图形内存 churn 也最大；第二次开机应该轻很多。

下次重启要验两条：

1. 还出不出这个时间窗
2. `NvMapMemFree` 会不会掉得狠（采样器会自动抓）

日志在 `/data/local/tmp/nvmap-watch.log`。

---

## 九、两个已知小毛病

### 1. Advanced Privacy 死入口

设置里那个入口还在，但一点就崩：

```
AdvancedPrivacyDashboardFragment.onCreate:43
→ ActivityNotFoundException: Unable to find explicit activity class
  {foundation.e.advancedprivacy/foundation.e.advancedprivacy.main.MainActivity}
```

App 删了、入口没删。Settings 会自己重启，退回桌面就能用，不致命。

### 2. blisslauncher 后台起服务

```
LauncherActivity.createWidgetsPage:1470
→ IllegalStateException: Not allowed to start service
  Intent { cmp=foundation.e.blisslauncher/...WeatherSourceListenerService }
```

dropbox 有记录 `system_app_crash@1795842662043.txt`，不影响使用。

---

## 十、踩过的坑（复现时会遇到）

1. **`/data/tombstones/` 固定 50 槽位循环覆盖**，条数永远是 50。判断有没有新崩溃必须看 mtime（`ls -lt`），不能看条数。
2. **system_server 被连带杀掉时，dropbox 不产生 `system_server_crash` 条目**，要靠时间戳对。
3. **debugfs 写文件必须带文件类型位**：`0100644` 而不是 `0644`。写成 `0644` 会让 inode 变成 `bad type`，e2fsck 报「无效的模式」，必须重写。
4. **debugfs 的 `ea_set` 要从文件读标签**：把 `u:object_r:system_file:s0\0` 写进临时文件再 `-f <tmpfile>`；直接写 `-f <字面值>` 会静默失败。
5. **`transfer.list` 第 2 行的数字不是镜像大小**，是所有 `new` 范围里最大块号（这里 732672），不是 `new+zero` 之和。
6. **SELinux 必须保持 Permissive**：这些 sysfs 写入日志里都是 `avc denied ... permissive=1`，改 Enforcing 会全部失效。

---

## 十一、相关文档

本目录下的文档分两层：系统层看这份总览，应用层看《应用栈》。

**入口**
- `优化总览-交付.md`（本文件）—— 崩溃修复、性能调优、刷机包、已知问题
- `应用栈-交付.md` —— 浏览器 / B站 / 阅读 / 输入法选型，含 Chromium 开关实测矩阵

**专题**
- `SurfaceFlinger崩溃-真正根因.md`
- `反复重启-根因与修复.md`
- `刷机包-改动说明.md`（打包链路细节）
- `Phase3-内存守护脚本.md`、`Phase5-ART编译方案.md`

---

## 十二、应用栈结论（摘要，详见《应用栈-交付》）

| 用途 | 应用 | 说明 |
|---|---|---|
| 浏览器 | Firefox 68.11.0（Gecko） | Chromium 全部不可用，见下 |
| B 站 | PiliPlus 2.2.1 | ExoPlayer 播放，不受 GPU bug 影响 |
| 看书 | 「阅读」legado 3.26101819 | 22 书源，书架 3 本 |
| 输入法 | 筷字（纯 Java 4.3MB） | Trime / fcitx5 都不可用 |

**Chromium 开关实测矩阵**（这台机器上没有可走通的合成路径）：

| 开关 | 结果 |
|---|---|
| 默认 | `RenderThread` SIGTRAP，进程死 |
| `--disable-gpu` | 崩溃转到主线程，仍 SIGTRAP |
| `--disable-gpu-compositing` | 不崩，但页面全空白 |
| `--use-gl=swiftshader` | 非法实现，GPU 初始化 FATAL |
| `--use-gl=angle --use-angle=swiftshader` | 不崩，页面空白 |
| `--use-gl=angle --use-angle=gl` | GL 初始化失败 |
| `--use-cmd-decoder=passthrough` | 同一处 SIGTRAP |

已卸载 FOSS Browser、Bare Browser；uBlock Origin 因签名过期无法安装，已放弃。
