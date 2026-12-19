# LP0 睡死修复（内核补丁 + boot 重打包）

- `0001-mach-tegra-reset-move-save-buffer-out-of-ro-text.patch`：内核 `arch/arm/mach-tegra/reset.c` 补丁。把 `tegra_cpu_reset_handler_save/restore` 的暂存区从 `.text.head`（启动后被 `CONFIG_DEBUG_RODATA=y` 写保护）移到可写 `.bss` 数组 `tegra_cpu_reset_handler_saved`。从根源消除 LP0 入口的写保护 data abort。
- `repack_boot.py`：NVIDIA 变体 `ANDROID!` boot 镜像（page_size 2048）重打包工具。保留原 header / ramdisk / second / 尾部，替换 zImage 与 dtb，重算 size。用原 zImage + dtb 回灌可得到相同 SHA-256（见 [docs/03](../../docs/03-lp0-sleep-fix.md)）。

## 背景与验证

完整根因链、编译参数（`tegra12_android_defconfig`、gcc 4.9.3、`CONFIG_DEBUG_RODATA=y`）、刷入回读与 LP0 进出记录见 [docs/03](../../docs/03-lp0-sleep-fix.md) 与 `evidence/sleep-fix/`。

```bash
python3 repack_boot.py --orig boot-LNX-orig.img \
    --kernel out/zImage --dtb out/tegra124-mocha.dtb --out boot-patched.img
```

刷写目标为 LNX 分区（`mmcblk0p22`，20 MiB）。**先完整备份 boot，并确认已准备 TWRP/fastboot 恢复路径**；bootheader 中的 `lp0_vec` 等由 bootloader 追加，不要删除。`CONFIG_DEBUG_RODATA` 必须开启，否则写保护不生效会让测试“假性通过”。
