# mocha 反复重启（黑屏循环）根因与修复

设备：小米平板1（mocha，Tegra K1），`/e/OS 2.3-r`，build `eng.ronnz.20261004.192055`
日期：2026-11-28

## 症状

用着用着屏幕黑一下、回到开机动画、再进桌面，看起来像"重启"。**内核并没有重启**（`/proc/uptime` 单调增长），是 Android 框架层在反复重启。

## 根因（已确认）

`/data/system/dropbox/system_server_crash@1795834886090.txt`：

```
java.lang.NullPointerException: uriString
  at android.net.Uri.parse(Uri.java:458)
  at com.android.server.power.Notifier.playChargingStartedFeedback(Notifier.java:857)
  at com.android.server.power.Notifier.showChargingStopped(Notifier.java:887)
  at android.os.Handler.dispatchMessage(Handler.java:106)
  at com.android.server.SystemServer.run(SystemServer.java:631)
```

`Settings.Global.CHARGING_STARTED_SOUND` 为 **null**，而这个 /e/OS 构建的 `Notifier.playChargingStartedFeedback()`
没有判空就直接 `Uri.parse(...)` → 充电相关通知一触发，system_server 就抛 NPE 崩掉。

## 连锁反应（为什么会看到"重启"）

```
system_server 启动
  → ~13 秒后 ChargingStarted/Stopped 通知触发
  → NPE，system_server 死
  → init 重启 zygote / system_server
  → SurfaceFlinger 复位显示 → panel FB_BLANK_POWERDOWN / UNBLANK
  → composer@2.1-service 在 glc_set 里销毁 GraphicBuffer
  → std::bad_function_call → SIGABRT（次级崩溃）
  → 屏幕黑、回开机动画
  → 循环
```

关键证据：面板灭亮事件周期 13.4 秒，与 composer 崩溃周期完全一致；
`hwcomposer.tegra.so` 崩溃栈固定在 `destroy_graphic_buffer → GraphicBuffer::~GraphicBuffer → __throw_bad_function_call`。
**composer 是被牵连的，不是主因。**

## 修复（已验证）

```bash
adb shell settings put global charging_started_sound "file:///system/media/audio/ui/ChargingStarted.ogg"
adb shell settings put global charging_sounds_enabled 0
```

写入后：
- system_server PID 稳定 76 秒以上（原来每 13 秒换一次）
- composer 崩溃在 03:12:09 之后**完全停止**
- 设置已落盘：`/data/system/users/0/settings_global.xml` 里有 `charging_started_sound` 一行，重启后仍在

## 必须记住的

1. **这个值存在 `/data` 里，不是 `/system`。所以解锁 bootloader（会清 /data）之后必须重新写一次**，
   否则第一次开机又会陷入同样的 13 秒循环。
2. 刷我们的 CLEAN 包不会自动带上这条设置（它在 /data，不在 system 分区）。
3. 根治需要改 ROM：给 `Notifier.playChargingStartedFeedback()` 加判空，或在 SettingsProvider 的
   `defaults.xml` 里补 `def_charging_started_sound`。目前用运行时设置绕过。

## 排除掉的说法

| 说法 | 结论 |
|---|---|
| 插拔数据线触发（`bq2419x: Setting system on`） | 本次 `dmesg` 里 0 次，**不是**它 |
| 内存/NvMap 耗尽 | ~~有 235MB 空闲时仍崩，不是内存~~ **此条已更正**：235MB 是刚重启完取的数，6 秒后就被吃到 8MB，崩溃正发生在耗尽那一刻。见 SurfaceFlinger崩溃-真正根因 |
| bootanimation 占 58 MB | ~~停掉后仍崩，不是它~~ **此条已更正**：`kill` 无用是因为 boot 完不成、init 会把它再拉起（实测 pid 14417→15102 连续复活）。用 `debug.sf.nobootanimation=1` 让它从不启动才是解。见 SurfaceFlinger崩溃-真正根因 |
| memguard 误杀 | memguard 日志无任何 kill 记录 |
| `/data` 被掉电写坏 | 无关键文件损坏，0 字节文件都是正常的 `.lost`/`-wal`/`-journal` |

## fstab 改动验收（同一轮完成）

`/data` 挂载已从 `data=writeback,noauto_da_alloc` 变为 `data=ordered`，重启后实测：

```
/dev/block/mmcblk0p29 on /data type ext4 (rw,seclabel,nosuid,nodev,noatime,resgid=1065,data=ordered)
```

`/cache` 保持 `data=writeback,nodelalloc`。备份：
`/system/vendor/etc/fstab.tn8.bak.20261128-110458`、宿主 `backups/fstab.tn8.20261128-110458.bak`。

## 仍然存在的问题

- `bootanimation` 在 system_server 重启后会被重新拉起（pid 10851），占 ~25 MB PSS + NvMap
- 一次 `system_server_lowmem`（AMS 报 400MB total），zram 786 MB 但 `used=0`（anon 只有 127 MB，没有可换出的页）
- NvMap 空闲在 5–45 MB 之间浮动，偏紧
