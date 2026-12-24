# AgentMeter 0.15.1

2026 年 12 月 24 日。

本版是 0.15.0 的补丁版本：解决年终总结入口不可见的问题，并把 3D 页面升级为全屏逐页翻页，另加竖版分享卡导出。

## 页内入口卡片

- 面板「账户额度」页与「消耗」页顶部新增 `YearSummaryEntryCard` 入口卡片，点击直接打开 2026 年终总结独立窗口，不再只能从右上角 `⋯` 菜单进入。
- 原 `⋯` 菜单中的「2026 年终总结…」保留不变。
- 卡片仅在 2026-01-01 00:00 至 2027-02-01 00:00（北京时间）之间显示，之后自动隐藏（入口与窗口可用期到 2027-01-31）。
- 卡片适配 7 套主题与明暗色。

## 全屏逐页翻页

- `year-summary/` 页面由长滚动改为 9 页一屏一页：封面、总量与结构、月度 3D 柱图与峰值卡、日历热力图、应用 3D 领奖台、模型榜、奖章墙、卡牌收藏、分享卡与口径页脚。
- 底部固定导航显示页码 `01 / 09`、圆点跳转与上一页 / 下一页按钮。
- 支持键盘方向键、PageUp / PageDown、空格、Home / End，以及 Scroll-snap 滚轮与触控板 / 触屏滑动。
- 翻页进入该页时触发该页动画，离开时停止；`prefers-reduced-motion` 或 WebGL2 不可用时仍降级展示。
- 四个 Swift 内联标记保持不变，单文件导出与离线打开继续可用。

## 竖版分享卡

- 第 9 页用 Canvas 实时绘制 1080×1920（9:16）深空霓虹风格年度分享卡：2026 主视觉、四个核心数字、Top 应用、Top 模型、最卷一天 / 最佳月份 / 最长连续、年度奖章与卡牌数、数据截至与口径；页面内缩放预览。
- 点击「保存竖版分享卡 PNG」：普通浏览器直接下载 `AgentMeter-2026年度分享卡.png`；macOS App 的 WKWebView 通过 `window.webkit.messageHandlers.yearSummary.postMessage({type:"saveShareCard", fileName, pngBase64})` 原生桥，由 `YearSummaryShareCard` 解析并清洗文件名、校验 PNG 后弹出保存面板写盘。

## 数据口径

- 与 0.15.0 一致：按 `Asia/Shanghai` 自然年汇总本机快照、恢复归档与已同步设备；费用按本机价格表谷时基价估算，未计价模型列出并标明费用为下界，不是平台账单。完整口径见 [0.15.0 版本说明](release-v0.15.0.md)。

## 验证

Python 离线回归 1229 项（跳过 1 项）、Swift 205 项、桌宠 Node 28 项与内置形象包校验全部通过。

## 升级与限制

- 本轮只更新 Sparkle 更新源 `https://update.joycine.xyz/agentmeter/appcast.xml`，不发布 GitHub Release；GitHub Releases 最新仍为 0.14.0。差分基线为 0.14.0 与 0.15.0。
- 仅提供 macOS 版；Windows 托盘版未包含本次年终总结。`sample.json` 是开发样例，不随应用打包。
- 费用是按本机价格表谷时基价计算的估算值，不是任何平台的真实账单，也不拆分峰谷时段。
- WebGL2 不可用或开启「减少动态效果」时页面降级展示，功能可用但不再有 3D 动画。

分发文件为 `AgentMeter-0.15.1-macos-arm64.dmg`。App 与 DMG 使用 Developer ID Application 签名（Team WTTNX5S72B），并提交 Apple 公证、装订票据。见[安装说明](INSTALL.md)。
