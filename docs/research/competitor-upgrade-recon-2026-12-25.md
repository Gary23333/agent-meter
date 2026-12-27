# AgentMeter 竞品对标与可参考升级研究报告（2026-12-25）

> 研究性质：只读调研与方案设计。本轮**未修改任何业务代码、未改动 `VERSION`（保持 `0.16.0`）、未打包、未提交 git、未重启本机正在运行的 0.15.1 客户端**。
> 数据边界：延续项目既有红线——本地优先、零遥测、不架中间人代理抓包、不读取/上传对话正文与密钥、不改写第三方登录凭证、不代批工具权限。

## 1. 结论摘要（TL;DR）

1. **我们的护城河在竞品里几乎找不到第二家**：国产工具链深度（WorkBuddy、Qoder、ZCode、Trae、Kimi、MiniMax、StepFun、DevEco、MiMo、dsh 等）、E2E 加密的跨设备同步与高水位历史归档（`usage_archive.py` + `sync_*`）、桌宠收集册与可导出 3D 年终总结，再加上 0.16.0 刚上线的**原生积分 ↔ Token 分桶换算（不碰汇率）**。纯 Token 记账赛道（ccusage、Tokscale、CodeBurn）已经极度拥挤，正面卷「支持了多少家 Token 日志」性价比不高。
2. **最值得补的四个短板都有现成数据、不用碰第三方配置**：
   - **项目归因覆盖率太低**：E2 项目归因实测只有 **27.5%**（10.82B / 39.42B Token）被归因，72.5% 落入 `unattributed`（见 `docs/e-group-features-2026-11-08.md`）。但本机实读 `~/.claude/projects/**/*.jsonl`（279 个文件）**顶层自带精确的 `cwd` 与 `gitBranch`**，`~/.codex/sessions/**/*.jsonl` 的 `session_meta` / `turn_context` **自带真实 `cwd`**——只要读字段（绝不解码目录 slug），Claude 和 Codex 两大主力立刻可归因，还能顺手做 CodeBurn 式的「按 git 分支拆账」。
   - **只有「账户额度」，缺「会话内上下文与缓存健康」**：Codex 本地 `token_count` 事件**同级自带 `rate_limits` 快照和 `model_context_window`**（无需联网）；Claude Code 官方 `statusLine` stdin 直接下发 `context_window`、`rate_limits` 以及 v2.1.251+ 的 **`prompt_cache`（缓存是否 warm、`expires_at`、`hit_ratio`、`miss_causes`、`recache_tokens_if_cold`）**。这是连 CodexBar / ccusage 都还没吃透的差异化信息金矿。
   - **提醒时机偏「余额不足」，缺三类高价值提醒**：① 重置前「不用就浪费」提醒 + 月度日均目标（CodexBar 已验证高口碑）；② 凭证失效精准通知（严格分类认证错误、同一 episode 只报一次、恢复自动撤回）与厂商故障角标；③「轮到你了」（Agent 跑完或等你输入，区别于额度告警）。后两者要注意 macOS 专注模式、短任务静默窗口与防刷屏合并。
   - **外部接口太重**：现在 CLI 只有 `collect / serve / verify`，外部脚本或 Agent 想查一下剩余额度只能读快照或起服务。应该补一个**毫秒级只读缓存投影的 `quota` / `guard` 命令 + 本地只读 MCP**，让 tmux/SketchyBar 和正在干活的 Agent 自己查剩余额度、自查本轮花费。
3. **关于「积分 ↔ Token」的重要补充（回应上一轮的结论边界）**：
   - **就这台 Mac 当前真实存在的数据而言，结论不变：只有 WorkBuddy 能直接算**。本机没有 `~/.copilot`（未安装/未运行过 Copilot CLI），也没有 VS Code Copilot 本地用量库；Claude JSONL 的 `message.usage` 里虽然有 `fallback_credit` 键，但全量扫描 41,473 条含该键的记录**全部是 `null`**（预留未下发字段，不能当积分用）。
   - **但放到市面的官方日志格式上看，WorkBuddy 并不是唯一「格式上严格成对记录积分 + Token」的工具**：GitHub Copilot CLI 的本地 `events.jsonl` 每次模型调用同时记录 Token 四元组与官方实扣积分 `copilotUsage.totalNanoAiu`（`1 AIU = 1 GitHub AI Credit = $0.01`，**积分数 = `totalNanoAiu ÷ 1e9`**，见 [ccusage Copilot 指南](https://ccusage.com/guide/copilot/)）。
   - **行业正在全面转向积分制**：GitHub 官方宣布 **2026-06-01 起所有 Copilot 套餐从 premium requests 全面切换为 GitHub AI Credits**（1 credit = $0.01，按 input/output/cached token × 模型刊例价扣，代码补全不占积分，用完不再静默降级到便宜模型，见 [GitHub 官方博客](https://blog.github.com/news-insights/company-news/github-copilot-is-moving-to-usage-based-billing/)）。Cursor 双池、Kiro（monthly + bonus credits）、Warp（monthly + add-on）、StepFun（`stepPlanCredits`）也都是积分池形态——**我们 0.16.0 做的「积分对应」方向踩中了计费迁移主线**。

## 2. 市面对标格局与我们的位置

| 工具 | 定位与覆盖 | 最值得借鉴的机制 | 代价 / 红线边界 | 来源 |
| --- | --- | --- | --- | --- |
| **CodexBar**（steipete） | 免费 MIT、macOS 14+ 菜单栏额度标杆；官网称 120 providers（v0.80 时 108，2026-12 已迭代到 0.86） | 厂商故障角标叠加到菜单栏图标；Merge Icons + Overview；Adaptive refresh；WidgetKit 小组件；重置前防浪费提醒 + 撒花；月度 daily target；阈值告警去抖与切号清基线；分层积分 lane（Kiro monthly/bonus、Warp monthly/add-on）；DeepSeek 无分母只显余额不画进度条；凭证过期精准通知；CLI `cost --group-by project\|session`、`guard`、`serve` 催生 Stream Deck / 手机推送 / ESP32 小屏生态 | 它的额度抓取部分走网页登录/OAuth 探针（我们已有自己的 `web_sources.py` 与各 provider 模块，不照搬其凭证读取）；凭证过期通知**默认关闭**、严格分类值得原样借鉴 | [GitHub](https://github.com/steipete/CodexBar)、[官网](https://codexbar.app/)、[凭证通知文档](https://github.com/steipete/CodexBar/blob/main/docs/credential-notifications.md)、[PR #433](https://github.com/steipete/CodexBar/pull/433)、[Releases](https://github.com/steipete/CodexBar/releases) |
| **OpenUsage**（robinebers） | 免费开源菜单栏用量聚合 | 菜单栏按「最快用完的排最前」动态排序；插件式 provider；开放本地 HTTP API `http://127.0.0.1:6736/v1/usage` 与 `/v1/limits` 供外部工具直接消费 | 它的本地 HTTP 无鉴权是为了方便接入；我们已有 Bearer + Host 校验，开放只读投影时**保留鉴权**更安全。UI 框架资料说法不一，不依赖此点 | [GitHub](https://github.com/robinebers/openusage)、[官网](https://openusage.ai/) |
| **ccusage** | 约 19k stars，本地 agent CLI Token 记账事实标准，18 个数据源 | `blocks --active` 5 小时滚动窗口烧速（Tokens/min、Cost/hour、预计窗口总成本、限额状态 OK/WARNING/EXCEEDS）；`statusline`；`--json` `--offline`；**MCP server** 暴露 daily/monthly/session/blocks；**Copilot CLI 适配**（读 `events.jsonl` 的 `totalNanoAiu`） | 纯 Token/费用口径，无账户配额、无跨设备同步；它的离线模式与只读 MCP 设计可直接吸收 | [GitHub](https://github.com/ccusage/ccusage)、[Blocks 指南](https://ccusage.com/guide/blocks-reports)、[Copilot 指南](https://ccusage.com/guide/copilot/) |
| **CodeBurn**（getagentseal） | 约 11.9k stars，支持 42 个工具，纯本地日志解析 | **One-shot rate（一次成功率）**与 **retry tax（重试税）**：检测 `Edit → Bash(测试) → Edit(修复)` 循环；**同任务类型模型对比（cohorts）**：同类型编辑 turn 对比 one-shot、重试率、每次编辑 P50/P90 成本、缓存命中率（排除混用多模型 turn）；**按 `gitBranch` 拆账**（跨分支会话按 turn 归属且不重复相加）；缓存命中率 <80% 提示前缀不稳；子代理折叠进父会话；MCP/skill 调用频次；VS Code 插件 | 不访问 GitHub、不调 LLM 分类、不架代理——方法论与我们完全兼容；注意 `Edit/Bash` 只判断工具名与测试结果状态，不采集代码正文或命令参数 | [GitHub](https://github.com/getagentseal/codeburn)、[官网](https://codeburn.app/) |
| **Tokscale**（junhoyeo） | Rust 核心 TUI 用量分析 | Hourly 时段分布；按 `b` 把子代理会话折叠进父会话；workspace 标 worktree（`repo ⑃ worktree`）；按机器（Machine+Model）分组 | 它把 Claude 目录 dash-slug 还原路径（可能猜错含 `-` 的真实目录名）；**我们坚持只读 JSONL 里的真实 `cwd` 字段，不解码 slug**。它的云端排行榜与数据上传不做 | [GitHub](https://github.com/junhoyeo/tokscale) |
| **AgentsView**（kenn-io） | 约 6.5k stars，本地 SQLite FTS5 索引约 60 个数据源，CLI/REST/SSE/MCP/Web/桌面 | **让 Agent 自己通过只读 MCP 查询历史与花费（"watch its spend mid-run"）**；一行 statusline 摘要（`usage statusline`） | 默认发送匿名 activity ping（可关）——**我们坚持零遥测，永不加统计回传** | [GitHub](https://github.com/kenn-io/agentsview)、[官网](https://agentsview.io/) |
| **Cost-Xray**（tigerless-labs） | 单次 API 请求级成本 X 光 | 窗口占用分解；**识别「注入了 schema 但从未调用的 MCP 工具」白占上下文**；成本归因到单次工具调用 | **用 mitmproxy 中间代理 + 自签根证书 CA + 复用 Claude Code OAuth token 调 `count_tokens`**——三条红线全踩，**绝不学它的采集方式**；「未调用 MCP」可用本地 JSONL `tool_use.name`（只取工具名）对照近似实现 | [GitHub](https://github.com/tigerless-labs/cost-xray) |
| **Vibe Island / Ping Island / Vibe Notch / Agent Island / SessionWatcher** | 刘海/灵动岛/菜单栏 Agent 状态与交互（商业与开源并存） | **"Your-turn alerts"（轮到你了提醒，Agent Island 招牌）**；终端 focus routing（iTerm2、Ghostty、Terminal.app、tmux、VS Code 跳转）；Detached Buddy 桌宠离开刘海在窗口旁冒侧边气泡（与我们 `PetRoam.swift` 方向一致）；SSH 远程会话转发 | **刘海内直接批准权限（`permissionDecision`）或自动回复提问——不做**（把用户从「知情确认」变成「习惯性盲点」，且需 hook 拦截）；只做「提醒 + 一键跳回对应终端窗口」，决定权留给用户 | [Vibe Island](https://vibeisland.app/)、[Ping Island](https://github.com/erha19/ping-island)、[Vibe Notch](https://github.com/farouqaldori/vibe-notch)、[Agent Island](https://agent-island.dev/)、[SessionWatcher](https://sessionwatcher.com/guides/sessionwatcher-vs-codexbar) |
| **peon-ping**（tonyyont） | Claude Code hooks 音效提醒 | 防打扰参数体系成熟可直接抄作业：`silent_window_seconds`（短于 N 秒完成的任务不提醒）、`focus_detect`（macOS 专注模式/DND 自动静音）、`headphones_only` / `meeting_detect`、`annoyed_threshold` + `annoyed_window_seconds`（连续触发合并防刷屏）、声音与桌面通知独立开关、一键 toggle 静音 | 它打包/引用暴雪等商业游戏角色语音（Warcraft/StarCraft 等）——**绝不打包商业版权语音**；只提供系统音与自合成 8-bit 音效，或只读引用用户本机已有的 `~/.openpeon/packs` | [GitHub](https://github.com/tonyyont/peon-ping) |

### 2.1 我们的差异化护城河（继续加固，不要丢）

- **国产 + 设计/多媒体工具链宽度**：CodexBar/ccusage 基本围绕海外编程 CLI 与少量 IDE；我们已经把 WorkBuddy、Qoder、ZCode、Trae、Kimi 桌面/网页、MiniMax、StepFun、DevEco、MiMo、dsh、即梦、MiniMax Design 等放进统一账本，且刚刚打通 WorkBuddy 原生积分与 Token 的严格对账。
- **跨设备同步 + 高水位归档 + 零知识加密**：第三方账本删日志、换机、清理 runtime 都不丢历史（`usage_archive.py` + 加密 Blob 恢复）。CodeBurn / ccusage / Tokscale 都是单机本地视角，这是我们的硬壁垒。
- **情感化与年度资产**：桌宠系统（状态机、悬浮窗、标签页舞台、收集册）和可导出离线 3D 年终总结/竖版分享卡，是工具型竞品完全没有的留存钩子。

### 2.2 我们的真实短板（按用户痛感排序）

1. **「知道花了多少，不知道花在哪个项目上」**：E2 项目归因只有 27.5% 覆盖（`docs/e-group-features-2026-11-08.md`），因为 `agent_meter/projects.py` 目前只认 ZCode/OpenCode/MiMo/DevEco 的 `session.directory` 和 dsh 的 `header.cwd`，Claude、Codex、Kimi CLI 等全部落入 `unattributed`。
2. **「知道账户还剩多少，不知道当前这轮对话还能不能撑住、缓存是不是快冷了」**：长会话上下文占用、缓存命中率与 TTL 变冷重缓存成本，目前面板完全没有。
3. **「提醒来得不是时候」**：现在 `Notifier.swift` 只有额度阈值、预算、临期、奖章等提醒；用户最烦的三件事——「额度快重置了还剩一大堆没用」、「登录态悄悄失效导致抓不到数」、「Agent 早就停在那里等我回话」——都没有覆盖。
4. **「外部脚本和 Agent 想用我们的数据太费劲」**：`agent_meter/cli.py` 的 `command` 只有 `collect / serve / verify`；`collect` 会重扫日志，放进 statusLine 或 tmux 会卡；第三方想接只能自己请求带 Bearer 的 HTTP 接口。

## 3. 积分赛道的新证据与对前一轮回答的精确补充

### 3.1 三个层次分开说，避免混淆

| 层次 | 结论 | 实证依据 |
| --- | --- | --- |
| **这台 Mac 现在能算什么** | **只有 WorkBuddy** 有现成的「实扣积分 + Token 明细」本地成对记录，能直接算积分/百万 Token | 本机 `~/.copilot` 不存在，VS Code `github.copilot*` 扩展与 globalStorage 目录均不存在；Claude `~/.claude/projects/**/*.jsonl`（279 文件）中 41,473 条 `message.usage.fallback_credit` **全为 `null`**；Qoder 本地积分账本已主动剔除且本地 Token 清零（维持现状，只放说明卡） |
| **市面工具的日志格式谁支持** | 除 WorkBuddy 外，**GitHub Copilot CLI 官方本地格式也严格成对记录实扣积分与 Token** | `~/.copilot/session-state/<session-id>/events.jsonl` 的 `session.usage_record` 里，`data.usage` 同时含 Token 字段与 `copilotUsage.totalNanoAiu`（官方实扣 Nano-AIU，÷1e9 即 AI Credits 积分数），见 [ccusage Copilot 适配指南](https://ccusage.com/guide/copilot/) |
| **账户侧能不能对账** | Copilot 提供官方 REST 账单用量接口，可核对积分池总消耗 | `GET /users/{username}/settings/billing/ai_credit/usage`，Fine-grained PAT 仅需 `"Plan"` user permissions (read)，可查过去 24 个月（仅个人自购套餐；企业/组织托管席位需走 org/enterprise 端点，见 [GitHub REST Billing 文档](https://docs.github.com/en/rest/billing/usage)） |

### 3.2 为什么这个方向值得提前布局

- **计费模式正在从「次数/席位」转向「积分 × Token 加权」**：GitHub 官方公告 2026-06-01 起 Copilot 全部套餐改用 GitHub AI Credits（[官方博客](https://blog.github.com/news-insights/company-news/github-copilot-is-moving-to-usage-based-billing/)）：1 credit = $0.01，按 input/output/cached token 分别乘模型刊例价扣积分；代码补全与 Next Edit 免费；**额度耗尽后不再静默降级到便宜模型**（要么用超额预算要么停用），用户对「我的积分到底能买多少 Token、哪个模型最吃积分」的感知会空前强烈。
- **我们的 `credit_tokens.py` 方法论可以直接泛化**：现在为 WorkBuddy 做的「新输入 / 缓存读 / 输出 三列积分单价（积分 / 百万 Token）+ 综合均价摊薄免费额度 + 变点分段拟合 + `fit_reliable` 门控 + 未知积分单列不摊薄」，本质上是一套**通用「原生积分 ↔ 分桶 Token」投影引擎**。只要输入适配层把不同工具的原始账本归一成统一的 `(request_id, ts, sku, credit_debit, fresh_input, cache_read, cache_write, output, source)` 记录，`credit_tokens.py` 的拟合、分段、免费摊薄和月度均价几乎不用改就能复用到第二个积分工具。
- **必须严守的隔离原则**：不同厂商的「1 积分」价值与定价完全不同（WorkBuddy 积分 ≠ GitHub AI Credit ≠ StepFun 积分 ≠ Kiro credit）。**跨工具绝不相加积分总量**，统一入口只能是「按工具分组的积分对应卡」，单位名写清楚（如「WorkBuddy 积分 / 百万 Token」「Copilot AI Credits / 百万 Token」），全程不做汇率或美元换算。

## 4. 升级候选全景与优先级矩阵

![升级候选优先级矩阵](assets/competitor-priority-matrix-2026-12-25.png)

下图给出「数据从哪来 → 怎么处理 → 送到哪个触点」的推荐架构，底部红条是不可逾越的护栏：

![推荐升级架构与红线护栏](assets/competitor-upgrade-architecture-2026-12-25.png)

### 4.1 十一项候选总览（编号与矩阵图圆点严格一一对应）

| # | 名称 | 参考对象 | 优先级 | 工作量 | 改第三方配置？ | 需联网？ |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 项目 / 分支归因补齐（本地现成 `cwd` / `gitBranch`） | CodeBurn（branch 归因）、Tokscale（worktree） | **P0** | M | 否 | 否 |
| 2 | 上下文占用 & 缓存冷暖监控（statusLine 只读桥 + Codex 本地快照） | Claude 官方 statusLine、ccusage statusline、Cost-Xray 窗口分解（去代理化） | **P0**（Codex 半项零配置；Claude 半项需用户确认桥接） | M–L | Codex 部分否；Claude statusLine 部分**是（可选开启）** | 否 |
| 3 | 重置前「别浪费额度」提醒 + 月度日均目标建议 | CodexBar upcoming-reset warnings、daily target | **P0** | S–M | 否 | 否（复用现有配额快照） |
| 4 | 凭证失效精准通知（默认关）+ 厂商故障角标 | CodexBar credential-notifications、incident badge | **P0** | S–M | 否 | 故障角标可选联网轮询状态页，默认随现有刷新 |
| 5 | Copilot CLI 接入（`totalNanoAiu` 积分与 Token） | ccusage Copilot 适配、GitHub AI Credits | **P1**（对 Copilot 用户为 P0） | M | 否（只读 `~/.copilot`） | 否（本地日志）；对账接口可选 |
| 6 | 一次成功率 / 重试税与模型同任务性价比对比 | CodeBurn one-shot rate、cohorts、retry tax | **P1** | M–L | 否 | 否 |
| 7 | 轻量 CLI `quota` / `guard` + 本地只读 MCP（Agent 自查） | CodexBar CLI `guard`/`serve`、ccusage MCP、AgentsView MCP、OpenUsage API | **P1** | M | 否（MCP 配置由用户自行决定要不要挂） | 否 |
| 8 | 「轮到你了」通知 + 终端跳转 + 防打扰参数 | Agent Island your-turn、peon-ping 防打扰、Vibe Island focus routing | **P1** | M | 若走 Claude hooks 需用户确认；纯日志/进程侧检测则否 | 否 |
| 9 | WidgetKit 桌面小组件（含 WorkBuddy 积分卡） | CodexBar Widgets（Usage / Burn Down / Metric） | **P2** | L（需新增 Widget Extension target、App Group 与签名公证流程调整） | 否 | 否（读 App Group 快照） |
| 10 | 分层积分池展示（月池 / bonus / add-on 分开；无分母不画假进度条） | CodexBar Kiro/Warp 分层 lane、DeepSeek 余额处理 | **P2**（可与 #1 顺手一起做） | S–M | 否 | 否 |
| 11 | macOS 26 菜单栏衬底适配与 StatusKit 图标可见性自检 | macOS 26 Liquid Glass / StatusKit 变化、CodexBar v0.80 适配 | **P2** | S–M | 否 | 否 |

## 5. 逐项落地方案（1–11）

### P0：投入小、直接命中现有短板

#### #1 项目 / 分支归因补齐（本地现成 `cwd` / `gitBranch`）

- **参考对象**：CodeBurn 的 spend-by-branch 与子代理折叠；Tokscale 的 worktree 标记。
- **我们的现状**：
  - `agent_meter/projects.py` 文档字符串明确写了「never guessed from conversation text or encoded directory names」，这是**正确原则**，但因为只接了 ZCode/OpenCode/MiMo/DevEco（`session.directory`）和 dsh（`header.cwd`），导致 Claude、Codex 两大来源全部 `unattributed`（历史实测归因率仅 27.5%）。
  - 本机只读核验：`~/.claude/projects/**/*.jsonl`（279 个文件）顶层有精确 **`cwd`** 和 **`gitBranch`**，还有 `isSidechain`、`requestId`、`message.id`、`sessionId`、`parentUuid`；`agent_meter/cli_sessions.py` 的 `_parse_claude_file`（153–179 行）目前只返回 `(key, epoch, model, fresh, output, read, write)`，没取 `cwd`/`gitBranch`，但去重逻辑（145–148、171–172 行）已经按 `requestId` 或 `message.id` 跨文件保留最新一条（已具备处理子代理共享 message ID 的基础）。
  - 本机 `~/.codex/sessions/*/*/*/*.jsonl`：`session_meta` 与 `turn_context` 都有真实 **`cwd`**，`turn_context` 每轮还带 `model`。
- **建议做法与核心口径**：
  1. 在 Claude 解析中顺带提取 `cwd`、`gitBranch`、`isSidechain`、`sessionId`（**只取这几个元数据字段，绝不读取或保存 `message.content` 文本**）。继续沿用现有 `requestId`/`message.id` 去重键，保证「同一条 assistant 响应只计一次 Token」与现有 `cli_sessions` 总量分毫不差；子代理（`isSidechain: true` 或 subagents 目录文件）若已被去重跳过则仍不重复计，未去重的归属到同一 `cwd`。
  2. 在 Codex 解析中维护「当前生效 `cwd`」：遇到 `session_meta` / `turn_context` 更新当前 `cwd`，其后出现的 `token_count` 增量归属该 `cwd`（**按增量归属，不按会话末尾 cwd 回溯整段会话**，避免一个会话中途 `cd` 导致旧账算到新项目）。
  3. `projects.py` 扩展为合并「现有 SQLite/header 账本归因」+「Claude JSONL `cwd` 归因」+「Codex JSONL `cwd` 归因」。**校验恒等式：`sum(各项目 tokens) + unattributed == 本地消耗总量`**，归因只是同一账本的重投影，绝不新增计数。
  4. 分支视图：按 `(project, gitBranch)` 拆 Token，跨分支会话的 Token 按每条记录的 `gitBranch` 拆开，**分支之和 = 该项目总量**；没有 `gitBranch` 的记录归入「未标注分支」，不猜 `main`。
  5. 隐私沿用现有规则：真实路径默认只在本机显示，分享卡/报告/导出对外提供「用户别名 + 哈希短 ID」开关，绝不把完整路径写进同步明文或分享图。
- **工作量与收益**：M（约 2–3 天含测试）。零第三方配置、纯离线、直接让项目归因覆盖率从 ~27.5% 跃升到主力工具全覆盖，是性价比最高的一项。

#### #2 上下文占用 & 缓存冷暖监控（statusLine 只读桥 + Codex 本地快照）

- **参考对象**：Claude Code 官方 [statusLine](https://code.claude.com/docs/en/statusline) 下发的实时会话状态；ccusage 的 `statusline`；Cost-Xray 的「上下文窗口占用分解」与「未调用 MCP 白占上下文」（**去掉它的 mitmproxy**）。
- **我们的现状**：只有账户级额度窗口（如 5h / 7d 配额百分比），没有「当前这一个会话的上下文窗口用了多少、缓存还剩几分钟变冷、缓存为什么 miss」。Codex 本地 `token_count` 事件的 `info` 里其实**已经自带 `last_token_usage` / `total_token_usage` / `model_context_window`，同级还带 `rate_limits` 快照**（本机只读确认），这部分**零配置、纯读本地文件**就能做！
- **建议做法分两半（先零配置，后可选桥接）**：
  - **A. Codex 会话上下文卡（零第三方配置，纯本地 JSONL）**：从最近活跃的 Codex rollout 文件读最新 `token_count`，展示：
    - 当前上下文占用 = `total_token_usage`（或 `last_token_usage` 中的总输入口径，按 Codex 字段语义核对）÷ `model_context_window`；同时展示账户 `rate_limits` 本地快照时间，标注「来自本地会话日志，可能滞后于账户实时额度」。
  - **B. Claude Code statusLine 只读桥（可选开启，默认关闭）**：
    - **数据金矿**（官方 statusLine stdin JSON 提供，**不消耗 API token、不含对话正文**，300ms 防抖）：
      - `context_window`：`total_input_tokens`、`total_output_tokens`、`context_window_size`、`used_percentage`、`current_usage`。注意 **v2.1.336 起 `used_percentage` 是相对 auto-compact 窗口的比例**，要显示占全窗口比例请自算 `total_input_tokens / context_window_size`，并兼容早期为 `null` 的情况。
      - `rate_limits`：`five_hour.{used_percentage,resets_at}`、`seven_day.*`（仅 Pro/Max/Ultra 且首次 API 响应后出现，过期窗口会被移除——**字段消失是正常语义，不要当成 0%**）。
      - `prompt_cache`（v2.1.251+）：`warm`、`ttl`（`"5m"`/`"1h"`）、`expires_at`、`hit_ratio`、`misses`、`expected_rebuilds`（compact 或清理工具结果导致的正常重建）、**`miss_causes`**（v2.1.260+：如 `tools_changed` 附 `tools_added`/`tools_removed`、`system_prompt_changed` 附 `system_char_delta`、`ttl_expired_5m`、`likely_server_side`）、**`recache_tokens_if_cold`**（缓存变冷后下一次请求要重缓存的 Token 数）。
      - `workspace.{current_dir,git_worktree}`、`model.{id,display_name}`、`session_id`、`transcript_path`、`cost.{total_cost_usd,total_lines_added,total_lines_removed}`。注意：`total_cost_usd` 是客户端刊例估算非真实账单；`total_lines_added/removed` 在 `/clear` 时清零，只能叫「会话净代码行变动」，**不能宣传成「AI 生成代码行数」**。
    - **三个杀手级展示/提醒**：
      1. **缓存倒计时胶囊**：`距缓存变冷还有 mm:ss`（`expires_at - now`）。配合官方缓存倍率算「现在续一下 vs 冷了重开」的经济账：5m 缓存写 = base input 的 **1.25x**、读 = **0.1x**（部分新模型读为 0.05x/0.025x，见 [Anthropic Prompt Caching 文档](https://platform.claude.com/docs/en/build-with-claude/prompt-caching)），**5m 缓存命中会免费续期 TTL**，1 次命中即回本（1h 写 2x 需 2 次命中回本）。当 `warm == true` 且 `recache_tokens_if_cold` 较大、剩余 TTL < 90 秒时，桌宠或面板提示「缓存快冷了，现在接着聊一句比重开省 ~X 万重缓存 Token」。
      2. **缓存 Miss 原因诊断**：把 `miss_causes` 翻译成人话——`tools_changed`（工具/MCP 列表变了，前缀失效）、`system_prompt_changed`（系统提示词改动 N 字符）、`ttl_expired_5m`（超过 TTL 没说话）、`likely_server_side`（服务端原因，非用户操作问题）。这直接解释了用户「为什么这轮突然贵了/慢了」。
      3. **上下文水位与 compact 预期**：区分「占全窗口比例」与「距 auto-compact 阈值比例」，避免用户在 60% 时误以为快满了或反过来。
    - **工程安全护栏（极其重要，官方文档明确的坑）**：
      - Claude statusLine **要求脚本必须 exit 0 并向 stdout 输出文本，否则用户状态栏直接变空白**；新触发时旧脚本未跑完会被取消。
      - 所以我们的桥接方式必须是**非阻塞旁路（fire-and-forget）**：安装器先备份用户原 `statusLine` 命令配置（存到 AgentMeter 自己的配置文件，**不覆盖用户原脚本内容**）；桥接脚本收到 stdin 后，**立刻把同一份 stdin 原样透传给用户原来的 statusLine 命令并把它 stdout 原样写回**（或用户原本没配 statusLine 时输出一行简短默认文本），同时把 stdin JSON 用「非阻塞写入本地 Unix socket / 短超时写临时文件后原子 rename」丢给后端。后端 5 秒内没消费也不影响 stdout 输出；**桥接脚本任何异常都必须兜底 exit 0**。
      - 设置页提供一键「开启 / 恢复原 statusLine」，升级/卸载 App 时不留下失效桥接。改配置必须显式经用户点击确认，绝不静默改写 `~/.claude/settings.json`。
  - **C. 未调用 MCP 白占上下文（纯本地近似，零抓包）**：统计本地 JSONL 里出现过的 `tool_use.name`（**只取工具名字符串如 `mcp__xxx__yyy`，绝不取 `tool_use.input` 参数内容**），与会话配置里声明的 MCP server 列表对照，提示「本会话注入了 N 个 MCP 工具，其中 M 个最近 50 轮从未调用」。只标「调用频次为 0」这一事实，不编造每个 schema 精确占多少 Token（没有 `count_tokens` 接口就不编精确数字，给区间或只给个数）。

#### #3 重置前「别浪费额度」提醒 + 月度日均目标建议

- **参考对象**：CodexBar 的 upcoming-reset warnings（use-it-or-lose-it）、每周重置撒花、daily target（月度剩余 ÷ 距重置天数）、阈值告警越过一次只报一次（PR #433）。
- **我们的现状**：已有 5h/7d/月度配额百分比与 `reset` 时间、重置预测（`reset_forecast.py`）、`Notifier.swift` 通知，但只从「快用完了省着点」角度提醒，没有从「快重置了别浪费」角度提醒，也没有「今天建议用多少」的目标线。
- **建议做法**：
  1. **日均目标线（纯投影，零联网）**：对已知 `remaining_fraction` 与 `resets_at` 的窗口：
     - 日均安全可用比例 = `remaining_percent ÷ 距重置天数`（月池按自然日或账单周期天数）。
     - 日均安全可用 Token / 积分：若该窗口有可靠额度总量或近期实测满窗口消耗量才估算，否则**只显示百分比目标线**，不编造 Token 总量。
     - 在额度进度条上叠加一根「按时间线性推进的应剩水位刻度」（time-expected remaining）：例如时间过了 60%，额度还剩 70%，说明用得省、有余量；时间过了 30% 额度只剩 50%，提示「消耗快于时间进度」。
  2. **重置前防浪费提醒**：默认规则（可调可关）——距 `resets_at` 剩余 24h（5h 窗口则为剩余 45–60 分钟）且 `remaining_percent >= 40%`（或高于日均目标的 1.5 倍）时，发一次「额度即将重置，还剩 XX% 未用」通知，桌宠同步切到提示动作。
  3. **去抖与状态机（直接吸收 CodexBar 经验）**：每个 `(provider, window_kind, reset_cycle_id)` 记录 `notified` 状态，**同一周期同一类型只报一次**；配额恢复或进入新周期自动重置；检测到切账号（账户标识变化）清空基线，避免拿旧账号阈值误报新账号。
- **工作量与收益**：S–M（1–2 天）。完全复用现有快照与 `Notifier`，用户每天都能感知到「这功能替我盯着额度呢」。

#### #4 凭证失效精准通知（默认关）+ 厂商故障角标

- **参考对象**：CodexBar [credential-notifications.md](https://github.com/steipete/CodexBar/blob/main/docs/credential-notifications.md) 与菜单栏 incident 角标。
- **我们的现状**：`agent_meter/status.py` 已记录各来源 `status / reason / last_error`，但失效只在面板里默默显示一个失败状态，用户往往几天后才发现某个工具一直没同步上；厂商服务端故障（如 Claude/Codex/Kimi 宕机导致额度抓取或 Agent 报错）也没有与「我自己号出问题」区分开。
- **建议做法**：
  1. **凭证失效 Episode 通知（默认关闭，设置里显式开启）**：
     - **严格白名单触发**：只认明确归类为认证失败的错误码/错误类型（HTTP 401/403 且非权限策略拒绝、OAuth `invalid_grant`、明确的 token expired/revoked 错误码）。**网络超时、5xx、429 限流、额度耗尽、以及错误消息里仅仅出现 `"token"` / `"login"` 字样一律不触发**（密码字段或上下文里带 token 字样的普通报错绝不能误报）。
     - **Episode 状态机**：进入失效态记 `episode_open=true`，只发**一次**系统通知；持续失败不重复发；出现一次 `fresh` 成功拉取后关闭 episode、重置计数，并可撤回之前的通知（或发一条轻量恢复提示，可关）。
     - **隐私文案**：通知正文只写服务名（如「Kimi 登录状态已失效，点击重新连接」），**绝不包含 email、账号 ID、原始错误堆栈或 token 片段**。点击通知直接跳到对应账户卡。
  2. **厂商故障角标（可选）**：沿用现有刷新节奏读取各厂商公开 status 页（若网络可达且用户未禁用联网），当某 provider 出现官方确认 incident 时，在面板账户卡右上角和菜单栏图标叠加一个小圆点/感叹号角标，tooltip 写明「厂商服务故障中，非本地问题」，故障恢复自动消失。低资源模式下不额外发起状态页轮询，只复用现有配额请求返回里已有的错误信号。
- **工作量与收益**：S–M（1–2 天）。直接消灭「悄悄断更一周才发现」的最大信任杀手。

### P1：高价值扩展，需要稳做或控制边界

#### #5 Copilot CLI 接入（`totalNanoAiu` 积分与 Token）——第二个严格积分 ↔ Token 来源

- **参考对象**：ccusage 的 Copilot 适配（官方指南全文口径已核实，见 [ccusage Copilot 指南](https://ccusage.com/guide/copilot/)）；GitHub 官方 [AI Credits 计费公告](https://blog.github.com/news-insights/company-news/github-copilot-is-moving-to-usage-based-billing/)与 [Billing REST API](https://docs.github.com/en/rest/billing/usage)。
- **格式要点与口径公式（必须逐条遵守，否则会算错）**：
  - 数据源：`~/.copilot/session-state/<session-id>/events.jsonl` 的 `session.usage_record`（每次模型调用一条增量记录），辅以 `session.shutdown`（会话累计快照，用于校验/对账而非重复相加）以及可选的 `otel/**/*.jsonl`。
  - **实扣积分**：`data.usage.copilotUsage.totalNanoAiu`。**`1 AIU = 1 GitHub AI Credit = $0.01`**，因此 **积分数（AI Credits） = `totalNanoAiu ÷ 1e9`**。内部使用整数 Nano-AIU 累加或 `Decimal`，避免浮点误差。
  - **Token 四元组换算**：
    - `inputTokens` **包含缓存桶**！未缓存新输入 = `max(inputTokens - cacheReadTokens - cacheWriteTokens, 0)`。
    - `cacheReadTokens` → `cache_read`；`cacheWriteTokens` → `cache_write`。
    - `outputTokens` → `output`；**`reasoningTokens` 是 `outputTokens` 的子集，绝不能再加到总 Token 里**（单独作为「其中思考 Token」信息字段可以，加进总和就会双算）。
  - **必须忽略的字段**：`requests.cost` / `data.usage.cost` 是旧 premium-request 时代的请求倍率，**不是美元也不是积分**，直接忽略。
  - **模型名归一**：去掉 `-1m` / `-1m-internal` 等上下文后缀后归入基础模型 SKU（与 `credit_tokens.py` 的 SKU 分组习惯一致），同时保留原始后缀标签供排查。
  - **去重与对账**：带 `usageAccountingWatermarks` 或 `session.shutdown` 累计口径的行不能与增量 `usage_record` 重复相加；有 `accounting` 信息时用 `(sourceSessionId, sequence)` 作去重键。带累计快照的会话以「增量求和 vs shutdown 快照」交叉校验，差异超阈值在 UI 标「账本存在未对平行」而不是硬凑。
  - **缺失积分绝不当 0**：`totalNanoAiu` 缺失的行归入 `credit_unknown`（未知积分），Token 单独统计，**不混入免费（0 积分）桶，也不参与单价摊薄**——完全复用 `credit_tokens.py` 已有的 `paid / free / unknown` 三态隔离！
  - **代码补全与 Next Edit**：GitHub 官方说明这部分不占 AI Credits；若本地日志只记录对话 Agent 调用，需在卡片注明「口径：Copilot CLI Agent 对话消耗，不含代码补全」。
- **接入后的展示**：在「积分对应」Tab 内新增工具分组切换（`WorkBuddy` | `GitHub Copilot CLI`），两组各自计算各自的「积分 / 百万 Token（新输入 / 缓存读 / 输出）」与综合均价，**卡片标题写单位「AI Credits / 百万 Token」，与 WorkBuddy 积分严格分开显示、绝不相加**。项目归因（#1）也可顺带读 `events.jsonl` 里的 cwd（若有）。
- **验证限制（必须诚实说明）**：**这台 Mac 当前没有安装/运行过 Copilot CLI（无 `~/.copilot`）**，因此本轮只能依据 ccusage 文档与官方博客写解析器，并用按官方 schema 构造的**合成夹具（synthetic fixtures）**做单元测试与拟合测试；合并发布说明里应标注「Copilot CLI 支持基于公开格式实现，尚未在真实 Copilot 账本环境首验」，后续找一台装有 Copilot CLI 的机器做一次只读实测再摘掉该标签。
- **可选账户对账**：若用户自愿在钥匙串存一个 Fine-grained PAT（仅需 `Plan` read 权限，也可只走本地账本完全不填 PAT），用 `GET /users/{username}/settings/billing/ai_credit/usage` 按月核对本地积分求和与官方账单差值；企业/组织席位提示走组织管理员导出，不强行抓企业接口。

#### #6 一次成功率 / 重试税与模型同任务性价比对比

- **参考对象**：CodeBurn 的 one-shot rate、retry tax、模型同任务 cohorts 对比、缓存命中率预警。
- **我们的现状**：模型页和年终总结只比 Token 总量与估算费用，用户无法回答「这个模型虽然便宜，但老是要返工重试，是不是反而更贵？」
- **建议做法与核心口径（纯本地日志结构特征，不读正文、不调 LLM 分类）**：
  1. **Turn 切分**：以用户消息边界（或 Claude `UserPromptSubmit` 对应的 user 记录，排除 `tool_result` 回显行——注意只识别 `type` 与 `tool_result` 存在性，不读其文本内容）切出一个个「任务 turn」。
  2. **编辑 turn 识别**：turn 内出现过代码修改类工具调用（`Edit` / `Write` / `MultiEdit` / `apply_patch` 等工具名匹配，**只匹配工具名**）即记为一个「编辑 turn」。
  3. **重试循环判定**：编辑后出现「运行测试/构建类 Bash 调用 → 随后 3–5 步内再次出现 Edit 修改同一文件或紧接着报错后的修复 Edit」。判定「测试失败」只看 Bash 结果记录里的退出码/错误标记布尔值（`is_error == true` 或非零 exit code 字段），**不把命令输出 stdout/stderr 落盘到我们的缓存里**。
     - **One-shot rate（一次通过率）** = 没有发生「失败 → 再编辑修复」循环的编辑 turn 数 ÷ 总编辑 turn 数。
     - **Retry tax（重试税）** = 处于重试链上的后续 assistant 响应所消耗的 Token（或估算费用）÷ 该 cohort 总 Token（或费用）。
  4. **模型同任务对比（cohorts）**：只挑「纯单模型编辑 turn」（该 turn 内所有 assistant 消息同一模型）按「任务类型（仅按工具组合粗分：新建文件型 / 编辑修复型 / 测试驱动型）」分组对比两个模型的：one-shot、平均重试次数、每次成功编辑的 P50 / P90 Token 与估算成本、缓存命中率。**明确标注样本数，样本 < 10 个 turn 的格子显示「样本不足」不给排名结论**。
  5. **缓存命中率提示**：会话级滚动缓存命中率 = `cache_read ÷ (cache_read + fresh_input)`（注意用分桶值算，分母不含 output），持续低于阈值（如 80%，可按模型调整）时提示「缓存命中偏低，可能与频繁切换工具/系统提示或长间隔闲置有关」。不同厂商口径差异大（有的不区分缓存写），按 provider 分别展示不跨家排名。
- **工作量与收益**：M–L（3–5 天）。是「消耗统计」升级为「效率参谋」的关键一步，且和现有 `prices.py` 估算费用体系天然兼容（继续标明「按价格表估算，非账单」）。

#### #7 轻量 CLI `quota` / `guard` + 本地只读 MCP（让 Agent 自查额度）

- **参考对象**：CodexBar `guard --provider codex --min-remaining 20 --window weekly --json` 与 `codexbar serve` 生态（Stream Deck、SketchyBar `showy-quota`、手机推送桥、ESP32 小屏）；ccusage 的 MCP server；AgentsView「Agent 在运行途中自己查花费（watch its spend mid-run）」；OpenUsage 本地 `/v1/usage`。
- **我们的现状**：`agent_meter/cli.py` 只有 `collect / serve / verify`；HTTP API 在 `agent_meter/server.py` 有 Bearer + Host 校验，外部脚本想拿数据得先找 token。
- **建议做法**：
  1. **只读缓存 CLI（毫秒级返回，绝不触发采集）**：
     - `python -m agent_meter quota [--provider workbuddy] [--json]`：直接读取 `.runtime` 里已落盘的最新配额快照与归档摘要，标注 `as_of` 时间与 `stale`（数据年龄超过阈值）标志。即使 App 没在运行也能返回最后一次已知值并明确标 stale。
     - `python -m agent_meter guard --provider <name> --min-remaining 20 --window weekly --json`：退出码语义清晰——`0` 表示剩余额度充足可开工，`1` 表示低于阈值/数据过期不可确认（可按 `--allow-stale` 区分），`2` 表示参数或未知 provider 错误。脚本可直接写 `agent-meter guard ... || echo "额度不足，先别跑大批量任务"`。
     - 与 `collect` 严格隔离：`quota`/`guard` 绝不扫描日志、绝不联网，满足 statusLine / tmux / SketchyBar 的毫秒级性能要求。
  2. **本地只读 MCP server（`python -m agent_meter mcp`）**：
     - 用 stdio JSON-RPC 实现 4–5 个**纯只读工具**：`get_quota`（各工具剩余额度与重置时间）、`get_spend_summary`（今日/本周分项目分模型 Token 与积分汇总，调用现有投影函数）、`get_credit_token_rates`（直接复用 `credit_tokens.py` 返回各 SKU 积分/百万 Token 单价）、`get_session_health`（若 #2 已做，返回当前上下文占用与缓存冷暖）。
     - **零写权限**：MCP 工具白名单里没有任何触发采集、修改配置、读取账户凭证的工具。
     - **隐私最小化**：MCP 返回里默认把项目路径替换为「项目别名或末级目录名」（可用 `--full-paths` 显式开启），绝不返回 `transcript_path`、email、密钥。
     - **生态外溢价值**：用户可以自愿把 `guard` 挂进 Claude Code `PreToolUse` 之外的自检提示（不推荐做拦截 hook），或者写进自己的 `CLAUDE.md`：「大批量重构前先运行 `python -m agent_meter quota --json` 检查额度」——让 Agent 自己看着额度干活，这是 AgentsView 验证过的真实使用场景。
- **工作量与收益**：M（2–3 天）。后端纯标准库就能实现 stdio MCP，不需要引入第三方 MCP SDK 依赖，打包体积不膨胀。

#### #8 「轮到你了」通知 + 终端跳转 + 防打扰参数（不做权限代批）

- **参考对象**：Agent Island 的 "Your-turn alerts"、peon-ping 的防打扰参数矩阵、Vibe Island / Ping Island 的 focus routing（终端跳转）与 Detached Buddy（桌宠在窗口旁冒小气泡）。
- **我们的现状**：`Notifier.swift` 没有「Agent 已停手等你」的提醒；`PetRoam.swift` 已有桌宠漫游能力，但还没和「哪个终端在等你」联动。
- **建议做法（三条采集路径按侵入性从低到高）**：
  1. **零配置路径：本地 transcript 活跃度 + 进程状态推断（保守版）**：只读扫描活跃会话 JSONL 的最后一条记录类型与时间戳——若最后一条是 `assistant` 的 `end_turn`（已完成回复、非 tool_use 等待工具结果）且之后 N 秒（如 90 秒）无新记录、对应 CLI 进程仍存活，判定「该会话在等你回话」。优点是完全不改用户任何配置；缺点是并发多终端窗口时只能定位到 `cwd` 对应的终端应用，不能 100% 精确到某个 tab。
  2. **可选桥接路径：Claude Code `Notification` / `Stop` hooks（用户显式开启才写）**：
     - 只注册纯观测命令，`stdin` 里只取 `session_id`、`cwd`、`hook_event_name`、`transcript_path`（甚至不打开 transcript 文件），`Notification` 事件的 `message` 字段**不记录正文**（避免通知文本里带敏感信息）。
     - **铁律：任何情况下脚本都 `exit 0`，绝不向 stdout 输出 `decision` / `permissionDecision` JSON，绝不使用 exit 2**！特别是 `Stop` hook 的 exit 2 会让 Claude 继续干活——我们的脚本永远不拦截、不代批、不自动回复，只发一个本地信号给 AgentMeter 后端。
     - hooks 配置在会话启动时捕获（官方文档行为），安装后提示「对之后新开的会话生效」，卸载时干净移除只属于自己的那条 hook 条目。
  3. **终端跳转（focus routing）**：通知点击后或悬浮气泡上的「跳过去」按钮，用 AppleScript / `NSWorkspace` 激活对应终端 App（Terminal.app、iTerm2、Ghostty、VS Code、tmux 对应客户端）。只做「把窗口带到前台」，不模拟键盘输入、不发送文本。
  4. **防打扰参数（直接抄 peon-ping 的作业）**：
     - `silent_window_seconds`（默认如 45 秒）：整个任务从提问到结束不足 N 秒的，不弹「轮到你了」（用户本来就盯着屏幕）。
     - 连续触发合并：`annoyed_window_seconds` 内同一会话最多提醒一次，避免多个子代理同时结束轰炸用户。
     - macOS 专注模式（Focus / DND）检测：开启专注模式时默认只进通知中心横幅静音或攒到专注结束（可用 `focus_detect` 开关控制）；提供菜单栏一键「静音 1 小时」开关。
     - 音效独立开关：默认用 macOS 系统提示音或自合成 8-bit 短音，**绝不打包 peon-ping 里的商业游戏版权语音**；如用户本机已有 `~/.openpeon/packs` 目录，只做「可选读取用户本机已有文件」。
     - 悬浮窗跳转结合 `PetRoam`：桌宠漫游到对应终端窗口附近时冒一句「这边在等你回话～」，比干巴巴的横幅更有我们的特色。
- **工作量与收益**：M（2–4 天）。把 AgentMeter 从「看账本的工具」变成「盯着 agent 干活的搭档」，和桌宠体系是绝配。

### P2：体验补齐与系统适配，按用户群与精力排期

#### #9 WidgetKit 桌面小组件（含 WorkBuddy 积分卡）

- **参考对象**：CodexBar 的 Usage / Switcher / History / Metric / Burn Down 小组件家族，以及它用 **App Group 共享快照 + SwiftUI 原生相对时间文本（`Text(date, style: .relative)` / `timerInterval`）** 自动倒计时、减少 WidgetKit timeline 重载次数的做法。
- **建议做法**：
  - 新增 Widget Extension target 会带来**签名、公证、App Group entitlement、Sparkle 差分更新结构**的一整套发布链路改动（我们 0.16.0 的 `build-app.sh` / `update_release.py` 目前按单一主 App + 内嵌后端验证，引入 Extension 需同步改 `BinaryDelta` 回贴校验与深度签名顺序）。因此标 L 工作量，不建议塞进最近一个小版本。
  - 首发只做 2 个高价值尺寸：`small`（单工具剩余额度环 + 重置倒计时 + 积分余额，例如 WorkBuddy）和 `medium`（3 个常用工具横排，剩余百分比 + 缓存冷暖状态点）。
  - 主 App 每次刷新配额后把脱敏快照（只有 provider 名、剩余百分比、reset 时间戳、积分余额数字，**无 token、无 email**）写入 App Group 容器，Widget 用系统相对时间文本自己走字，timeline 只按小时或额度突变请求重载。
- **替代方案（低成本先试水温）**：#7 的 `guard/quota` CLI 已经能让用户接 SketchyBar / Übersicht / Stream Deck，先用这条路径验证桌面常驻需求有多大，再决定要不要投入原生 WidgetKit Extension。

#### #10 分层积分池展示（无分母不画假进度条）

- **参考对象**：CodexBar 对 Kiro monthly credits 与 bonus credits 分 lane、Warp monthly 与 add-on 分开、DeepSeek 只报余额无分母时不画配额进度条只显余额；行业积分池普遍分层（GitHub AI Credits 基础池 + 超额预算、StepFun `stepPlanCredits` 月池、MiniMax/Kimi 赠送额度与付费额度）。
- **我们的现状**：各 provider 配额/余额抓取分散在 `kimi.py`、`stepfun.py`、`qoder.py`、`workbuddy_tokens.py`、`design_credits.py` 等模块；注意 `design_credits.py` 是 **MiniMax Design 媒体生成的刊例参考估算（`basis=local_price_table`），模块注释明确写了「never reconciled against the wallet balance and never subtracted from it」**——绝不能把参考估算和钱包真实余额画在同一个进度条里！
- **建议做法**：
  1. 在账户额度模型里给额度条目显式加 `lane` 分类：`subscription`（月池/套餐基础额度）、`bonus`（赠送/活动/体验金）、`addon`（加购包/加油包）、`payg_balance`（现金/按量余额，无固定周期分母）、`reference_estimate`（本地刊例参考估算，仅卡片脚注展示）。
  2. **绘图规则硬约束**：只有存在官方下发的 `total / limit / quota_total` 分母时才画进度条；只有 `balance / remaining` 没有分母时（如 DeepSeek 或某些钱包余额），显示大号数字「剩余 XX」+ 不画 0% 也不画 100% 的假进度条。
  3. 消耗顺序提示：若官方说明 bonus 优先于 monthly 抵扣（或反之），在 lane 旁标注扣减顺序；官方没说就不猜顺序，只写「扣减顺序以厂商规则为准」。
  4. 积分对应 Tab 底部也可以复用这一组件展示「当前积分池余量」上下文，回答用户「按这个积分单价，我剩下的积分大概还够跑多少百万 Token」——**注意只有在「该 SKU 当前单价拟合可靠（`fit_reliable`）」且余量属于同一积分体系时才给换算区间，否则只给最近 30 天综合均价的区间估算并明确标注假设**。
- **工作量与收益**：S–M（1–2 天）。改动集中在额度模型展示层与卡片 UI，能显著提升积分池用户对「我还有多少能用的」的直觉理解。

#### #11 macOS 26 菜单栏衬底与 StatusKit 图标自检

- **参考对象**：macOS 26（Tahoe）Liquid Glass 菜单栏与 StatusKit 新机制；CodexBar v0.80 在保持最低 macOS 14.0 的同时适配原生 Liquid Glass 的做法。
- **已核实的系统变化**：
  - macOS 26 菜单栏默认全透明 Liquid Glass，系统设置「菜单栏」里有「显示菜单栏背景」以及**「允许在菜单栏中」（Allow in the Menu Bar）逐个第三方 App 开关**；辅助功能里有 Reduce transparency、Increase contrast、菜单栏大小 Default/Large；26.1+ 外观还有 Liquid Glass / Tinted 选项。
  - **macOS 26 StatusKit 新增按 App 的菜单栏图标授权**：若 `trackedApplications` 中该 App 为 `isAllowed: false`，会出现 **App 进程明明在运行、但菜单栏图标完全不显示**的情况（已有知名应用踩坑，如 [anthropics/claude-code issue #42019](https://github.com/anthropics/claude-code/issues/42019)）。
  - UI 材质原则：SwiftUI `.glassEffect()` / `GlassEffectContainer` 与 AppKit `NSGlassEffectView` 仅 macOS 26+ 可用；Apple HIG 建议 **Liquid Glass 只用于导航/控制层（顶栏胶囊、浮动控制按钮），不要铺在列表/表格等内容层上**；无边框透明窗口里 SwiftUI `.glassEffect()` 有时会显出灰底板，真玻璃质感要用 AppKit `NSGlassEffectView`。
- **建议做法**：
  1. **图标自检与引导（性价比最高的小功能）**：启动后自检菜单栏 item 是否实际可见（`NSStatusItem` 的 `isVisible` / button window 屏幕坐标是否落在可见屏幕菜单栏区域内、是否被刘海遮挡或被系统隐藏）。若进程在跑但图标不可见，弹一次面板内提示 + 「打开系统设置 → 菜单栏」按钮（`x-apple.systempreferences:com.apple.ControlCenter-Settings.extension` 对应菜单栏面板）并附带图文指引「打开『允许在菜单栏中』里的 Agent 用量开关」。这对刚从 macOS 15 升到 macOS 26 的用户是救命功能。
  2. **面板与年终总结窗口玻璃适配（条件编译 + 旧系统回退）**：最低支持系统保持现状不抬高；对顶栏胶囊按钮组（如我们刚做的 8 个胶囊 Tab、年终总结的深色胶囊按钮）在 `if #available(macOS 26.0, *)` 分支使用原生玻璃材质，列表、卡片、表格主体保持现有 `Theme.swift` 不透明/磨砂卡片，保证 Reduce transparency 与 Increase contrast 开启时可读性优先。悬浮桌宠窗与气泡若上玻璃，优先用 AppKit `NSGlassEffectView` 承载，避免无边框窗口灰底问题。
- **工作量与收益**：S–M（1–2 天，自检部分半天即可做完）。

## 6. 明确不建议照搬的方向（6 条红线与低性价比项）

| 竞品做法 | 代表 | 为什么不学 | 我们的替代方案 |
| --- | --- | --- | --- |
| **mitmproxy 中间人代理 + 自签根证书抓包**，复用 Claude Code OAuth token 调 `count_tokens` | Cost-Xray | 需要用户安装并信任自签根证书，破坏 HTTPS 安全模型；复用 OAuth token 主动发 API 请求有违反服务条款与触发风控风险；与公司安全策略/杀毒软件冲突 | 用 Claude 官方 statusLine 直接下发的 `context_window` / `prompt_cache`（官方计算好的真实窗口与缓存数据，零抓包零额外请求）+ 本地 JSONL `tool_use.name` 频次近似 |
| **刘海/灵动岛内直接代批权限、自动回答提问**（`permissionDecision` / hook exit 2 / 改写工具输入） | 部分刘海商业应用、部分 hook 玩法 | 弹窗疲劳下用户会盲点「允许」，绕过 Claude Code 自身的权限确认护栏；一旦脚本 bug 或超时行为异常可能卡住会话或误放行危险命令；`Stop` exit 2 会强迫模型无限继续干活 | 只做「轮到你了」只读通知 + 一键跳回对应终端窗口，决定权 100% 留给用户在原终端里按 |
| **改写 `auth.json` / 钥匙串做多账号热切换（账号池轮换）** | 部分多账号切换工具 | 与我们的「登录持久化 P0/P1」安全模型（断开清理 Keychain、代次防复活、Keychain 写入抛错保护）直接冲突；多号轮换绕过厂商速率/额度限制有封号风险；会与正在运行的 CLI 会话抢凭证 | 沿用现有「只读多 slot 账户展示 + 切账号后清基线不误报」，绝不代写第三方凭证文件 |
| **上传用量到云端公开 Token 排行榜 / 默认遥测 ping** | Tokscale 云榜、AgentsView 默认 activity ping | 破坏零遥测承诺；用量数据可反推工作节奏、项目规模与作息；同步服务器的定位应是用户自有数据的加密搬运工 | 坚持现有零知识 E2E 加密同步（服务器无法解密内容）+ 本地分享卡由用户主动导出 PNG（可一键隐藏费用、可用别名代替路径） |
| **打包商业游戏/影视版权角色语音** | peon-ping 的魔兽/星际语音包 | 商业发行包内置暴雪等版权音频有明确法律侵权风险，尤其我们已走 Developer ID 公证正式分发 | 只用 macOS 系统音、程序自合成 8-bit 音效；用户本机已有的音效目录仅做本地可选路径引用，不随包分发 |
| **用 `git log` 提交行数反推「AI 写了多少行代码 / AI 代码归属率」** | 部分代码归因统计工具 | AI 写的代码会被用户手动改、rebase、squash，且一个 commit 常混多人多工具；`statusLine` 的 `total_lines_added/removed` 也会因 `/clear` 清零，拿这些去对 `git log` 会产生误导性的「AI 贡献率」指标 | 只统计**工具直接报告的精确事实**（Token、积分、请求数、工具调用次数）与 `statusLine` 原口径的「会话净代码行变动（非 AI 归属）」，不编造 AI 代码占比 |

## 7. 建议的版本组合节奏

把上面 11 项按「是否改第三方配置、是否引入新 target/新依赖、用户感知强度」切成四批，避免一次塞太多难以回归：

### 第一批：零第三方配置改动的 P0 快赢包（建议作为 `0.17.0` 主体）

- **#1 项目 / 分支归因补齐**：Claude `cwd`/`gitBranch` + Codex `cwd` 真实字段接入 `projects.py`，附带跨文件去重恒等式测试与路径别名脱敏。
- **#3 重置前防浪费提醒 + 日均目标线**：进度条时间水位刻度 + 周期去抖状态机。
- **#4 凭证失效精准通知（默认关闭）**：严格认证错误白名单 + Episode 状态机 + 恢复撤回；厂商故障角标做面板内卡片级提示（不动菜单栏图标复杂度）。
- **#10 分层积分池展示**：lane 分类 + 无分母不画假进度条（顺带把参考估算与真实钱包余额在 UI 上明确隔离）。
- **#11 前半项：菜单栏图标可见性自检**：半天工作量，顺手放进同一版本保护 macOS 26 用户。
- **为什么放第一批**：全部只读现有数据源或本地 JSONL 新字段，不改 `~/.claude/settings.json`、不加新可执行文件、不改签名结构；每一项目前都有本机真实数据可直接验证（除了提醒触发可用模拟时钟单测覆盖）。

### 第二批：开放接口与效率洞察包（建议作为 `0.18.0` 主体）

- **#7 轻量 CLI `quota` / `guard` + 本地只读 MCP**：纯标准库实现，先让脚本、statusline 和 Agent 自己能毫秒级查额度与积分单价。
- **#6 一次成功率 / 重试税与模型同任务性价比对比**：放进「消耗」或模型详情页的进阶区块，样本不足不给排名。
- **#2A Codex 本地上下文窗口与 `rate_limits` 快照卡**：纯读 `~/.codex/sessions` 的 `token_count`，零配置先上线。

### 第三批：需要用户显式确认开启的系统桥接（与第二批并行开发、独立开关发布）

- **#2B Claude Code statusLine 只读桥（缓存冷暖倒计时 + `miss_causes` 诊断 + 上下文占用）**：设置页单独卡片，默认关闭；用户点「开启并桥接现有 statusLine」时才写配置，自动备份、非阻塞透传 stdout、恒 exit 0、一键还原。这是竞品目前还没做好的差异化亮点，值得单独做好引导文案与自检测试（开启后自动跑一次模拟 stdin 验证原状态栏输出非空）。
- **#8 「轮到你了」通知 + 终端跳转 + 防打扰**：先做零配置 transcript 活跃度推断 + 防打扰矩阵，hooks 增强作为同一张设置卡里的可选项（恒 exit 0、只观测）。

### 第四批：新数据源与跨端扩展（按真实用户环境就位情况排期）

- **#5 Copilot CLI 接入 + 积分对应双工具分组**：代码与合成夹具测试可以先写好（复用 `credit_tokens.py` 三态隔离），但因为**这台开发 Mac 没有 `~/.copilot` 真实账本**，建议在合并后标注「待真实账本首验」，或者借一台装有 Copilot CLI 的 Mac 跑通 `events.jsonl` 实样本、核对官方 `ai_credit/usage` 报表后再正式在 Release Notes 主推。
- **#9 WidgetKit 小组件**：等 #7 外部接口上线后观察外部接入需求，再决定是否引入 Widget Extension target 与 App Group 签名公证链路改造。
- **#11 后半项（Liquid Glass 材质精修）**：配合系统大版本节奏，只对导航/控制层做 `#available(macOS 26.0, *)` 条件适配。
