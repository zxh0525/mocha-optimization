# system.img 精简与编辑工具

制作 CLEAN 刷机包时使用，依赖 `debugfs`、`sdat2img`（Android sparse image → raw ext4）等工具，不需要 root 挂载。

- `sdat2img.py` — 把 `system.new.dat` + `system.transfer.list` 转回 ext4 镜像。
- `romedit.py IMG` — 用 `debugfs` 递归删除/替换文件。
- `apply-clean.py` — 本项目的 CLEAN 镜像改动：递归删除 + 按精确 mode/uid/gid/SELinux 注入文件；用法见文件头注释（默认操作 `work/system.img`，沿用原工程目录结构）。

删除/注入清单与原因见 [docs/17](../../docs/17-rom-clean.md)；注入文件在 `system/inject/`。ROM 镜像本身（约 4.5 GB）不随仓库分发，请使用 /e/OS 官方/来源一致的 mocha 包自行构建。
