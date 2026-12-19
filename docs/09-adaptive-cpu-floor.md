# 影音自适应 CPU 下限（替代常驻 312 MHz）

日期：2026-12-17（Asia/Shanghai）。设备 mocha。承接 [docs/07](07-ncrust-xrun.md) 与 [docs/08](08-audio-floor-persist.md)。

## 结论

常驻 312 MHz 会让空闲时也抬高 CPU 下限。Launcher 0.15 改为**只在媒体音轨播放时**把 CPU 最低频率提升到 312 MHz，全部媒体音轨停止后等待 1.5 秒复查，仍空闲则恢复 204 MHz。没有新增轮询服务或唤醒锁。

## 实现

- 复用 Launcher 已有的 `PlaybackAccess`（通知访问监听服务），在播放状态变化时检查活动的 `USAGE_MEDIA` 音轨。
- 播放时：`scaling_min_freq = 312000`；停止后延迟 1.5 s 复查；无活动媒体音轨时写回 `204000`。
- 纯画面、无音轨的视频不触发。
- `/system/etc/init/perf-tune.rc` 开机默认写 `204000`；仅把 `cpu0/cpufreq/scaling_min_freq` 属组从 `system` 调为桌面 GID `10071`，模式仍为 `0664`，让 Launcher 可写。
- 未改内核、boot、最高频率、SELinux 或音频参数。

## 实测

### 重启前

- Ncrust 锁屏下两轮播放/暂停均读到 `312000 → 204000 kHz`。
- 第二轮播放/暂停时最高频率两次均为 `2218000 kHz`。结束时暂停，最低回到 `204 MHz`。

### 重启后（真实开机验收）

- 启动后属组 `10071` 自动恢复，Launcher `MediaFloor` 初始下限 `204 MHz`。
- 未手动写频率或权限。Ncrust 两次播放、两次暂停，媒体会话与下限读数一致：`204 → 312 → 204 → 312 → 204 MHz`；上限 `2218 MHz`；最终暂停。
- 启动 ID 由 `5b086129` 变为 `55d7c149`（前 8 位）。重启后一度黑屏、USB 断开超过两分钟，用户解锁后恢复；黑屏原因未判定。

## 验收边界与风险

- 仅验证播放/暂停切换，未重新测爆音、续航或长时稳定；不代表音质改善已被声学量测证实。
- 依赖桌面通知访问权限。卸载前先回滚；重装后需核对 UID，避免旧 GID 被复用。
- 若桌面异常退出，下限可能保持在 312 MHz 直到桌面重新连接并复查。
- 按用户要求跳过视频测试；本次未再重启（重启后测试见上）。

## 回滚

```bash
# 在仓库内，root ADB + 已连接设备
bash system/adaptive-floor/apply.sh rollback
```

还原到旧的 `perf-tune.rc`（开机默认 312 MHz、属组 system）并把当前下限写回 312000，保留桌面 0.15。
脚本先用当前文件哈希与目标哈希做双向校验，失败即中止。

## 证据

- `evidence/adaptive-20261217/`：`new.rc`、`old.rc`、`apply.sh`、`boot-settled.txt`、`reboot-play1.log`、`reboot-cycle.log`、`install.log`、`after-reboot.txt`。
- `evidence/desktop-audio-20261213/`、`evidence/ncrust-isolation-20261213/`：前序对照。
