# 16 GB 重分区（破坏性）

`repartition-16gb-reviewed.sh` 是经审查的 16 GB 重分区脚本：显式扇区边界、`sgdisk --pretend` 干跑比对、写盘前备份 GPT、保留 p1–p25、只改 p26–p29、GPT 改为标准 128 条目、写后重启 Recovery 复核。

**会清空 APP / AP1 / CAC / UDA 四个分区的内容（即 /system 与 /data）。** 刷前先完整备份，确认设备是 16 GB mocha（`/sys/block/mmcblk0/size == 30777344`）、已解锁并进入相应 TWRP 环境。

```bash
./repartition-16gb-reviewed.sh --dry-run   # 只读检查与干跑
./repartition-16gb-reviewed.sh             # 实际写盘（需自行确认）
```

结果、分区表与校验见 [docs/04](../../docs/04-android11-upgrade.md)。
