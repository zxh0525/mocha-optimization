# mocha-dashboard · 局域网中控页原型

小米平板 1 的纯静态网页中控原型：原生 HTML + CSS + JavaScript，无构建、无后端、无外部依赖。在平板 Firefox 68 上实测过显示与基本交互；后续桌面体验以原生 Launcher 为主。

## 运行

```bash
python3 -m http.server 8765
# 平板与电脑同一局域网，Firefox 打开 http://<电脑局域网 IP>:8765/
```

## 功能与现状

- 顶栏：时间、日期、网络状态、电量（浏览器 API 不可用时显示「电量不可读」）、Agent 状态（未接入）。
- 日程与待办：添加、勾选、删除；数据保存在浏览器 `localStorage`（key `mocha-dashboard-tasks-v1`），刷新后保留，不跨设备同步。
- 本地指令：`添加待办 喝水`、`查看待办`、`现在几点`；没有接入大模型。
- 开发与服务器面板、媒体面板、Little Home 入口；日历、服务器监控与 Agent 均标注为未接入。
- 响应式：横屏双列、竖屏单列；触控目标高度 ≥ 48 CSS px，高对比配色；支持深色主题切换（见 `app.js`）。
- 「Little Home」链接指向作者自部署的 Tailscale 站点，fork 时改 `index.html` 中的地址。

## 文件

- `index.html` — 结构与文案
- `style.css` — 布局与主题
- `app.js` — 时钟、待办、视图切换、本地指令

## 验证记录

真机 Firefox：页面显示、添加/勾选待办、助手查看待办、刷新后完成状态保留、刷新按钮、旧版适配等均已实测；详见 [docs/01](../docs/01-overview.md)。新版布局在平板横竖屏下验证过 Dock 与「现在几点」指令。

## License

MIT（与仓库一致）。
