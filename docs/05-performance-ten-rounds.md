# 小米平板1 性能第二阶段续测：十轮记录

日期：2026-12-13（Asia/Shanghai）。设备 mocha / <serial>。执行用户授权的连续十轮，目标是性能与省电平衡，不以刷机次数作为进度。

## 结论

十轮均已执行。候选运行时参数未证明收益，复核后已恢复全部六项原值并逐项回读。没有刷写 system、boot，没有解锁 BL、超频或修改热保护，也没有改开机启动文件。上一轮 animator_duration_scale=0 的对照设置保留，不属于本轮新增。

“Phase2 未完成”主要来自工程 README 陈旧：历史 Phase2 的四包停用与 A/B/A 已执行，后续还有镜像精简、memguard 和调优交付；这些历史动作不代表新的性能目标已经全部达成。README 已修正状态与设备名称，原件保留。

## 十轮结果

| 轮次 | 内容 | 实测/产物 |
|---|---|---|
| 1 | 备份与设备检查 | 保存六项原值、perf-tune.rc、boot_id 与 system_server PID；电量24%，USB供电 |
| 2 | 原配置15秒空闲采样 | CPU0 高频驻留占比0.8615%（频率≥1.734GHz） |
| 3 | 原配置设置应用启动5次 | 306、244、278、281、265ms；中位数278ms |
| 4 | 候选参数与15秒空闲采样 | 高频驻留占比1.1944%，没有改善 |
| 5 | 候选设置应用启动5次 | 259、287、278、277、298ms；中位数278ms |
| 6 | 恢复原配置再测5次 | 271、295、267、245、267ms；中位数267ms |
| 7 | 初步选择与随后复核 | 原配置合并中位数269ms；候选278ms约慢3.3%，在短测波动范围内；最终不采纳 |
| 8 | 媒体与内存快照 | 未检测到正在播放音乐，不能验收爆裂声；zram约768MiB，SwapFree=SwapTotal |
| 9 | 五轮熄屏/唤醒 | 五次均 Display OFF→Awake，boot_id及system_server未变化 |
| 10 | 配置和恢复资料 | 生成应用候选与回滚脚本，保存显示/DropBox快照；最终复核后六项回读与原配置完全一致 |

启动测试使用 force-stop 后 am start -W 的 TotalTime；这是进程冷启动，不是清空文件缓存的存储冷启动，也不等同于触控响应、帧时间或真实用户端到端耗时。每组仅5次，未做统计显著性验证。

第7/10轮 JSON 保存的是当时临时保留候选的历史状态；最终决策以 results.json 的 review 字段和 final_readback 为准，不覆盖历史证据。

## 参数差异与最终状态

| 参数 | 原值/最终值 | 试验值 |
|---|---|---|
| go_hispeed_load | 70 | 70 |
| above_hispeed_delay | 20000 | 20000 |
| min_sample_time | 40000 | 20000 |
| input_cfboost boost_freq | 1734000 | 1530000 |
| input_cfboost boost_time | 200 | 120 |
| input_cfboost boost_cpus | 2 | 2 |

频率单位kHz；interactive时间节点单位微秒，boost_time单位毫秒。未改CPU/GPU上下限。现有CPU最低频率已是204MHz，不是旧文档中的1.4GHz最低频率，不能重复把“降低最低频率”算作新成果。

## 验收边界

- 空闲采样仅15秒、只看CPU0频率驻留，并非全SoC功耗；USB充电中的瞬时电流不能证明续航收益。
- 五轮短熄屏每次3秒、接USB；不构成LP0深睡或过夜稳定性证明，睡死问题仍待过夜观察。
- 本次未播放音乐，NCRust偶发爆裂声仍未解决/验收。
- 内存快照 SwapTotal/SwapFree 均为786428kB，不能据此主张增大zram有收益。
- 没有证据支持此时为“性能”解锁、刷boot或超频；用户授权保留，但不是必须执行的动作。

## 证据与恢复

原始目录：`evidence/ten-rounds-20261213/`。

包含 run.py、results.json、original.json、perf-tune-original.rc、audio-1.txt、audio-2.txt、media-before.txt、display-after.txt、dropbox-after.txt。run.py 会重新运行全部实验并可能临时保留候选，不作为默认启动项。

恢复原配置：`evidence/ten-rounds-20261213/rollback.sh`。本次已执行并回读六项成功。apply-balanced.sh 仅保留为未采纳候选的复现资料，不建议默认启用。

## 下一轮优先项（未执行）

1. 固定亮度、同一页面和相同网络，采集Launcher的新鲜帧时间、触控操作和内存压力，先定位实际卡顿而不是继续盲调CPU。
2. 在可控播放素材下复现NCRust爆裂声，对照音频underrun及系统日志；不能仅靠静态快照判定。
3. 脱离USB进行足够时长的待机/使用对照并核对LP0计数；过夜验证现有动画对照，得到真实耗电与唤醒数据后再决定内核策略。
