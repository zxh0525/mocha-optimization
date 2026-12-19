# Little AI OS · 小米平板 1 原生 Launcher

面向小米平板 1（mocha，4:3 横屏，Android 11）的 Kotlin 原生桌面。单文件 `android/src/LauncherActivity.kt`（约 1200 行），使用系统 View 与静态组件，不依赖 Jetpack/Compose。

![首页横屏 0.14](screenshots/0.14-首页横屏.png)

## 当前版本：0.15（2026-12-17）

- 0.15 新增 **MediaFloor 影音自适应 CPU 下限**：复用 `PlaybackAccess` 监听媒体播放状态，播放时把 `cpu0/cpufreq/scaling_min_freq` 提到 312 MHz，所有 `USAGE_MEDIA` 音轨停止后等待 1.5 s 复查，空闲则恢复 204 MHz。无轮询、无唤醒锁，纯画面视频不触发。详见 [docs/09](../docs/09-adaptive-cpu-floor.md)。
- 需要通知使用权；需要 `/system/etc/init/perf-tune.rc` 开机默认 204 MHz 且 `scaling_min_freq` 属组为桌面 UID（本机为 `system:10071`，`0664`）。规则与回滚脚本见 [system/adaptive-floor](../system/adaptive-floor)。

### 功能

- 4:3 横屏首页：时钟日期、网络/电量状态（读取系统真实值）、每日名言、AI 本地指令区、今日日程与待办、音乐控件、影音与阅读入口、全部应用列表、设置面板（原地展开，不重建首页）。
- 本地指令：`整理今天`、`添加待办 …`、`查看待办`、`现在几点`；日历读取需要系统日历权限（未授权时显示提示）。
- 音乐控件：显示 Ncrust 封面、曲名、歌手与可拖动进度（依赖通知访问权限读取 MediaSession，Ncrust 包名 `com.takahashirinta.ncrust`）；默认发送 Android 媒体键。
- 外观：深色/浅色/跟随系统；10 张内置 4:3 壁纸，可手动切换或按小时轮换；主题色与点击反馈遵循系统动画设置。
- 0.14 性能：设置面板复用、文字去重、应用列表与图标缓存；设置切换场景卡顿帧 45.35% → 21.875%（见 [docs/06](../docs/06-desktop-jank-audio.md)）。
- 设置里提供「Little Home」按钮，打开自部署的 Little Home 站点（`LauncherActivity.kt` 中 `https://little-home.tail7e66d7.ts.net/` 为作者实例，fork 请替换）。

### 权限

- `ACCESS_NETWORK_STATE`、`INTERNET`、`READ_CALENDAR`。
- 可选：通知访问（`PlaybackAccess`，`BIND_NOTIFICATION_LISTENER_SERVICE`）用于媒体信息与 MediaFloor。测试后应撤回临时授权，由用户按需开启。

## 构建

依赖：JDK 17、Android platform `android-34`、build-tools `34`、Kotlin 1.9.24。默认从 `~/.cache/little-ai-android` 读取，可用 `LITTLE_ANDROID_TOOLS` / `JAVA_HOME` 覆盖：

```
$LITTLE_ANDROID_TOOLS/
├── jdk/
├── android-14/        # build-tools 34（含 d8、aapt2、zipalign、apksigner）
├── android-34/android.jar
├── kotlin/            # kotlinc + kotlin-stdlib-1.9.24.jar
└── little-ai-os-debug.p12   # 首次构建自动生成的开发签名
```

```bash
./build-apk.sh
# 输出 releases/Little-AI-OS-0.15.apk
adb install -r releases/Little-AI-OS-0.15.apk
```

已签名的 0.15 APK 在 [releases/Little-AI-OS-0.15.apk](releases/Little-AI-OS-0.15.apk)（开发签名，仅用于体验）。

## 安装与回滚

- 从应用列表启动即可试用；设为默认桌面可在应用内设置中打开系统默认桌面选择，或到 Android「默认应用」里指定。测试后如需恢复原桌面（BlissLauncher）同样在系统默认应用里改回。
- 覆盖安装不会清数据；**不要用卸载再安装回退**（会清掉日程/待办/壁纸设置）。
- 使用 MediaFloor 前先确认已应用 `system/adaptive-floor/` 的 `perf-tune.rc` 与属组；卸载或重装 Launcher 前先运行 `bash system/adaptive-floor/apply.sh rollback`，重装后核对新 UID 再安装（属组绑定的旧 UID 可能被复用）。
- 若 Launcher 异常退出，CPU 下限可能停在 312 MHz，直到重新打开并重连通知服务。

## 验收边界

- 真机验证环境：mocha / /e/OS-R 2.3 / Android 11（2048×1536 横屏）。
- 验证过的：首页、应用列表、主题切换、中文输入、Ncrust 播放/暂停/拖动、设置切换卡顿对照、0.15 播放→312 MHz / 暂停→204 MHz（重启后同样通过）。
- 未接入/未验证：AI Gateway、语音、服务器监控、日历汇总全链路、长时续航与音质。Agent 状态显示「未连接」是真实状态。
- 初始冷启动约 914 ms、PSS 约 29 MiB（0.1 时短测，仅供参考）。

## 截图

| 首页（0.14） | 音乐控件（0.8） | 中文输入（0.9） |
|---|---|---|
| ![](screenshots/0.14-首页横屏.png) | ![](screenshots/0.8-音乐控件.png) | ![](screenshots/0.9-中文输入实测.png) |
