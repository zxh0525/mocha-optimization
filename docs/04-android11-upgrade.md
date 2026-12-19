# 最终报告 · final-report.md

对象：小米平板 1（mocha，16GB，Tegra124 K1，序列号 <serial>）
目标：/e/OS-R 2.3 / Android 11　用于 AI 桌面中控
完成时间：2026-11-23 04:25　执行主机：Ubuntu（zsh）

---

## 1. 结论

**升级成功。** 设备已从 LineageOS 14.1 / Android 7.1.2 升级到 **/e/OS-R 2.3 / Android 11（SDK 30）**，经过 16GB 重分区。

| 项 | 结果 |
|---|---|
| ROM SHA-256 | `5230f3fb080da126febd8f47b00839bf3449705a75bd4e5b70a738a3f0223aae` ✅ 与发布页一致 |
| 设备断言 | `ro.product.device == "mocha"` ✅ 通过 |
| 安装结果 | `script succeeded: result was [1.000000]`，`Updater process ended with RC=0` ✅ **无 E1001** |
| boot.img | LNX(p22) 前 7,088,128 B 的 SHA-256 与 ROM 内 boot.img **完全一致** ✅ |
| 首启 | `sys.boot_completed=1`，指纹 `Xiaomi/lineage_mocha/mocha:11/RQ3A.211001.001/eng.ronnz.20261004.192055:userdebug/test-keys` ✅ 与 ROM 元数据吻合 |
| 稳定性 | 17 分钟运行，**crash buffer 0 条、system_server FATAL 0 条、无 ANR**，boot reason `reboot,factory_reset` ✅ |
| GPT | `sgdisk --verify` → **No problems found** ✅（主备双全） |
| ⚠️ 浏览器 | **网页内容无法渲染** —— 详见第 5 节（ROM 级缺陷，与本次重分区无关） |

## 2. 最终分区状态

```
Disk /dev/block/mmcblk0: 30777344 sectors, 14.7 GiB
Disk identifier (GUID): FF293EB3-70DC-5055-70ED-EED51CBED4D8   ← 未变
Partition table holds up to 128 entries
Main partition table begins at sector 2 and ends at sector 33    ← 标准布局
First usable sector is 34, last usable sector is 30777310
```

| # | 名称 | 起始 → 结束扇区 | 容量 | 升级前 |
|---|---|---|---|---|
| 1–25 | NVC … BKE | 4,096 → 524,287 | — | **完全未动**（逐一比对确认） |
| 26 | **APP** (system) | 524,288 → 6,815,743 | **3.000 GiB** | 1.246 GiB |
| 27 | **AP1** (system1) | 6,815,744 → 6,825,983 | 5.0 MiB | 4.4 MiB |
| 28 | **CAC** (cache) | 6,825,984 → 7,649,279 | 402.0 MiB | 384 MiB |
| 29 | **UDA** (data) | 7,649,280 → 30,773,247 | **11.026 GiB** | 12.799 GiB |

ROM 要求的 system 尺寸 = **3,001,024,512 B（2.7949 GiB）**，实际 APP = 3,221,225,472 B，**余量 210 MiB**。

### 顺带修好的一个既有缺陷
重分区前 `sgdisk --verify` 报 *"The CRC for the backup partition table is invalid"* —— **备份 GPT 本来就是坏的**。
根因：原表 29 条目 = 3712 B = 7.25 扇区，sgdisk 写备份表时按 floor 只留 7 扇区，最后一条 p29 被表头覆盖。
改用标准的 128 条目布局（32 扇区整除）后，**备份表自洽，`--verify` 现在报 No problems found**。

## 3. 逐项测试结果

| 测试项 | 结果 | 证据 |
|---|---|---|
| 系统启动 | ✅ | `sys.boot_completed=1`，Android 11 / SDK 30 |
| 触屏 | ✅ | `atmel-maxtouch` @ `/dev/input/event3`，加载 ROM 自带 `atmel-maxtouch.kl` |
| Wi-Fi | ✅ | 已连 **"<WIFI_SSID>"** <TABLET_IP>，72 Mbps，Supplicant COMPLETED；扫描到 4 个 AP |
| 充电与温度 | ✅ | Charging / 100% / health Good / 电池 32.6 °C / USB online=1 |
| 休眠唤醒 | ✅ | `mWakefulness=Asleep` → `mScreenOn=false` → 唤醒 → `Awake`，系统存活 |
| USB ADB | ✅ | 全程可用，recovery 与正常模式均已验证 |
| 内存 / CPU | ✅ | 1928 MB RAM，4 核 Tegra K1 |
| 浏览器加载本地中控页面 | ❌ | **网络通了，渲染层挂掉** —— 见第 5 节 |
| 连续运行稳定性 | ✅ | 17 分钟 0 崩溃 0 ANR |

### 本地中控页面连通性（网络层已验证 ✅）
用 `python3 -m http.server` 在宿主 <HOST_IP>:8080 起服务，平板上自建深色中控页：
- 设备侧 `curl http://<HOST_IP>:8080/` → **HTTP 200**，正文 1311 B 完整取回
- 浏览器侧服务器日志确有 `GET / HTTP/1.1 200/304` —— **页面确实被下载并解析**
- 失败发生在**合成/显示**环节，不是网络环节
- 测试页已存档：`artifacts/midctl-testpage.html`

## 4. 相对任务书的三点修正

1. **ROM 需要的 system 尺寸比"3GB"更精确**：ROM 内 ext4 实测 **732,672 × 4096 = 3,001,024,512 B**。十进制 3,000,000,000 B **少 1,024,512 B 会装不下**，必须按 3 GiB 建。
2. **原 `repartition16.sh` 不可原样运行**（沙盒实测，非纸面推断）：
   - `15.8GB` = 十进制 15,800,000,000 B = 扇区 30,859,375 **超出盘尾 30,777,344**；parted **不报错、exit 0，静默截断**
   - 无失败中止，任何一步失败都被掩盖
   - `mke2fs -b 4096` 打在 5 MB 的 AP1 上 → 静默建出**无日志 ext4**
   - parted 的 MB/GB 是**十进制**（实测 268MB → 扇区 523,437）
3. **备份 GPT 原本就是坏的**（主表完好），已在本次写入中一并修复。

## 5. ⚠️ 未达成项：浏览器网页渲染

### 现象
浏览器能打开 URL、能取回完整页面，但**内容区全白**（像素实测 (255,255,255)）；工具栏等原生 UI 正常渲染。

### 根因（已定位到驱动调用级，非推测）
```
E libEGL  : eglCreateContextImpl:966 error 3004 (EGL_BAD_ATTRIBUTE)
E chromium: [ERROR:gl_display.cc(515)] EGL Driver message (Error) eglWaitSync: eglWaitSync failed
E chromium: [ERROR:gl_fence_egl.cc(119)] Failed to wait for EGLSync. error:EGL_BAD_MATCH
F libc    : Fatal signal 5 (SIGTRAP), code 4 (TRAP_HWBKPT) in tid (CompositorGpuTh)
W chromium: The GPU process has crashed 21 time(s)
```
Chromium 123 的 GPU 进程向 Tegra K1 的 NVIDIA 驱动请求**其不接受的 EGL context 属性** → 驱动报 `EGL_BAD_ATTRIBUTE` → Chromium 的 CHECK 触发 SIGTRAP → GPU 进程无限重启 → 网页内容永远无法合成。
运行时 GLES 版本：`NVIDIA Tegra, OpenGL ES 3.1 NVIDIA 343.00`；`ro.opengles.version=196610`（3.2）。

### 已排除的可能（都做了实测，不是推断）
| 假设 | 实测结果 |
|---|---|
| 与本次重分区有关 | ❌ 分区布局与图形驱动无关；系统 UI（HWUI）渲染完全正常 |
| 网络/页面问题 | ❌ HTTP 200，正文完整取回，服务器日志有请求 |
| ROM 的 vendor 装错了驱动 | ❌ ROM 源码仓库 `vendor_xiaomi_mocha-nexus9egl` 的 EGL/GLES 与设备上**导出符号完全相同（147 个，零差异）、EGL 扩展集相同（各 22 个）**，只是不同构建 → **同代驱动，换 vendor 无用** |
| 命令行可强制软件渲染 | ❌ `/data/local/tmp/chromium-command-line`、SharedPreferences `gpu_preferences`、Local State `gpu_preferences`、`browser_command_line` 全部被忽略 —— Chromium 的 `initCommandLine` / GpuPreferences 对**非 debuggable** 应用不生效（该包 `pkgFlags` 无 DEBUGGABLE） |
| `--in-process-gpu` | ❌ GPU 崩溃被带进主进程 → 整屏黑（更糟） |
| `--disable-gpu-rasterization` | ❌ 不阻止 GPU 进程在 EGL 初始化阶段崩溃 |
| WebView 路径可用 | ❌ `com.android.webview` 的 LicenseActivity 同样 `EGL_BAD_ATTRIBUTE`，HTML 正文空白（原生标题栏正常） |

### 对中控用途的实际影响
- ✅ **网络与页面服务侧完全正常** —— 中控页面能被平板取到、执行 JS、传回数据
- ✅ **所有原生 UI 渲染正常** —— 设置、桌面、开发者界面都正常
- ❌ **Chromium 系（独立浏览器 + WebView）无法显示网页**

### 可选出路（按推荐度）
1. **刷 XDA 主帖的 "Shield blobs"**（本方案唯一没执行、也唯一没取证成功的一步）。
   Shield Tablet K1 出厂是 Android 7/8，**其 vendor 里的 NVIDIA GLES 驱动比 343.00 新**，换过去 Chromium 大概率能跑。
   本次按工单"不混刷 Stock 与 Shield"未执行；但若中控必须用浏览器，**这应作为下一步单独评估**（会动 bootloader/TOS，需重新做恢复预案）。
   ⚠️ XDA 帖正文因 Cloudflare 403 未能直取（Wayback 超时、CORS 代理返挑战页），具体文件名与顺序尚未确认。
2. **换一个更老的浏览器引擎**（Chromium 90 前后的独立浏览器 APK 即可，不需平台签名）。
   旧 LineageOS 14.1 的浏览器在**同一块驱动**上能正常显示网页 —— 这证明**该驱动并非完全不能出图**，只是扛不住现代 Chromium 的 EGL 请求。
   本机装 APK 需 adb install（可直接从宿主推），**无需 root**。
3. **中控改用原生界面**（不依赖 WebView）：HWUI 渲染完全正常。

## 6. 遗留事项

| 项 | 说明 |
|---|---|
| XDA 主帖正文 | 未能直取（Cloudflare 403 / Wayback 超时 / 代理挑战页）。已通过搜索交叉印证安装流程为「重分区 → Format data → 装 ROM」，与本次执行一致 |
| Stock blobs 是否必需 | 未证实。按"不混刷"原则本次未刷任何 blobs；bootloader 保持原厂（p3/p4 含 `Mocha` 标识），ROM 自带 boot.img 已正确写入 LNX |
| 旧系统/旧 Boot/旧数据 | 不可恢复（用户已明示接受） |
| ROM 已知问题 | 开发者自述：FM Radio、Synaptic Touch |
| GApps | ROM 不含；XDA 注明 GApps 需要 3GB repartition（本次 APP=3.000 GiB ✓ 满足） |

## 7. 交付物

```
~/mipad1-upgrade/
├── inspection.md                    P0 检查报告（设备几何/GPT/ROM 解析/脚本审查/源核验）
├── plan.md                          执行方案 / 风险 / 恢复预案
├── repartition-16gb-reviewed.sh     经审查的重分区脚本（--dry-run 与实跑均通过）
├── upgrade-log.md                   逐步执行日志
├── final-report.md                  本文件
└── artifacts/
    ├── gpt-primary-backup.bin       GPT 备份（回滚用，17,920 B）+ .sha256
    ├── gpt-primary-raw.bin          GPT 前 34 扇区原始 dump（带 CRC 自校验）
    ├── repartition-run.log          重分区脚本完整执行日志
    ├── ORIGINAL-repartition16.sh-UNREVIEWED   开发者原脚本（留档，未运行）
    ├── ORIGINAL-repartition.sh-UNREVIEWED     开发者外层脚本（留档，未运行）
    ├── parted-arm32-v3.2            仓库自带 parted（ARM 静态），只读交叉校验备存
    ├── midctl-testpage.html         本地中控测试页（已验证 HTTP 200）
    └── screenshots/                  6 张过程证据截图
```

### 回滚方式（如需）
```bash
# GPT 回滚（分区表写坏时唯一能救的）
adb push artifacts/gpt-primary-backup.bin /tmp/gpt.bin
adb shell "sgdisk --load-backup=/tmp/gpt.bin /dev/block/mmcblk0"
# 回刷原 Recovery
adb push ~/mipad1-backup/recovery-original.img /tmp/rec.img
adb shell "dd if=/tmp/rec.img of=/dev/block/platform/sdhci-tegra.3/by-name/SOS"
```

---
当前: 小米平板 1 / /e/OS-R 2.3 · Android 11 升级 / 结果：升级成功并通过除浏览器渲染外的全部验证项 / 下一步：浏览器渲染（Shield blobs 或更换浏览器引擎）
