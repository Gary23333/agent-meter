# AgentMeter 0.15.0

2026 年 12 月 23 日。

## 2026 年终总结

- 面板设置菜单新增「2026 年终总结…」，打开独立窗口展示本机全年用量、费用与收集成绩。窗口顶部提供「重新读取」与「导出 HTML…」。
- 后端新增只读接口 `GET /v1/year-summary?year=2026`（年份超出 2000–2100 返回 400），由 `agent_meter/year_summary.py` 的 `compute_year_summary` 按 Asia/Shanghai 自然年汇总。
- 页面为深空霓虹风格的 3D 呈现：WebGL 星空与能量球、「2026」立体主视觉与滚动计数；Token 构成与费用；12 个月 3D 柱图（可悬停）；全年日历热力图与峰值卡（最卷一天、最贵一天、最佳月份、最长连续、日均）；应用 3D 领奖台排行、模型榜；3D 旋转奖章墙与卡牌稀有度（图鉴进度、最近掉落）。
- 页面完全离线、无外链，WebGL2 不可用或系统开启「减少动态效果」时自动降级为静态展示。

## 数据口径

- 统计范围包含本机快照 `daily_models`（缺失时回退 `daily_buckets`，跳过 `codexbar:` 来源）、恢复归档 `usage_archive.restored_sections`，以及已同步设备的 `sync_usage.remote_token_rows`，汇总为 totals / daily / monthly / by_app / by_model / peaks / collection / notes。
- 费用按本机价格表的谷时基价估算，口径标记为 `basis=daily_rollup_base_price_no_peak_split`，未分峰谷；未匹配价格表的模型会列在 `notes.unpriced_models`，并标记 `cost_is_lower_bound`，表示费用为下界。
- 奖章与卡牌统计 2026 年的掉落、稀有度分布与图鉴进度；只读取本机已有数据，不上传任何新的遥测。

## 导出与打包

- 「导出 HTML…」生成单文件 HTML，内联页面数据与 three.js；数据 JSON 转义 `</script>`、U+2028 等字符，导出文件可离线打开。
- 3D 页面源在仓库根 `year-summary/`（`index.html`、`style.css`、`app.js`、`vendor/three.global.js`、开发样例 `sample.json`）。`build-app.sh` 将模板拷入 `Contents/Resources/YearSummary`，不含 `sample.json`。
- `vendor/three.global.js` 由 `pets/runtime/vendor/three.pet.min.js` 机械转换而来，沿用 MIT 声明。

## 自动隐藏规则

- 入口与窗口自本版起可用到 2027-01-31；北京时间 2027-02-01 00:00 起该入口与窗口自动隐藏，页面与后端代码保留，便于日后复用。

## 验证

Python 离线回归 1229 项（跳过 1 项）、Swift 203 项、桌宠 Node 28 项与内置形象包校验全部通过。新增 `tests/test_year_summary.py` 覆盖年终汇总口径与接口校验。

## 升级与限制

- 本轮只更新 Sparkle 更新源 `https://update.joycine.xyz/agentmeter/appcast.xml`，不发布 GitHub Release；GitHub Releases 最新仍为 0.14.0。差分基线为 0.13.9 与 0.14.0。
- 仅提供 macOS 版；Windows 托盘版未包含本次年终总结。`sample.json` 是开发样例，不随应用打包。
- 费用是按本机价格表谷时基价计算的估算值，不是任何平台的真实账单，也不拆分峰谷时段。
- WebGL2 不可用或开启「减少动态效果」时页面降级展示，功能可用但不再有 3D 动画。

分发文件为 `AgentMeter-0.15.0-macos-arm64.dmg`。App 与 DMG 使用 Developer ID Application 签名（Team WTTNX5S72B），并提交 Apple 公证、装订票据。见[安装说明](INSTALL.md)。
