# AgentMeter 0.16.0

2026 年 12 月 24 日。

本版是功能版本：新增「积分对应」标签页（原生积分与 Token 等效关系，按「积分 / 百万 Token」分项展示），并对 2026 年终总结页面与独立窗口做了视觉与交互 v2 升级。

## 积分对应 Tab（原生积分 ↔ Token）

- 面板顶部胶囊栏在「消耗」之后新增 **「积分对应」** Tab（`Tab.credits`，rawValue `"credits"`），顺序为 `账户额度 · 应用 · 进程 · 重置预测 · 消耗 · 积分对应 · 桌宠 · 收集`；`PillTabs` 横向内边距微调为 5，8 个胶囊在 420px 宽面板内完整显示。桌宠动作跳转白名单 `PetAction.tabs` 已同步。
- **纯本地、纯积分口径**：只读 WorkBuddy 本地会话日志 `~/.workbuddy/projects/**/*.jsonl` 顶层 `providerData.rawUsage` 与 `type == "credit-usage"` 计数记录，不读对话正文与密钥、不联网、不触发全量采集；**不做任何人民币/美元金额换算**（`currency_conversion: false`），不同平台积分不相加。
- **四类账目严格分离**：
  - 实扣 `credit > 0`：进入付费实测均价与分项拟合；
  - `credit == 0`：免费/限免真实产出 Token，显示「0 积分免费产出」，积分/百万 Token 与 Token/积分均为无定义（`null`，不是 0），只进入同 SKU 摊薄分子；
  - `credit` 缺失（`null`，如 `custom-local:` 自带 Key）：归为 `unknown_credit`，不当作 0 积分，也不混入摊薄；
  - `credit-usage`（团队协作子成员 `team_member`、语音转写等生成工具）：本地无对应模型 Token，单独放在 `aux` 卡中，不分摊到任何模型头上。
- **主口径：积分 / 百万 Token（区分新输入、缓存读、输出）**：
  - **分项单价**只来自通过账单 0.01 积分 `ROUND_HALF_UP` 舍入验证的线性拟合系数（`formula.active.credit_per_1m`、各时间段 `segments[].fit.credit_per_1m`、以及月度 `fit_reliable == true` 时的 `fit_credit_per_1m`），**绝不用总积分硬除某一类 Token 造假单价**；`fit_reliable == false` 时后端直接令 `fit_credit_per_1m = null`。
  - **综合均价**（`credit_per_1m_overall`）为 `实扣积分 × 100 万 ÷ 同批付费总 Token`，按实际 Token 构成加权，任何付费形态（含峰谷波动）都严格成立。
  - **含免费摊薄均价**（`blended_credit_per_1m_overall`）同时给出，界面写明「每百万省积分 xx%」；模型卡按本 SKU 本周期免费量摊薄，逐月行按当月免费量摊薄。
- **四类模型卡片**：
  - `linear`（线性稳定）：三列分项单价表（新输入 / 缓存读 / 输出大字积分单价 + 纯买 Token/积分小字），附「缓存读占比高使综合均价低」解释；
  - `segmented`（分段变价）：展示最近吻合区间单价与琥珀色区间提示，展开三列对齐的时间分段单价表，直接对比切档前后；
  - `approximate`（波动多档）：大号实测综合均价 + 逐请求 P25 / 中位 P50 / P75 积分/百万 Token 波动区间条 + 三类百万 Token 消耗占比，明确说明不硬拆假分项单价；
  - `insufficient` / `free` / `unknown_credit`：按样本与积分字段如实降级展示。
- 顶部支持四周期切换（今日 / 近7天 / 近30天 / 全部）、全部/付费/免费其他筛选与模型搜索，底部有 `aux` 扣费卡、其他积分工具不换算原因卡与 7 条可折叠口径说明。

## 本机等效关系实测结论（详见研究文档）

- 等效关系确实随时间变化，存在三种机制（完整数据与推导见 [WorkBuddy 积分等效实测研究](research/workbuddy-credit-token-equivalence-2026-12-24.md)）：
  - **切档真变价**：`hy4std` 新输入单价从 **142.86** 升至 **175.72** 积分/百万 Token（纯买新输入 7,000 → 5,691 Token/积分）；观测段为 `11/04–11/05` 与 `12/10–12/11`，月度综合均价 9.23 → 17.14 积分/百万 Token。
  - **峰谷与多档叠加**：`deepseek-v4.1-flash` 月度综合均价 9–12 月为 **0.864 → 0.713 → 2.30 → 3.39 积分/百万 Token**，12 月每百万 Token 均价较 9 月上涨约 292%；峰时实测窗口为 09–12、14–17。
  - **免费占比变化**：`hy4-preview` 8 月全免费 → 9 月约 48.0% 免费 → 10 月全免费；其付费分项单价为 142.86 / 5.71 / 285.70 积分/百万 Token，因缓存读占付费 Token 约 96.3%，付费综合均价为 11.28，含全周期免费摊薄后为 3.99 积分/百万 Token。
- 与 `workbuddy.db` 的 `session_usage.credit_json` 交叉核对：206 个条目对平 199 个，剩余少量会话存在远端/云端额外扣费未落本地逐响应明细；`quota` 字段为模型专属额度池状态而非单价倍率。

## 2026 年终总结视觉 v2 与原生窗口外壳

- **后端投影**：`year_summary.py` 新增跨应用合并的 `by_model_name`（最多 200 条）、`model_ranking_summary` 与各模型榜 `unpriced_tokens`；旧 `by_model` Top 15 与四个 Swift 内联标记保持不变，单文件导出与离线打开继续可用。
- **页面 v2 升级**（`year-summary/`）：
  - 封面称号丝带与三张可点高光卡；结构页 SVG 环图、均衡/真实占比切换与悬停联动；
  - 月度 3D 柱相机自适应取景、选中柱单浮标胶囊与月份点击详情；日历热力图支持 Token / 费用 / 请求 / 生图切换与峰值白圈标记；
  - 应用页排序、展开与详情弹层；跨应用全量模型榜（搜索不丢焦点、行内展开来源应用、列表内滚轮不翻页）；
  - 奖章轻柔摆动 + 点击翻面 + 默认精选 15 与等级筛选；卡牌镭射稀有度砖；
  - 分享卡 4 套主题（深空霓虹 / 极光冰川 / 曜石流金 / 幻紫星尘）+「隐藏费用金额（纯 Token）」开关（第四格改缓存命中率）+ 复制图片/复制摘要 + 章节目录浮层（`G` 键或底部目录按钮，Esc 关闭）；
  - 全部 9 页在 880×606、1080×786、1280×800、1440×880 尺寸下不溢出、不压页脚，并保留 `prefers-reduced-motion` 与 WebGL2 不可用降级。
- **原生窗口外壳**：`YearSummaryWindow` 改为 `.fullSizeContentView` 隐藏标题栏深空一体暗色窗口（默认 1180×880，`minSize` 880×660），左留交通灯区域；`YearSummaryView` 固定深色顶栏，提供全屏（⌃⌘F）、重新读取（⌘R）与导出 HTML（⌘E）胶囊按钮，`WKWebView` 防白闪。

## 新接口与数据红线

- `GET /v1/credit-tokens`：Bearer 鉴权、禁 query（否则 400 `unsupported_query`）、只读投影绝不触发采集；内存缓存 TTL 与文件缓存受采集 `generation` 与来源开关/省资源模式约束，关闭 `workbuddy` 时返回 `disabled` 且不读文件。契约见 [后端 API 文档](backend-api.md)。
- Qoder 本机积分账本此前已按提交 `ab03432` 主动剔除且本地 Token 字段清零，本功能**不重新采集 Qoder 本地积分**，仅在 `other_tools` 说明原因。未改动的用户账本不做清理，升级不影响历史归档与 Keychain 授权（沿用 Developer ID 同一 Team `WTTNX5S72B` 签名）。

## 验证

- Python 离线回归 **1,243 项 OK（1 项跳过）**，并额外在打包后端所用的 Python 3.9.6 下验证 `credit_tokens` 与 `year_summary` 运行通过；本机真实账本独立复核 `agent_meter verify --local-only` **3,470 项通过、0 失败、0 不确定**。
- Swift `swift test` **211 项全过**（含新增 `CreditTokensTests` 6 项，覆盖积分/百万 Token 解析、格式化、免费摊薄省钱比例与均价涨跌徽章方向、无货币键/符号断言）；桌宠 Node 测试与内置形象包校验通过（见下方发布记录）。
- 年终总结网页经 Playwright 验收：47/47 交互通过、63 次渲染 0 几何违规、离线单文件 0 外链 0 报错、WK 保存桥契约正常。
- 「积分对应」Tab 在极光浅色、极光深色与霓虹暗色主题下渲染并人工核对截图，三列价格表、分段表与逐月行无截断；预览告警为空。
- 独立 `18769` 端口真实账本接口验证后已关闭，不影响 `8769` 已安装 App。

## 升级与限制

- 本轮只更新 Sparkle 更新源 `https://update.joycine.xyz/agentmeter/appcast.xml`，不发布 GitHub Release；GitHub Releases 最新仍为 0.14.0。
- 差分基线为 **0.14.0、0.15.0 与 0.15.1**（使用对应正式 ZIP 作为基线，逐份回贴并逐文件比对签名与内容）。分发安装文件为 `AgentMeter-0.16.0-macos-arm64.dmg`（仅 arm64），App 与 DMG 均使用 Developer ID Application（Team `WTTNX5S72B`）签名并提交 Apple 公证、装订票据。
- 仅提供 macOS 版；Windows 托盘版未包含积分对应与本轮年终总结升级。年终总结的费用仍为本机价格表谷时基价估算值而非平台账单（积分对应页则完全不涉及费用估算）。
- 本地逐响应明细不一定覆盖远端子代理或云端工具的全部扣费；免费与自带 Key Token 不进入付费单价。

## 发布结果记录（2026-12-24）

- App 的 Apple 公证 Submission ID `b385615c-8e3d-410a-a566-acdbf70418cc` 状态 `Accepted`，App 与 DMG 均已 `stapler staple` + `validate`，`spctl` 评估为 `Notarized Developer ID`（Team `WTTNX5S72B`）。DMG SHA-256：`d8d4a199e5567363a48435eb9fb9d8271219f843512088523e0e01ba335e0b8b`。
- 已通过 `scripts/deploy-update.sh` 原子发布至 `https://update.joycine.xyz/agentmeter/`，并用 `update_release.py verify-published --appcast` 从公网回下载以下 5 个地址与本地候选逐字节比对通过：
  - `appcast.xml`（Sparkle 嵌入签名验证通过，SHA-256 `c80ec6fa5da36b9ce8a5dcd80d23353723072055f2cedbec7034354938f79ca0`，`Cache-Control: no-store`）
  - `AgentMeter-0.16.0.zip`（完整包约 11 MB）
  - `AgentMeter-0.16.0-from-0.14.0.delta`（约 4.5 MB）
  - `AgentMeter-0.16.0-from-0.15.0.delta`（约 1.5 MB）
  - `AgentMeter-0.16.0-from-0.15.1.delta`（约 1.4 MB）
- 每份差分在本地均已通过 Sparkle `BinaryDelta apply` 回贴到对应官方历史 ZIP 提取的 App，逐文件内容、权限、软链接与代码签名比对一致，且冻结后端通过 `smoke-release.py` 与 `/v1/credit-tokens`、`/v1/year-summary?year=2026` 冒烟验证。为避免自动重启用户正在运行的旧版 App，客户端 GUI「检查更新」由用户在菜单中手动确认执行。

