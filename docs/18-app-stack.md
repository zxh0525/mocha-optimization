# mocha 应用栈 · 交付

设备：小米平板 1（mocha）· `/e/OS 2.3-r-20261004-UNOFFICIAL-mocha` · Android 11 · SDK 30
平台限制：**只有 armeabi-v7a**（Tegra K1 = Cortex-A15，无 64 位模式，`abilist64` 为空）
内存：1974960 kB（约 1.9GB）+ 768MB swap
`/data`：11G 总量，10G 可用

日期：2026-11-28

---

## 一、总览

| 用途 | 应用 | 版本 | 体积 | 状态 |
|---|---|---|---|---|
| 浏览器 | Firefox（Fennec） | 68.11.0 | 53.5 MB | 可用 |
| B 站 | PiliPlus | 2.2.1 | 24.2 MB | 可用（含弹幕） |
| 看书 | 「阅读」legado | 3.26101819 | 27.8 MB | 可用（22 书源 + 3 本在架） |
| 输入法 | 筷字输入法 | 311 | 4.3 MB | 可用（滑行拼音） |
| 音乐 | NCRust | — | — | 保留（有异响待查） |

已卸载：FOSS Browser、Bare Browser（共约 212MB，理由见下）。

---

## 二、浏览器：为什么只能是 Firefox 68

### 2.1 根因在 GPU 驱动，不在浏览器

Chromium 内核的 WebView 在这台机器上有确定性崩溃：

```
E chromium: [ERROR:gl_fence_egl.cc(119)] Failed to wait for EGLSync. error:EGL_BAD_MATCH
F libc    : Fatal signal 5 (SIGTRAP), code 4 (TRAP_HWBKPT), fault addr 0x0
```

调用链：`RenderThread` → `WebViewFunctor::drawGl` → `libwebviewchromium_plat_support.so::draw_gl`
→ `libmonochrome.so` → `gl_fence_egl.cc` 的 `eglWaitSyncKHR`。

Tegra K1 的闭源 GPU blob 对 `EGL_KHR_fence_sync` 的实现返回 `EGL_BAD_MATCH`，
Chromium 把「等待 EGLSync 失败」当成致命错误，直接 `IMMEDIATE_CRASH()`。

**这不是版本问题**：屏幕上的系统 WebView 是 Chromium 123，自己带 Chromium 156 的 Bare Browser
照样崩（GPU 进程崩了 22 次，页面全黑）。换内核版本没有任何用。

### 2.2 Chromium 开关实测矩阵

`/data/local/tmp/webview-command-line` 测试的完整结果，以后不必再为 Chromium 试：

| 开关 | 结果 |
|---|---|
| 不加开关（默认） | `RenderThread` 收到 SIGTRAP，进程死 |
| `_ --disable-gpu` | 崩溃从 `RenderThread` **转移到主线程**（`tid == pid`），仍是 SIGTRAP |
| `_ --disable-gpu-compositing` | **不崩溃**（`signal 5` 计数 0，进程存活），但**页面全空白** |
| `--use-gl=swiftshader` | 开关本身非法：`gl=none` 不在允许列表，`[FATAL:gpu_service_webview.cc(36)] gpu::InitializeGLThreadSafe() failed` |
| `--use-gl=angle --use-angle=swiftshader` | 不崩溃，页面仍空白 |
| `--use-gl=angle --use-angle=gl` | GL 初始化直接失败，FATAL |
| `--use-cmd-decoder=passthrough` | 同一处 SIGTRAP，无改善 |

**结论**：只要走 `eglWaitSyncKHR` 就会 deterministic 失败；关掉 GPU 合成后内容又合成不出来。
Chromium 在这台机器上**没有可走通的合成路径**，不是调参能解决的。

### 2.3 Gecko 不走那条代码，所以能用

Firefox 68 是最后一个提供 32 位 ARM 构建的版本：

```
包名         org.mozilla.firefox
版本         68.11.0
primaryCpuAbi armeabi-v7a
来源         archive.mozilla.org → mobile/releases/68.11.0/android-api-16/multi/
             fennec-68.11.0.multi.android-arm.apk（53,543,974 B）
```

实测：

- `cn.bing.com` 完整渲染（图片、布局、中文字体正常）
- `www.bilibili.com` 网页版完整渲染（封面、分区栏、推荐流都在）
- 全程 `signal 5` 计数 0

**代价必须说清**：2020 年的版本，已知安全漏洞不会再修。

- 不要用它登录账号、不要付款、不要填个人信息
- 只当看内容的工具
- 用新 JS 特性的网站可能白屏

### 2.4 uBlock Origin：装不上，已放弃

不是没试，三种方式都失败：

1. `file:///sdcard/Download/uBlock.xpi` 打开 → 「访问该文件的要求被拒绝」（Android 11 分区存储 + Firefox 拒绝外部 file://）
2. 放进 Firefox 私有目录 `/data/data/org.mozilla.firefox/files/` 再打开 → 弹出安装确认，点「允许」后报 **「该附加组件无法安装，因为它似乎已损坏」**
3. root 直接塞进 profile 的 `extensions/uBlock0@raymondhill.net.xpi`（改 owner 为 firefox uid、权限 600），重启 Firefox 看 `about:addons` → **只有 Default 主题，扩展被丢弃**，目录里文件已被删

原因是签名：uBO 1.44.4 的 XPI 的 `strict_min_version` 是 68.0，版本上完全兼容，
但它是 2022 年在 AMO 签的，Firefox 68 用旧式 PKCS#7（`META-INF/mozilla.rsa`）校验，
**签名已过期就判「损坏」**。`about:config` 里的 `xpinstall.signatures.required` 在正式版构建上不生效。

替代：Firefox 68 自带跟踪保护默认开启，能挡掉大部分跟踪脚本。

---

## 三、B 站：PiliPlus 2.2.1

```
包名          com.example.piliplus
版本          2.2.1-217fb54f5（versionCode 5655）
minSdk        24（Android 7.0）
targetSdk     37
体积          25,363,615 B（armv7 分包）
```

选它的原因：**Flutter + ExoPlayer，视频播放不经过 Chromium**，所以不受 §2 那个 GPU bug 影响。
只有内嵌网页部分会崩，主体功能没事。

实测：推荐流正常、封面加载正常、点开视频**能播放且弹幕正常滚动**。

备选没用的原因：

- pilipala `1.0.27.0402`：2025-04 的版本，比 PiliPlus 老一年多
- bilimiao2 `2.5.4`：只有一个 universal 包，没拆 ABI，需要再验证

---

## 四、阅读：legado 3.26101819

```
包名          com.legado.app.release
版本          3.26101819（2026-10-18 稳定版，非 pre-release）
体积          27,796,964 B（universal，含 lib/armeabi-v7a）
来源          github.com/LegadoTeam/legado releases
```

**书源**：导入 XIU2 精品书源（`https://legado.aoaostar.com/sources/71e56d4f.json`），
数据库核对 `book_sources = 22`，其中 **12 条启用**；
其余 10 条是书源作者自己标记「人机验证 / 搜索暂不可用」而禁用的（69书吧、八一中文、番茄小说2 等）。

没有导入 aoaostar 全量 3907 条 —— 会明显拖慢这台机器。

**书架 3 本**（数据库 `books = 3`，元数据取自 epub 内部）：

| 书名 | 作者 |
|---|---|
| 时间的秩序 | 【意】卡洛·罗韦利, 杨光 |
| 朗达·拜恩作品集（秘密+力量+魔力+秘密实践版+英雄，全五册） | 朗达·拜恩 |
| 第一推动丛书·物理系列（套装共9册） | 布莱恩·格林 |

书文件位置 `/sdcard/Books/`，第三本原名太长（含 z-library 站点名），推上去时改名为 `物理合集-11本.epub`，
导入后书名按 epub 元数据显示。

---

## 五、输入法：为什么最后落在筷字

试过三个，前两个都有硬伤：

### Trime 同文（失败）

两个版本都装了：`20261101`（15.3MB）和 `20260701`(14.9MB，targetSdk 35）。启动就崩：

```
W [main]: Skip starting rime: storage not available!
FATAL EXCEPTION: androidx.startup.StartupException:
  lateinit property _activeTheme has not been initialized
    at ThemeManager.getActiveTheme
    at TrimeInputMethodService.onCreateInputView
```

Rime 数据目录初始化不起来，导致主题永远没加载，`onCreateInputView` 一进来就炸。
试过 `pm clear`、创建 `/sdcard/rime`、授予 `MANAGE_EXTERNAL_STORAGE` 全盘权限，都没用。
新版那个更糟：安装后首次启动向导 `SetupActivity` 直接 ANR（`Input dispatching timed out`，CPU 0% 卡死）。

### fcitx5-android（失败）

`org.fcitx.fcitx5.android` 114 版（46MB）解包后 `lib/` 里**只有 x86_64**，没有 armv7 的 .so，
这台机器装上也跑不起来。上游已经不再出 32 位 ARM 构建。

### 筷字输入法（可用）

```
包名          org.crazydan.studio.app.ime.kuaizi
版本          311（2025-06）
体积          4,318,367 B
lib 目录      无（纯 Java/Kotlin，无 native 库 → 任何 ABI 都能装）
```

中文拼音输入，但**不是传统九宫格/全键盘，是滑行输入**：手指在拼音字母之间划过组成拼音，
配合拼音字母的组合特征提高准确率。键盘布局字母按六边形排布，含 `zh/ch/sh/ü` 等声母韵母块。

已设为默认输入法，键盘能正常弹出。**手感需要用户自己试**，用不惯要再换。

---

## 六、卸载清单与清理

| 应用 | 体积 | 卸载原因 |
|---|---|---|
| FOSS Browser `de.baumann.browser` | 3.5 MB | WebView 套壳，加载网页必崩（§2.1） |
| Bare Browser `org.barebrowser` | 208 MB | 自带 Chromium 156 也黑屏，GPU 进程崩 22 次 |

都卸干净了（`pm list packages` 里已无残留），本地安装包也删了。

---

## 七、壁纸

原图 `~/图片/ubuntu/pexels-this-and-no-internet-25-288559-19011093.jpg`（4160×3120 横图），
按 1536×2048 居中裁剪后设为壁纸（`dumpsys wallpaper` id 5 → 6）。

注意：机器当前是横屏 2048×1536（`user_rotation=1`、自动旋转开），
桌面会再裁一次，实际显示是山在中下部、上方留灰天空衬托图标。

---

## 八、还没做的

1. **NCRust 放音乐有异响**，看视频没有 → 判断在 NCRust 自己的音频输出链路，需要用户播放时抓
   `dumpsys media.audio_flinger` 看输出线程采样率、缓冲区、underrun 计数。`dumpsys` 本身可用（已验证能读到 15 个输出线程条目）。
2. **ART 全量编译**（`pm compile -m speed -a`，171 个包）：等墙充，电量需过 50% 且电流转正。
   当前 20%，USB 供电下净放电 -288 ~ -401 mA，不能跑。

---

## 九、相关文档

- `优化总览-交付.md`（系统层优化 + 刷机包，总入口）
- `刷机包-改动说明.md`（打包链路细节）
- `SurfaceFlinger崩溃-真正根因.md`、`反复重启-根因与修复.md`
