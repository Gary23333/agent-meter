# 后端快照与测试约定

后端通过 JSON CLI 和本机 HTTP 返回相同的 schema 版本 5。来源之间独立采集，一个来源失败时仍返回其他来源的数据。

## 快照

| 字段 | 含义 |
| --- | --- |
| `schema_version` | 当前为 5 |
| `collected_at` | 本轮采集开始时间 |
| `display_timezone` | 北京时间 `Asia/Shanghai` |
| `sources` | 来源列表，包含指标、范围、观测时间和固定错误代码 |
| `coverage` | 应用与指标覆盖矩阵，关联到数据源 |
| `coverage_summary` | 应用数、已采集字段、部分字段、缺失字段数 |
| `served_from_cache` | 是否复用当前进程的短期快照 |

时间返回 `epoch_seconds`、UTC ISO 字符串和北京时间 ISO 字符串。适配器按来源协议显式处理毫秒；不猜测时间单位。`account_key` 是账户 ID 的 SHA256 摘要前 24 位，接口不暴露原账户 ID 或重置卡 ID。无法确认身份时留空，并保持来源独立。

## 指标

每个来源包含 `quota`、`reset_time`、`reset_cards`、`credits`、`tokens`、`cost`、`renewal_time`、`renewal_countdown`、`renewal_amount`、`credit_refresh_time`、`credit_refresh_countdown` 十一类通用指标，外加只属于预测来源的 `reset_forecast` 与 `known_reset_countdown`。每类指标都有 `status`、`value` 和 `reason`。

| 状态 | 用户含义 |
| --- | --- |
| `available` | 已读取数据；零值也是有效测量 |
| `partial` | 部分信息可用，需要查看具体覆盖或价格缺口 |
| `not_provided` | 此来源这次没有返回该信息 |
| `not_connected` | 未连接、未配置或被显式禁用 |
| `not_supported` | 当前没有对应适配器 |
| `error` | 此来源读取或解析失败 |
| `stale` | 最近读取失败，保留较早成功值及其原观测时间 |

`available` 表示读取与解析状态，真实正确性验证另由测试和对账报告给出。单个复杂指标还可能有子项缺失，例如已取得重置卡数量但没有逐张详情。

重置卡 `available_count` 使用服务端总数；`cards=null` 表示没有返回详情，`cards=[]` 表示已查详情为空。截断详情标记 `details_state=truncated`，最早已知过期时间称 `next_known_expiry`，不把部分明细当成完整库存。卡的到期状态是采样时状态；读取旧快照时应结合当前时刻判断。

余额保留钱包、单位、币种和无限额度状态，允许来源报告负余额。它不与其他公司的积分相加。token 的本机记录与账户活动汇总分别展示，生命周期总量不与每日桶重复相加。

## Codex 账户读取与缓存

`codex` 来源通过官方 `codex app-server` 只读调用 `account/rateLimits/read` 与 `account/usage/read`。`account/rateLimits/read` 在正常网络下也可能耗时 15–25 秒，因此使用独立配置 `codex_timeout_seconds`（默认 45，且不低于全局 `timeout_seconds`），不再用 20 秒通用超时误判。

成功读取后把**归一化后的** quota / reset / credits / tokens 指标写入 `<runtime>/codex-account-cache.json`（0600），不保存 `accountId`、重置卡 ID 或原始响应。出现瞬时错误（`rpc_timeout` / `rpc_disconnected` / `rpc_request_failed`）且 24 小时内有成功值时，来源以 `stale` 返回缓存指标：`observed_at` 保留上次成功时间，`diagnostics.cached_at` 标注缓存时间，界面显示“旧数据”而不是“读取失败”。`account/usage/read` 的上游超时单独缓存：成功值 6 小时、错误 1 小时，避免每轮快照重复等待 10 秒；它只影响账户累计 Token 行，不影响本机 token 历史。

## 历史导入（imported_history）

运行时不再读取任何 CC Switch 数据库；`agent_meter/ccswitch.py`、`agent_meter/ccswitch_sql.py` 与来源 id `ccswitch` 均已删除。项目自有历史由一次性迁移脚本写入 `<runtime>/imported-history.json`（0600，`schema=1`），采集器 `agent_meter/imported_history.py` 每次采集只读该文件。来源 id `imported_history`，scope `local_imported_history`。

| 字段 | 形状 | 说明 |
| --- | --- | --- |
| `detail` | `[app, model, epoch_seconds, fresh_input, output, cache_read, cache_write]` | 逐请求记录，保留请求时刻，可拆峰谷 |
| `daily` | `[app, model, "YYYY-MM-DD", requests, fresh_input, output, cache_read, cache_write]` | 日汇总，没有请求时刻，不参与峰谷拆分，按谷价估算 |
| `apps` | `{app: {imported_detail_days, imported_daily_days, supplemented_days, skipped_days, supplement_gap}}` | 每个应用的一次性迁移统计 |
| `imported_at` | `epoch_seconds` | 迁移写入时间 |

迁移口径（一次性、在删除旧账本读取器之前执行）：本机各直读账本优先。只有当某应用某日在本地账本没有数据时才导入旧账本该日记录——有逐请求行则保留时间戳写入 `detail`，只有日汇总则写入 `daily`。本地该日总量比旧账本低 5% 以上且差额 ≥5 token 时，仅按模型把差额写成 `daily` 补差行；其余日期跳过。旧账本同一日的 `detail` 与 `daily` 只取总量较大的一张，不相加。

tokens 指标按 `today`/`7d`/`30d`/`all` 返回 totals、按 app/model 分组、`daily_buckets` 与 `history` 元数据。`7d`/`30d` 从北京时间第 7/30 个自然日的零点开始，含今天截至采集时刻。本机与同步用量共用这个时间口径。`peak_split="request_timestamp_and_daily_rollups"`、`coverage="imported_history_store"`、`dedup_rule="one_time_import_before_local_ledgers"`。`detail` 行按请求时间戳拆峰谷，`daily` 行以谷价估算并进入该周期的 `unsplit_models`。同一 app/model 混合两种粒度时，逐请求部分保留 `peak` 和 `offpeak`，日汇总另列 `unsplit`，模型名进入 `mixed_split_models`。总 token 为四项之和，缓存命中率分母为零时留空。

错误码：文件不存在 `history_store_not_found`；读取或结构错误 `history_store_read_failed`；`schema` 不是 1 `unsupported_history_schema`。文件缺失视为没有历史，不影响其他来源。

同一次迁移还会把当前 MiniMax 配额凭据写入 `<runtime>/secrets/minimax_code.json`（0600，`{api_key, region, migrated_at}`）。运行时凭据优先级为：应用内 API Key → 环境变量 `MINIMAX_TOKEN_PLAN_KEY` → 该文件；不再读取任何第三方 providers 配置。

## 其他本机 token 记录

除 Kimi Code 会话日志外，后端还从三处本机数据读取 token 历史，均使用只读连接、固定错误码，不读取消息正文。每个账本独立汇总：

| 来源 id | scope | 数据位置 | 去重规则 | 账本关系 |
| --- | --- | --- | --- | --- |
| `zcode` | `local_session_history` | `~/.zcode/cli/db/db.sqlite` 的 `model_usage` 表 | 每行一次模型请求尝试（含重试行） | 独立账本，不与其它来源做日期剔除 |
| `opencode` | `local_session_history` | `~/.local/share/opencode/opencode.db` 的 `message` 表 | 每条 assistant 消息一次响应 | 独立账本，按消息记录去重，不跨来源剔除 |
| `workbuddy`（tokens 指标） | 附着在 workbuddy 来源上 | `~/.workbuddy/projects/**/*.jsonl` 的 `providerData.rawUsage` | 每条 rawUsage 记录一次响应 | 独立账本，不与其它来源做日期剔除 |

口径：ZCode/OpenCode 的 `input` 均为不含缓存的新鲜输入，缓存读写单列，ZCode 另有 `reasoning` 字段；WorkBuddy 为 OpenAI 风格 `prompt_tokens`，doubao 方言下新鲜输入取 `prompt_cache_miss_tokens`（本机已验证 hit+miss==prompt 恒等），anthropic 方言按 prompt−read−write 推导并在诊断中计数。WorkBuddy 的 `credit_charged` 是其自身积分扣减（all 期间，单位 `workbuddy_credits`），不是货币费用。tokens 指标结构与 Kimi 等本机会话账本一致：`periods`（today/7d/30d/all）+ `daily_buckets` + `coverage` + `dedup_rule`。

每个来源的 `tokens.periods` 只汇总自己的账本。后端输出 `application_usage[application_id][period]`，包含 `total_tokens`、`requests`，以及有证据时的 `direct`、`history` 分项。分项给出来源、状态、Token 与请求数。当前账本已读取且周期没有记录时直读可为零；缺少直读账本时不生成该分项。账户额度、Qoder 积分和生图次数各自保留原单位。Codex 官方账户用量保存在独立的 `metrics.account_tokens`，本机账本使用 `metrics.tokens`。

应用覆盖行与活动行通过 `application_id` 关联。桌面包有单独的路径与版本；同一采集器覆盖多个客户端时在同一应用组展示。仅发现账本的 CLI 标为 `discovery_kind=local_ledger`，仅有历史导入标为 `imported_history`，两者均不声明已安装桌面包。来源开关同时约束直读与活动。Claude 的额度开关单独控制钥匙串与账户查询。

## Qoder CN 本地积分账本（仅账户卡片）

Qoder CN CLI 的会话日志（`~/.qoder-cn/projects/**/*.jsonl`，Claude Code 兼容格式）每条 assistant 请求的最终记录带 `message.usage`，其中 token 字段在本机恒为 0（2026-10-15 实测 8,896 条无一条非零，IDE 亦报 `tokenCountsAvailable=false`），但 `credits`/`original_credits`/`billable`/`request_id`/`context_usage_ratio`/`model` 为真实值。采集器 `agent_meter/qoder_tokens.py` 只报积分，不臆造 token。

| 项 | 契约 |
| --- | --- |
| 数据位置 | `qoder_projects_dir`（默认 `~/.qoder-cn/projects`）下 `**/*.jsonl`，只读，仅取 usage 字段，不读消息正文 |
| 去重 | `request_id` 逐请求唯一（本机 8,896/8,896 验证），跨文件全局去重 |
| 增量 | 每文件 `(mtime,size)` 缓存；文件被清理时天然为下界 |
| 错误码 | 目录或 jsonl 不存在 → `qoder_sessions_not_found`（not_connected）；usage 对象普遍失去 `credits` → `unsupported_qoder_usage_schema`（私有格式漂移，不静默） |
| 附着位置 | **qoder 账户源的 `credits` 指标**：`{"rows": [网页/SDK 钱包…], "usage": [账本]}`，**不写 tokens 指标** |

账本结构：`{unit: qoder_credits, token_fields: not_provided, coverage: qoder_cn_cli_local_sessions, dedup_rule: request_id_unique_per_record, usage_records_seen, excluded_usage_records, sidechain: {requests, credits}, periods: {today/7d/30d/all: {start, end, timezone, totals: {requests, credits, billable_requests, billable_credits}, groups: [按 model]}}, daily_buckets: [{date, requests, credits}]}`。积分为 Decimal 定点字符串（与 WorkBuddy `credit_charged` 同约定）；`billable` 双口径分开，`isSidechain` 子代理单列，均不合并。

**边界**：该账本只在账户额度卡片展示（"积分消耗 今日/近30天/全部"行），不计入本机消耗——`LocalUsage` 只汇总各来源 tokens 指标，qoder 的 tokens 保持 not_provided；也不参与 API 价格表估算（cost 仅由 tokens 驱动）。网页/SDK 钱包查询失败时账本照常附着（账户源 status 仍为失败原因，卡片显示本地积分）；账本读取失败不覆盖已有钱包行，错误码记入 `diagnostics.credits_ledger_error`。用户在应用内关闭 qoder 时本地积分一并停止。该账本独立计量，不与其他本机 Token 账本合并。verify 对 today/all 两个周期的 requests/credits/billable 做独立重算对账（本机实测逐位一致）。

## CLI 会话日志直读

Codex CLI、Claude Code、Gemini CLI 与 MiniMax Code 的会话历史由直读采集器读取，不依赖任何第三方路由数据库。Codex 直读支持压缩 rollout `*.jsonl.zst` / `*.jsonl.zstd`（优先标准库 `compression.zstd`（Python ≥ 3.14），否则调用 `zstd` CLI；两者都不可用时跳过压缩文件、未压缩文件照常统计），`~/.codex/sessions` 与 `~/.codex/archived_sessions` 都会读取；同一 base 名同时存在未压缩与压缩文件时优先未压缩。

| 来源 | 数据位置 | 去重规则 | 附着位置 |
| --- | --- | --- | --- |
| Codex | `~/.codex/sessions` 与 `~/.codex/archived_sessions` 的 rollout 文件（`.jsonl` 与压缩 `.jsonl.zst` / `.jsonl.zstd`）的 `token_count` 事件 | 首条优先取本次 `last_token_usage`，后续按累计差分，重复快照跳过；按上游总量判断推理是否已含在输出中，模型随 `turn_context` 更新。只有总量的记录保留 `unclassified`，不参与估价 | 附着在 `codex` 来源 tokens 指标 |
| Claude Code | `~/.claude/projects/**/*.jsonl` + Claude 桌面端 `~/Library/Application Support/Claude/local-agent-mode-sessions/**/.claude/projects/**/*.jsonl` | 同一 `requestId` 的多条流式记录取时间戳最新的一条（跨文件、跨 CLI/桌面端全局去重）；sidechain 子代理记录计入 | 附着在 `claude` 来源；coverage=`claude_code_and_desktop_local_sessions` |
| Gemini CLI | `~/.gemini/tmp/*/chats/session-*.jsonl` | 同一消息 id 取最新记录；fresh = input − cached；output = output + thoughts | 独立来源 `gemini`（scope `local_session_history`） |
| MiniMax Code | `~/.minimax/v2/sqlite/runtime-state.sqlite` 的 `local_runtime_token_usage` 表 | 每行一次请求，input 已是新鲜值 | 附着在 `minimax_code` 来源 |
| Antigravity (agy CLI 与桌面端) | `~/.gemini/antigravity-cli/conversations/*.db` 与 `~/.gemini/antigravity/conversations/*.db` 的 `steps.metadata` protobuf | 每个 LLM 步（step_type=15）一次调用的 usage 子消息；模型名取自按序对齐的 `gen_metadata` 行；跨两个目录按会话 UUID 去重（取 mtime、size 较大者） | 独立来源 `antigravity`（scope `account`）；token 进本机消耗，5 小时/周额度进账户卡 |

Antigravity 的 usage 字段在本机（agy 1.3.2 / 桌面 2.28.2）解码并交叉验证：f2=新鲜输入、f3=含思考的输出总量、f5=缓存读取、f9=思考部分、f10=不含思考的输出（f3−f9=f10 在 155/155 条带 token 字段的 transcript 上成立）；f5 与转录里的 `cache_read_tokens` 在 155/155 条上逐位一致。f1/f6 随会话变化但在会话内恒定，未能识别，按不臆测原则不计入指标。所有已检查步骤没有 cache write（转录字段为 null/0），故 `cache_write=0`，`cache_semantics=f5_cache_read_verified_cache_write_absent`。数据库使用包含已提交 WAL 的只读事务。主库只读打开失败且目录没有 WAL 时回退到 immutable。缓存同时检查主库和 WAL 的变更。CLI 与桌面两个目录合并为一个账本，跨目录按会话 UUID 去重。本机数据显示 CLI 历史自 2026-06-17 开始，恰为 Gemini CLI 最后一次记录之日，`gemini` 与 `antigravity` 两来源互补不重叠。

**直读为主**：agy 历史完全由 `~/.gemini/antigravity-cli/conversations` 与 `~/.gemini/antigravity/conversations` 的直读账本提供，不做跨来源重叠剔除，也不再有"导入日"概念。verify 对四个周期做独立重算；因 WAL checkpoint 可能在快照后才露出新步，较小的正漂移记为 `inconclusive_live_drift`，反向漂移仍失败。

### Antigravity 桌面端 5 小时/周额度（本地 RPC）

额度只在 Antigravity 应用运行时读取，不访问外网、不复用 OAuth 凭据：采集器 `agent_meter/agy_quota.py` 用 `ps` 找到带 `--app_data_dir antigravity`（桌面优先，其次 `antigravity-cli`）的 `language_server` 进程，解析其 `--csrf_token` 与 `--override_ide_version`；再用 `lsof` 找该进程的 localhost 监听端口，只对 `http://127.0.0.1:<port>` POST `exa.language_server_pb.LanguageServerService/<Method>`，请求头 `x-codeium-csrf-token`，body `{}`。

| 项 | 契约 |
| --- | --- |
| 方法 | `RetrieveUserQuotaSummary`（主）；失败时退化为 `GetUserStatus.cascadeModelConfigData` 的逐模型 `quotaInfo`（仅保留带 `resetTime` 的模型，`source=agy_language_server_models`） |
| 输出 | `quota` 指标为 rows 数组：`{bucket, group, window, window_minutes, used_percent, remaining_percent, remaining_fraction, resets_at, description, source}` |
| 窗口 | 上游 `window` 字段直接映射：`5h`→300 分钟，`weekly`→10080 分钟；本机看到 Gemini Models（5h/weekly）、Claude and GPT models（5h/weekly）、Gemini 4 Argon（weekly）共 5 个桶 |
| 数值 | `remaining_percent=remainingFraction*100`，`used_percent=(1−remainingFraction)*100`；`resets_at` 为上游 `resetTime` 的时间戳合同对象 |
| 隐私 | 不读取、不返回、不记录 `GetUserStatus` 中的姓名、邮箱、token；只连 127.0.0.1 |
| 失败 | 没有运行中的服务 → `antigravity_language_server_not_running`（quota 指标 `not_connected`）；RPC/解析失败 → `antigravity_quota_unreadable`（`error`）。token 账本不受影响，来源整体标 `partial` |
| 配置 | `agy_conversations_dir`（CLI，默认 `~/.gemini/antigravity-cli/conversations`）与 `agy_desktop_conversations_dir`（桌面，默认 `~/.gemini/antigravity/conversations`） |
| UI | 来源 `antigravity`（scope `account`）进「账户额度」页：一张卡显示 5 小时/周额度条 + 本机 Token 今日/30 天/全部；应用关闭时额度区显示未连接，卡片因 token 账本仍在而保留 |
| verify | 结构（bucket 集合、`window_minutes`、`resets_at`）逐项核对；`remaining_percent` 允许 1 个百分点漂移（用户可能正在生成） |

## DeepSeek Harness（dsh）本机会话账本

DeepSeek Harness（dsh）把每个会话的账本写成 zstd 压缩的 JSONL：`~/.dsh/sessions/<编码后的项目路径>/<会话id>/session.v3.jsonl.zstd`（v3）、`session.v4.jsonl.zstd`（v4）或旧格式 `session.jsonl.zstd`。采集器 `agent_meter/dsh_tokens.py` 递归读取 `session*.jsonl.zstd`，只读 usage 字段、绝不读对话文本；解压优先用标准库 `compression.zstd`（Python ≥ 3.14，诊断记 `stdlib_compression_zstd`），否则调用 `zstd -dc`（`zstd_binary` 配置，记 `zstd_cli`），两者都不可用报 `zstd_unavailable`。

三代 schema 的 usage 位置（本机 v3/旧格式 20,578 条验证于 2026-10-18，v4 5,044 条验证于 2026-10-31）：

| 代 | usage 位置 | 模型位置 |
| --- | --- | --- |
| v3 | `type=="assistant/message"` 的 `data.usage`（`inputTokens/outputTokens/cacheReadTokens/reasoningTokens/totalTokens`） | `data.message.source.model` |
| v4 | 同 v3 的 `assistant/message.data.usage`；新增 `cacheWriteTokens`，不再有 `reasoningTokens` | `data.message.source.model` |
| 旧 | `type=="assistant/chunk"` 的 `data.chunk.usage` 为渐进值（早期可为 0），同 (turn, step) 随后的 `assistant/message` 的 `data.usage` 是最终值（无 totalTokens） | 同文件最近一条 `type=="request/header"` 的 `data.header.config.model`，没有则 unknown |

v3/v4 的 `data.stream` 数组可能内嵌一份相同的 usage 块——只读 `data.usage`，绝不重复计数。字段拆分：`fresh_input=inputTokens`（未命中缓存的新鲜输入）、`output=outputTokens−reasoningTokens`（v4 无 reasoning 字段，按 0）、`reasoning=reasoningTokens`、`cache_read=cacheReadTokens`、`cache_write=cacheWriteTokens`（v4 本机全部为 0，缺失记 0）。去重：同文件内按 `(turn, step)` 保留时间戳最大的一条（`last_usage_per_turn_step`，last-wins 同时覆盖 chunk+message 成对重复与渐进 0 值）；跨文件不去重（每文件独立会话）。`time` 为毫秒 epoch，换算成秒后再分桶。

独立来源 `deepseek_harness`（scope `local_session_history`），分组 app 名 `dsh`，只汇总自己的会话文件，不做跨账本日期剔除。错误码：目录不存在或没有任何 `session*.jsonl.zstd` → `dsh_sessions_not_found`（not_connected）；单文件解压/解析失败只跳过并计入 `diagnostics.skipped_session_files`，不炸整个来源。diagnostics 另有 v3/v4/旧格式文件数与 `decompression_route`。配置项 `dsh_sessions_dir`（默认 `~/.dsh/sessions`）与 `zstd_binary`（默认 `shutil.which("zstd")`）。verify 对四个周期做独立重算对账。

## Kimi 桌面端本地会话账本

Kimi.app 的 Agent 模式自带一套独立的 Kimi Code 运行时，账本写在 `~/Library/Application Support/kimi-desktop/daimon-share/daimon/runtime/kimi-code/home/sessions`（配置键 `kimi_desktop_sessions_dir`），与 CLI 的 `~/.kimi-code/sessions` 目录结构相同：`**/agents/<agent>/wire.jsonl`，schema 一致。采集器 `agent_meter/kimi_desktop_tokens.py` 只替换根目录与分组 app 名，解析与汇总复用 `agent_meter/kimi_tokens.py`；只读 token 字段与模型名，绝不读对话正文，每文件按 `(mtime,size)` 增量缓存。自动起名（`ctitle-*`）与子代理会话照常计入。

wire.jsonl 口径（与 CLI Kimi Code 相同）：

- 每个模型轮次只写一条 `{"type": "usage.record", "usageScope": "turn"}`；该轮 `step.end`、逐消息元数据与父会话的 `subagent.completed` 是同一组数字的重复，只计 `usage.record`/`turn` 这一条。
- 字段：`fresh_input=inputOther`、`output=output`、`cache_read=inputCacheRead`、`cache_write=inputCacheCreation`，`total_tokens` 为四者之和；`time` 为毫秒 epoch，换算后按 Asia/Shanghai 分桶。
- `usageScope=session` 的记录含义未确认，排除并计入 `excluded_session_scope_records`（本机 13 条）。

独立来源 `kimi_desktop`（scope `local_session_history`），分组 app 名 `kimi_desktop`，`coverage=kimi_desktop_local_sessions`，`dedup_rule=usage.record_turn_only`；tokens 指标结构与其他会话账本一致（`periods.today/7d/30d/all` 的 totals 与按模型 groups、`daily_buckets`）。**只出现在「本机消耗」页，不挂账户卡片**——Kimi 桌面端没有账户额度接口，普通聊天也不写本地账本，只有 Agent 模式产生记录。错误码：目录不存在或没有任何 `wire.jsonl` → `kimi_desktop_sessions_not_found`（not_connected）。配置键 `kimi_desktop_sessions_dir`（默认路径见上）。

与已接 CLI `kimi` 来源的关系：两者按 session id 与逐条 usage 记录核对，实测样本没有重叠，因此**不合并也不剔除**：两条账本各自独立汇总，各自计量。verify 对四个周期的 totals 与按模型分项做独立重算对账。

## MiMo Code / DevECo 本机账本（opencode 同构）

`agent_meter/mimocode_tokens.py` 读取两个独立产品的 opencode 同构 drizzle sqlite 账本，解析复用 `opencode_tokens.collect_message_db_tokens`（只读 `message.time_created/data`，assistant 消息的 `data.tokens {total,input,output,reasoning,cache:{read,write}}` 与 `data.modelID`；input 为新鲜输入、缓存单列；reasoning 含在 output 内时按 total 等式拆分）：

- `mimo_code`：配置键 `mimocode_db`，默认 `~/.local/share/mimocode/mimocode.db`。本机实测 868 条（2026-09-10→09-22，此后停写），模型 mimo-x-pro-preview / deepseek-flash / mimo-v2.6-pro。`coverage=mimocode_local_message_db`。错误码 `mimocode_db_not_found` / `mimocode_db_read_failed` / `unsupported_mimocode_schema`。
- `deveco`：配置键 `deveco_db`，默认 `~/.local/share/deveco/deveco-stable.db`。本机实测 4 条（2026-09-17，GLM-5.3）。`coverage=deveco_local_message_db`。错误码 `deveco_db_*` / `unsupported_deveco_schema`。

两者均为独立来源（scope `local_session_history`），与 opencode、@hilo Design 库互不重叠，只进「本机消耗」页；停写账本照常显示历史，不推测零消耗。`dedup_rule=one_assistant_message_per_response`，峰谷按请求时间戳拆分。会话活动页复用 opencode 适配器（`session.directory` 提供项目路径）。verify 用同一条 SQL 参考式对四个周期独立重算（`json_valid` 过滤坏行）。注意口径：`total_tokens` 为分项之和，与库内 `tokens.total` 字段在 reasoning 归属不同的行上可能有差异（本机 MiMo Code 差 173,422，全部来自 total 字段与分项不一致的行）。

## Kimi 旧 CLI 历史账本

`agent_meter/kimi_legacy_tokens.py` 读取迁移前的 `~/.kimi/sessions`（配置键 `kimi_legacy_sessions_dir`），递归 `**/wire.jsonl`（含 subagents / tasks 深层路径）。每行 `{message:{payload:{token_usage,message_id}},timestamp}`：`fresh_input=input_other`、`output=output`、`cache_read=input_cache_read`、`cache_write=input_cache_creation`；**timestamp 是秒级浮点**（与 kimi-code 的毫秒整数不同）；payload 无模型字段，一律 `unknown`、不按价格表估价（`model_attribution=unknown_no_model_field`）。去重键优先 `message_id`，缺失时按 (文件, 行号)，重复与非法行计入 `excluded_duplicate_records`。

独立来源 `kimi_legacy`（scope `local_session_history`），`coverage=kimi_legacy_local_sessions`，`dedup_rule=message_id_or_file_line`；与 `kimi`（kimi-code）、`kimi_desktop` 会话零重叠，三本账各自独立汇总。2026-06-17 迁移后停写，属历史缺口补齐。错误码 `kimi_legacy_sessions_not_found`。文件缓存按 `("kimi_legacy", root)` 命名空间隔离。verify 复用 `reference_kimi_period` 独立重算四周期 totals 与模型分项。本机实测：80 文件、3,971 条、396,282,036 token（2026-02-13→06-17）。

## ZCode 桌面端本机登录与重置卡

`agent_meter/zcode_desktop.py` 直读 ZCode 桌面端自己的登录存储 `~/.zcode/v2/credentials.json`（配置键 `zcode_v2_dir`），补齐网页路线读不到的重置卡，并在没有网页会话时独立提供额度。凭据为 `enc:v1:` 信封：`base64url(iv).base64url(tag).base64url(ct)`，AES-256-GCM，密钥 `SHA-256(secret)`；secret 取环境变量 `ZCODE_CREDENTIAL_SECRET`，否则机器本地回退值 `zcode-credential-fallback:<platform>:<home>:<username>`（契约对照 UsageBar-tauri 2605fd5 与 token-monitor c62544e 两个固定版本，本机 ZCode 3.17.2 实测解密成功）。标准库无 AES，解密经 node 辅助脚本在内存完成：信封与 secret 走 stdin、明文走 stdout，不落盘、不进日志与快照。

读取三个条目：`zcodejwttoken`（ZCode JWT）、`oauth:active_provider` 决定当前家庭（bigmodel/zai），取对应 `oauth:<family>:access_token` 与 `oauth:<family>:user_info`（身份仅用于 SHA-256 account_key）。重置卡查询 `GET https://zcode.z.ai/api/v1/coding-plan/reset/status`，头 `Authorization: Bearer <jwt>`、`X-Bigmodel-Authorization: <coding token>`、`Bigmodel-Target-Type: PERSONAL`——**只查询，绝不兑换**。响应 `data.available_five_hour_resets` / `data.available_week_resets` 逐卡保留全部（不照搬参考实现的 6 张截断），过期卡（expires_at+60s 早于当前）剔除，无过期时间的卡标 `no_expiry_reported` 不臆测；reset_cards 指标结构与 Codex 一致（available_count/cards/details_state/next_known_expiry）。额度另试 `open.bigmodel.cn/api/monitor/usage/quota/limit` Bearer coding token，失败只标 `zcode_desktop_quota_unavailable`，不影响卡。

collector 路由：网页会话优先读额度，桌面登录补卡（`diagnostics.cards_transport=zcode_desktop_login`）；无网页会话时桌面路线独立成卡；两者皆无 → `zcode_credential_not_connected`。错误码：`zcode_desktop_not_installed` / `zcode_desktop_credentials_unreadable` / `zcode_desktop_node_missing` / `zcode_reset_api_error` / `unsupported_zcode_reset_contract`。本机验收（2026-11-08）：3 张周重置卡可用、最近到期 2026-12-22，额度 2 行可读。

## 即梦 CLI 路由（dreamina 与 dreamina-canvas）

`enable_dreamina_cli` 打开时按顺序选择传输：旧 `dreamina user_credit`（配置键 `dreamina_binary`，返回积分）优先；旧 CLI 不存在时回退 `dreamina-canvas auth account --format json --non-interactive`（配置键 `dreamina_canvas_binary`，默认探测 PATH 与 `~/.local/bin`）。canvas 契约（本机实测 schemaVersion=1）：`{ok:true,data:{userId,isVip,vipLevel}}`——**画布 CLI 不提供积分查询**，credits 标 `not_provided`（reason `dreamina_canvas_cli_no_credit_query`），由网页 observations 经 `merge_dreamina` 补齐；VIP 等级进 subscription。未登录 → `dreamina_not_authenticated`；两个 CLI 都不存在 → `dreamina_cli_not_available`。默认仍关闭 CLI 路由，网页采集不受影响。

## Harness 进程监控（GET /v1/processes，schema 1）

实现在 `agent_meter/processes.py`。只报告 harness（Claude Code、Codex、Kimi Code、Gemini CLI、OpenCode、DeepSeek Harness、Antigravity、MiMo Code、Qoder CLI）进程树里的后代，其余进程读完进程表即丢弃。

- 顶层：`status`（`available` / `unavailable` / `unsupported_platform`）、`reason`、`scope=harness_spawned_only`、`harnesses[]`、`totals{harness_count,process_count,cpu_percent,rss_bytes}`。
- `harnesses[]`：`app`、`label`、`pid`（遗留组为 null）、`alive`、`uptime_seconds`、`project_path`、`project_alias`、`process_count`、`cpu_percent`、`rss_bytes`、`truncated`、`processes[]`。
- `processes[]`：`pid`、`ppid`、`depth`、`name`、`command`（已脱敏、截断）、`kind`（shell/mcp/test/build/vcs/server/runtime/harness/other）、`state`、`cpu_percent`、`cpu_basis`（`instant` 两次采样差值 / `average` 首次采样）、`rss_bytes`、`uptime_seconds`、`ports`、`orphaned`、`core`。

边界：只运行 `ps` 和 `lsof`；不读环境变量、文件内容、标准流；harness 根进程不返回命令行（参数里可能有提示词）；不发送任何信号。缓存 2 秒，不触发全量采集。遗留进程只有在仍挂在 harness 下时被观测到过才会被认领，启动后立刻脱离父进程的后台任务可能看不到。当前支持 macOS / Linux。

## 会话活动（GET /v1/activity，schema 1）

`agent_meter/activity.py` 提供一个**独立于全量快照的轻量活动视图**：只扫最近窗口（`activity_window_hours`，默认 24 小时），按会话/线程聚合，绝不触发完整账户采集与全历史解析；文件源先按 mtime 预过滤（窗口外文件不解压不解析），解析结果进独立的 4 MB 小缓存（不挤占 token 账本的 16 MB 共享缓存）。服务端 `SnapshotService.activity()` 额外做 3 秒 TTL 防抖（配置变更即失效重算），菜单栏活动页按 5 秒（页签可见）/15 秒（后台有进行中）/120 秒（空闲）轮询该端点。**只读 usage、status 与路径元数据；绝不读提示词、对话正文、工具输出与会话标题**。费用按 USD 价格表逐模型匹配估算（`estimated_cost_usd`，无匹配模型的行留空——未计价 ≠ 0）。

响应字段：`schema_version=1`、`generated_at`、`window_hours`、`idle_after_minutes`、`window_start`、`activities[]`、`sources_meta`（各来源 `available`/`not_connected`/`error` + 活动行数；单来源失败不拖垮端点）。

状态词汇（分级严格，`unknown` 绝不等于失败）：

| 状态 | 判定依据 |
| --- | --- |
| `running` 进行中 | 最近事件在空闲阈值内（`activity_idle_minutes`，默认 15 分钟）——必须有明确活动证据 |
| `suspected_ended` 疑似结束 | 超过空闲阈值没有新事件；不宣称成功 |
| `completed` / `failed` / `cancelled` | **只接受明确状态事件** |
| `unknown` 未知 | 日志截断、状态值不认识、覆盖不足 |

每行带 `granularity`（行的粒度）与 `status_basis`（`recency`=按最近活动推断 / `explicit_event`=明确事件）、`notes`（粒度局限的稳定键）。**回合完成 ≠ 整个会话完成，子代理完成 ≠ 根任务完成，停止写入不能算成功，应用退出也不能算失败**——因此会话行的自身状态只取 `running`/`suspected_ended`（recency），明确的终态事件降一级放在 `turn_statuses` / `last_turn_status` / `recent_turns`（最多 5 个回合的时间线：起止、终态、模型、步数、token）。`subagent` 标注子代理会话（ZCode `sess_subagent_*`、Claude `isSidechain`、Kimi 非 main agent）。

| 来源（app） | granularity | 会话状态依据 | 明确终态事件的出处 | 项目路径 |
| --- | --- | --- | --- | --- |
| `zcode` | `turn` | recency | `model_usage.status`（completed/error/cancelled，按 turn 聚合）；0 token 行不用于推断状态 | `session.directory` |
| `deepseek_harness` | `turn_steps` | recency | v4/v3 `turn/end` 的 `data.reason.kind`（completed→completed、aborted→cancelled、其余→unknown）；usage 仍按 (turn, step) last-wins 去重 | v4 `session` 头行的 `cwd`（不解码目录名，避免 `-` 歧义） |
| `kimi` / `kimi_desktop` | `steps` | recency | `turn.ended` 的 `reason`（completed→completed 等，未知值→unknown）；`usageScope=session` 记录照旧排除 | 无（别名用 workspace 目录名，不透明但稳定） |
| `codex` | `recent_activity` | recency only | 从 `codex_state_db` 的 threads 索引读活动时刻，优先使用 recency_at | cwd |
| `codex_images` | `image_call` | **explicit** | `thread_items` 的 imageGeneration 调用状态：generating→running、最后调用 failed→failed、completed→completed（该库 3.5 GB，`history_threads` 走 600 秒进程内缓存，进行中状态最多滞后 10 分钟；调用状态只代表调用，不代表整个 Codex 会话） | 无 |
| `claude` / `gemini` / `opencode` | `recent_activity` | recency only | 无终态事件（停止写入 ≠ 成功）；Claude 读 assistant 行的 `message.usage` 与 `cwd`、Gemini 读 `tokens` 行（fresh=input−cached）、OpenCode 读 `message.data.tokens` | Claude `cwd`；OpenCode `session.directory`；Gemini 无（项目哈希不可解 → 未归属） |

隐私与性能红线：配置项 `activity_window_hours`/`activity_idle_minutes` 只影响本端点；窗口过滤按事件时间而不是文件时间；dsh 损坏文件跳过计数不报错；ZCode/OpenCode 侧 schema 不满足时该来源 `not_connected`（`unsupported_zcode_usage_schema`/`unsupported_opencode_schema`）。`GET /v1/activity` 与快照端点同样受 Bearer token、Host 白名单与无 query 参数限制；**调用它绝不会触发 `/v1/refresh` 式全量采集**（有测试断言）。

## 本地价格表与 API 等价估算

`GET/PUT /v1/prices` 管理一份本地价格表（`prices.json`，0600，位于 runtime 目录）：`{currency: USD|CNY, models: {pattern: {input, cache_read, cache_write, output}}, peak_multipliers, aliases}`，单价按每百万 tokens。默认值来自[定价摸排](pricing-survey-2026-10-09.md)（含 2026-10-15 与 2026-10-28 增补）：取有官方刊例的一侧币种，另一侧按当前 USD/CNY 汇率折算并在 GET 的 `converted_patterns` 中列出（双向：仅 USD 刊例的折成 CNY，仅 CNY 刊例的国产模型折成 USD）；用户编辑过的条目移出该列表。CNY 表中，官方人民币刊例的模型优先于 `models.dev` 目录的美元折算值（目录按美元下发，折算可能覆盖国内价），目录只在没有官方人民币价时参与折算。匹配规则（2026-10-15 起先归一化再匹配）：两侧都取最后一个 `/` 之后的模型 id、转小写并把 `.` 统一成 `-`（`account:bigmodel-coding-plan/GLM-5.3-Flash`、`glm-5-3-flash`、`GLM-5.3.Flash` 都命中 `glm-5.3-flash`），归一化后精确命中优先、否则取最长子串 pattern；快照里的 `model` 字段保留原始拼写。

带按模型分项的本地 token 来源（`imported_history`、ZCode/OpenCode/Gemini/Antigravity/Codex/Claude/MiniMax Code 直读、Kimi Code、Kimi 桌面端、WorkBuddy、DeepSeek Harness）会得到 `cost` 指标：`{unit: 币种, kind: estimate, basis: local_price_table, peak_window, peak_multipliers, periods: {period: {amount, peak_amount, offpeak_amount, peak_models, offpeak_models, models, app_models, unmatched_models, unsplit_models}}}`；有未匹配模型时 status=partial（未匹配部分不计零价）。仅 CodexBar 保留自己的估价口径；DeepSeek 的 provider 账单 cost（见下）不会被覆盖。订阅套餐内的调用不按 API 价计费，估算仅作量级比较。

**峰谷计价（2026-10-28）**：DeepSeek 官方峰时为北京时间工作日 09:00–12:00、14:00–18:00（UTC 周一至周五 01:00–04:00、06:00–10:00），峰时价为谷时刊例的 2 倍；周末全天谷时，法定节假日未内置日历（按工作日处理）。价格表的四项单价始终是谷时基准，`peak_multipliers` 单独保存用户覆盖（默认 DeepSeek 系 2.0）；`GET/PUT /v1/prices` 的每个模型带 `peak_multiplier`，顶层带 `peak_window` 与已保存的 `peak_multipliers`。带逐请求时间戳的账本在 tokens 指标的每个 period `totals` 与每个 model `group` 内写 `peak`/`offpeak` 两个分项（字段镜像该来源自身 token 字段，并各带 `total_tokens`），指标顶层标 `peak_split: request_timestamp`；`imported_history` 同时含逐请求 `detail` 与日汇总 `daily`，标 `peak_split: request_timestamp_and_daily_rollups`，`daily` 行按谷价并计入 `unsplit_models`。估算时峰时部分按倍率、谷时部分按基准价，无拆分或没有时间戳的整组按谷价并记入该 period 的 `unsplit_models`；每个 period 另按原始模型名给出 `peak_models` / `offpeak_models` 峰/谷金额（只列非零），账户额度页的 DeepSeek 卡据此只汇总 DeepSeek 系模型的峰谷数据。

菜单栏「本机消耗」页对全部本机账本（含 `imported_history`）使用同一份本地价格表估算：按应用行与模型排行显示各自金额，无定价模型按 token 量排序列出前几个。账户页金额统一人民币（USD 按快照汇率折算后汇总，原始账本币种保留用于审计）。全零估算显示「—」，不把未知价格当零。

## DeepSeek 网页用量（仅展示）

`deepseek_api` 来源可选携带 `user_token`（platform.deepseek.com 登录后的 localStorage 值，经应用内存通道传入，不落盘）。提供时后端以 Bearer 只读调用控制台未公开接口 `GET /api/v0/usage/by_api_key/amount|cost?start&end&tz=28800`（契约取自 MIT 的 deepseek-harness-usage-dashboard 逆向，2026-09 schema），把近 30 天按天分桶写进 `cost` 指标：`{basis: platform_web_usage, currency, daily: [{date, tokens, requests, amount}], windows: {today, 3d, 7d, 30d}, total_amount, total_tokens}`。`windows` 每项为 `{amount, tokens, requests, days}`，按 GMT+8 日历日含今天向前取 1/3/7/30 天，晚于今天的日期忽略；账户卡展示今日、近 3 天、近 7 天，另保留近 30 天合计。该指标**不计入本机消耗**（tokens 指标不受影响）；各本机账本独立汇总，不再对任何其他数据源做重叠剔除。接口失败只降级该指标（固定错误码），不影响余额读取。该接口未公开、随时可能变更，尚未在本机登录会话上实测。

直读解析带每文件 (mtime,size) 增量缓存；文件被 CLI 清理时本地记录天然为下界。

## 阶跃星辰 (StepFun) 开放平台

`stepfun` 来源（scope `account`）有两条只读路线，与 ZCode、火山方舟同构：控制台网页登录（`cookie`）优先，其次开放平台 API Key（`api_key`）；两者都没有时 `stepfun_credential_not_connected`（not_connected）。

| 路线 | 端点 | 读取内容 |
| --- | --- | --- |
| 控制台会话 | `POST https://platform.stepfun.com/api/step.openapi.devcenter.Dashboard/{QueryAccountBalance,GetStepPlanStatus,QueryStepPlanRateLimit}`，body `{}` | 余额 + STEP plan 用量 + 套餐名与到期日 |
| 开放平台 API Key | `GET https://api.stepfun.com/v1/accounts`（Bearer，官方文档 `/docs/zh/api-reference/accounts/get`） | 仅余额；quota 报 `stepfun_step_plan_needs_console_login` |

**Cookie 收窄**：控制台会话里只要多带 `INGRESSCOOKIE`、`Oasis-Webid` 等任意一个字段，服务端就会把整串当成单个 JWT 解析并回 401。因此 `console_session` 只保留 `Oasis-Token`，并从该值的两段 JWT（`access...device`，`.` 分段共 8 段）取 `device_id` 作为 `oasis-webid` 请求头、取 `oasis_id` 作为 `account_key` 的散列输入（不落盘、不进快照）。

**金额单位**：控制台 `QueryAccountBalance` 全部以**分**下发（`"1500"` = 15.00 元），按元换算后写入 `credits`；官方 `/v1/accounts` 已是元，两者产出同一个钱包形状 `{unit: CNY, balance, cash, topped_up, granted}`（`payment`/`total_cash_balance` → 充值，`voucher`/`total_voucher_balance` → 赠送）。`notify_threshold` 是全响应里唯一按元的例外，未使用。

**「0」表示没有配额，不是已用完**：套餐不配置某个窗口时，服务端把比例与重置时间都返回 `0`。因此只有出现**真实重置时间**的窗口才成为一行 `quota`；`five_hour_usage_left_rate`/`weekly_usage_left_rate` 的 `0` 不会被渲染成 0% 的假进度条。两种计费模型：

- **Coding Plan**：5 小时 / 每周滚动窗口（`bucket` 为 `limit5h` / `limit7d`，`window_minutes` 300 / 10080），只有剩余比例，不臆造 token 计数。
- **Token Plan**：`plan_credit_rate_limit` 的月度积分池。订阅积分与加油积分是**各自独立的比例，不相加**；优先用 `credit_buckets` 的 `credit_residual/credit_total` 求和（全部桶可用时），任一桶不可用则回退到 `subscription_credit_left_rate`（无则 `topup_credit_left_rate`），此时只给百分比、不给计数（`unit=percent`），避免把不同量纲的数硬凑成一对。

`GetStepPlanStatus` 的 `subscription.expired_at` 只取**日精度**写入 `renewal_time`（`origin=provider`），`subscription` 另存 `plan`、`ends_on`、`auto_renew`。`plan_definition.price` 是套餐刊例价，**不作为 `renewal_amount`**（不把公开套餐价当成下一笔扣款）。没有套餐时 `subscription.plan` 为「按量付费」，quota 报 `stepfun_no_step_plan`。

错误码：`stepfun_not_authenticated`（会话失效，Connect 错误 `unauthenticated`/`permission_denied` 或 HTTP 401/重定向）、`stepfun_api_error`、`stepfun_step_plan_usage_unrecognized`（有套餐但未识别用量格式）、`unsupported_stepfun_balance_contract`、`invalid_stepfun_{amount,rate,credits,response}`。余额查询成功而套餐查询失败时只降级 quota 指标，余额照常展示。

## 每日积分领取（snapshot.rewards）

`agent_meter/rewards.py`，仅由 `SnapshotService` 调用（CLI 的 `collect` 不涉及）。快照顶层新增 `rewards`：`{schema_version: 1, timezone: "Asia/Shanghai", accounts: [...]}`，每个可领取账户一项（`trae_cn`、`trae_cn#2`、`workbuddy`…；`qoder` 为桌面客户端凭据型，单账号）：

- `status` / `reason`：`available`；`not_connected`（`not_authenticated`、`disabled_by_user`、`local_only_mode`）；`error`（固定错误码）。
- `today`：TRAE 为 `{kind: daily_checkin, enabled, signed_in, daily_credits, extra_credits, claimable}`；WorkBuddy 为 `{kind: growth_tasks, signed_in: null, streak_days, next_tier, next_tier_remaining, makeup_cards, makeup_cards_max, tiers, open_tasks, claimable}`；Qoder 为 `{kind: campaign, enabled, signed_in: null, campaigns, claimable, daily_refresh}`，`campaigns` 每项 `{campaign_id, title, credits, status, active, start_at, end_at}`，`daily_refresh` 是当日活动发布的北京时间（`HH:MM`，实测 10:00）。`claimable` 每项 `{item, title, credits}`，item 为 `daily_checkin`、`task:<task_code>` 或 `campaign:<campaign_id>`。
- `claims_today`：`{item, title, at, result: ok|already|rejected|error, credits?, code?, reason?, badge?}`；`claimed_credits_today` / `claimed_credits_total`；`streak_days`（仅 TRAE：按北京时间连续已签到的天数，今天未签时截至昨天）；`history`：近 35 天 `{date, signed_in, claimed_credits}`。

节流：每个账户 30 分钟最多读一次状态（跨日立即读）。领取只在 `PUT /v1/preferences` 的 `auto_claim`（`trae_cn`、`workbuddy`、`qoder` 子集，默认空）开启、且北京时间已过 `claim_time`（`HH:MM`，默认 `00:05`；菜单栏默认 08:00）时进行；过了领取时间后的第一次采集不受 30 分钟节流，立即读状态并领取。每个账户的摘要带 `claim_time` 与 `next_claim_at`（自动领取关闭时为 null）。菜单栏在领取时间过 15 秒和再过 70 秒各强制刷新一次，不等常规轮询；每次领取成功发一条系统通知（积分、连续天数、徽章），同一项当天第 3 次失败时发一条失败通知，已通知的结果记在 UserDefaults `notifiedClaims`，首次运行只记录不通知。同一项每天最多试 3 次、失败后 1 小时再试，`ok` / `already` 后不再试。TRAE 的领取还需要客户端注册过的设备 ID（`X-Device-Id`）：后端只读 TRAE 客户端 `storage.json` 里 `iCubeAuthInfo://icube-dc:<id>` 的键名取得它（2026-11-12 实测带上后领取成功），会话里显式填写的 `device_id` 优先；读不到时仍按网页凭据尝试，9004 记作 `already`，但不计为已签到，以领取后重读的状态为准。

接口：

- `PUT /v1/preferences` body `{"disabled_sources": [...], "auto_claim": [...], "claim_time": "08:00"}`，`auto_claim`、`claim_time` 可省略。
- `POST /v1/rewards/claim/<slot>`（无 body，`#` 编码为 `%23`）：对该账户立即读状态并领取，不受开关和节流限制，返回最新 `rewards`，同时更新缓存快照。
- `POST /v1/rewards/claim`（无 body、无 slot）：对全部账户立即读状态并领取，限制与单账户版相同。菜单栏设置菜单里的「立即领取每日积分」按钮走这条，与定时领取并存，自动领取开关关掉时也能用；今天无可领时发一条说明通知。

Qoder 的活动只能用桌面客户端凭据领取，网页 cookie 领不了。所以桌面型 provider（`DESKTOP_PROVIDERS`）在奖励里始终算一个账户、始终走桌面 `auth.v1.dat`：即使连了 Qoder 网页登录、或那份登录已失效，也不会把桌面凭据挤掉。

上游接口与实测记录见[每日积分研究](research/checkin-automation-and-collection-2026-11-09.md)；Qoder 的活动与领取见[Qoder 活动复勘](research/qoder-campaigns-recon-2026-11-10.md)（凭据来自桌面客户端 `auth.v1.dat`，钥匙串条目 `Qoder CN App Safe Storage`，首次读取会弹一次授权框）。

## 卡册与奖章（snapshot.collection）

`agent_meter/collection.py`，由 `SnapshotService` 在每次采集后计算，不联网。快照顶层 `collection`：

- `catalog`：卡片定义 `{id, name, series, series_name, rarity: common|rare|epic|legendary|faded, symbol, description}`。系列：5 小时窗口、7 天窗口、重置卡、签到与任务、纪念。
- `cards`：已获得的卡 `{id: {count, first_at, last_at, sources}}`；`recent`：最近 12 次掉落 `{card, at, source, detail}`。
- `open_windows`：进行中的额度窗口 `{source, kind: five_hour|seven_day, peak, resets_at, current_card, next_card, next_threshold, granted}`。`granted` 是该窗口已经掉落的卡 id 数组（每档一张）。
- `medals`：`{id, name, category, category_name, target, unit, symbol, tier: bronze|silver|gold|platinum, value, progress, earned, earned_on, count}`。
- `stats`：`lifetime_tokens, active_days, current_streak, longest_streak, record_breaks, free_credits, best_day, today_tokens, max_apps_in_day, distinct_cards, catalog_size, total_cards, medals_earned, medals_total, by_rarity`。

掉落规则：

- 额度卡：按 `window_minutes`、`window{duration,unit}` 或桶名识别 5 小时 / 7 天窗口；同一窗口（`resets_at` 漂移不超过 10 分钟）记录峰值。**峰值每越过一档（50% / 80% / 90% / ≥99.5%）就立刻掉一张卡，不用等窗口重置**；同一窗口同一档只掉一张，峰值后续继续上涨就再补下一档。掉卡时间戳记为「该档位被观测到的时刻」，峰值未再上涨时沿用上一次观测时间。`stale`、`error` 来源不参与。窗口结束（读到新的 `resets_at`，或来源消失且重置已过 1 天）时结算，只补发尚未掉过的档位，因此升级前就存在的窗口会按新规则一次补齐所有越过的档。低于 50% 不掉卡。
- 重置卡：库存减少时，按到期时间判断“过期前用掉”（`rc_saved`）或“过期未用”（`rc_wasted`，灰色，不计入收集进度）；只有数量时按上次的最近到期时间判断。
- 签到与任务：由 `rewards.json` 推算（每个签到日一张，连续 7 / 30 / 100 天的整数倍各一张；任务奖励与附带徽章各一张），每次重算。
- 首次生成账本时掉一张「启程」。

奖章每次按本机全部历史重算，旧历史首次即可解锁（共 46 枚，分铜 / 银 / 金 / 铂金）：

- Token：单日（1 / 5 / 10 / 50 亿）、累计（10 / 100 / 1000 / 10000 亿）、连续活跃天数（7 / 30 / 100 / 365）、单日使用的应用数（3 / 5 / 8，不含 `imported_history`）、刷新个人最佳单日次数（1 / 10）。每日 Token 为各账本 `daily_buckets` 按日期相加。
- 估算金额（人民币，USD 按快照汇率折算）：单日（¥100 / 500 / 1000 / 5000）、单个自然月（¥3000 / 1 万 / 3 万 / 10 万）、累计（¥1 万 / 5 万 / 10 万 / 100 万）。来源为各来源 `cost.value.daily`（`basis=local_price_table`），由 `prices.estimate_daily_cost` 按 `tokens.daily_models` 逐日计价；逐日行没有峰谷拆分，一律按谷价（基础价）计，所以逐日合计可能略低于期间总额。网页账单（`platform_web_usage`）不计入。
- 生图：Codex 内置生图 `image_generation.value.daily_buckets` 的张数，单日（10 / 50 / 100 / 300）、累计（100 / 1000 / 5000 / 2 万）、连续出图天数（3 / 7 / 30）。
- 创作积分：即梦、MiniMax Design 钱包余额每次下降的差额累加（充值、月度刷新只移动基线，开始记录之前的消耗无法得知），1000 / 1 万 / 10 万。
- 免费积分：Qoder 非计费积分 + 已领取的每日积分，1000 / 1 万 / 10 万。

`stats` 另含 `lifetime_cost_cny`、`best_cost_day`、`best_cost_month`、`lifetime_images`、`best_image_day`、`creative_credits_spent`。

账本 `.runtime/collection.json`（0600）只保存进行中的窗口、重置卡库存、创作钱包基线、掉落日志与每张卡的张数台账（`cards`），不含凭据与对话内容；损坏时重新开始。掉落日志只保留最近 3000 条，**张数台账才是收集册计数的依据**，因此裁剪日志不会让老卡的「×N」缩水；旧账本（只有日志没有台账）首次读取时自动从日志回填。

菜单栏：「收集」标签页的奖章与卡片跟随鼠标做 3D 倾斜和高光（奖章有金属厚度、卡片内部分层视差，悬停处冒火花）；点任一奖章、卡片或最新掉落会打开详情页（与解锁动画同一个舞台：3D 能量环、环绕粒子、开场爆闪、指针拖尾），已获得的可直接复制或保存分享图，未获得的显示进度；收集册顶部有跟随鼠标的漂浮光尘；新获得的奖章或卡片（首次出现的 id，记在 UserDefaults `seenTrophies`，首次运行只记录不播放）会在面板上播放解锁动画，并发一条系统通知；解锁动画、详情页和收集册右上角都可以复制或保存分享图（540pt 宽，2x PNG）。分享图底部可附项目二维码（`https://github.com/Gary23333/agent-meter`，CoreImage 本地生成）：收集分享图的开关在详情页的二维码按钮和收集册分享菜单里（UserDefaults `trophyShareQR`，默认开）；用量报告分享卡在报告窗口勾选「项目二维码」（`ShareOptions.qrCode`，默认开，旧设置读取时补默认值）。开启「减弱动态效果」时只显示静态画面。

## 测试分层

1. 人工可核算的固定样例：缓存语义、重复记录、时间边界、零与未知、截断卡片及货币。
2. 接口与生命周期测试：本机 HTTP 认证、Host 和 Origin、超时、子进程关闭、缓存并发和失败保留。
3. 本机账本对账：每个本机来源（ZCode、WorkBuddy、OpenCode、Codex/Claude/Gemini/MiniMax Code 直读、Kimi Code、Kimi 桌面端、Antigravity、DeepSeek Harness）从自己的文件或数据库独立重算；`imported_history` 从 `<runtime>/imported-history.json` 独立重算四个周期的 totals 与记录数。ZCode 另与 `turn_usage` 做容差交叉校验（上游记账存在约 0.0001% 漂移）。不再有 CC Switch SQL 对照或跨账本剔除日期一致性检查。
4. Codex 跨接口对账：使用脱敏的原生用量工具参考，先核对账户摘要，再核对窗口、使用率、重置时刻、积分和卡片时间。
5. 覆盖审计：所有识别出的相关应用逐指标列出已采集、部分、缺失或错误；缺口不算作测试通过的接入。

原生参考与后端不是原子读取，使用率差异在 1 个百分点内时标为 `inconclusive_live_drift`，不会算通过；大于该范围则失败。不同账户不进行数值对账。供应方未返回的字段不补零，未知契约直接拒绝解析。

`GET /v1/snapshot` 按需采集，`POST /v1/refresh` 触发刷新。缓存期限从采集完成后起算，同一轮中的重叠刷新可共用结果。菜单栏客户端负责后台轮询。运行时数据与第三方安装代码的私有缓存都位于 `.runtime/`。

`GET /v1/snapshot/cached` 仅读取最新快照。后端重启后可用磁盘上次数据渲染首屏，响应包含 `restored_from_disk=true`，之前读取成功的来源标为旧数据。缺少可用快照时返回 `404 snapshot_not_cached`。项目、数据状态和周期对照也使用已采集的数据，同步历史在首次采集前即可读取其他设备的记录。

`GET /v1/sync/history` 的 `usage` 只汇总其他设备，客户端与本机快照相加。今日、7 天和 30 天的 `through_day` 对齐本机快照的北京时间日期，全部历史含截至服务当前日期的已同步记录。各周期的 `devices` 和 `device_count` 统计有 Token 或生图记录的其他设备。`by_device` 也保留旧积分记录，未提供 Token 记录的设备返回 `total_tokens=null` 和 `requests=null`。

## 续费字段（schema 2）

- `renewal_time.value`：`date`（YYYY-MM-DD）、`precision=day`、`timezone`、`event=renewal`、`origin=provider|user`。日精度不返回编造的 UTC 扣款瞬间。
- `renewal_countdown.value`：目标日期、时区、`days_remaining`、`days_overdue`、`state=upcoming|today|overdue`、计算时间；日精度的 `seconds_remaining=null`。缓存和 stale 结果每次服务读取时更新倒计时，但原数据观测时间保持不变，stale 倒计时仍标 stale。
- `renewal_amount.value`：Decimal 字符串 `amount`、ISO 币种 `currency`、`basis=next_renewal`、来源及 `confirmed_by_provider`。当前即梦与 Design 都没有自动返回此字段，用户配置时 `origin=user`、`confirmed_by_provider=false`。不把积分数、公开套餐价或初次优惠价当下一笔扣款金额。

MiniMax Design `subscription` 另外保存计划、周期、状态是否已知、`auto_renew` 和 `ends_on`。取消自动续费后到期日仍保留，但续费倒计时为空。额度/积分补发日在 `reset_time` 内单独标记，不能混用续费日期。

新来源的会话失效或确认切换账户不恢复旧账户财务缓存。用户手填数据必须匹配稳定账户指纹；只有当前账户已成功读取后才使用。后端只允许 Design 本机的健康、计费上下文、账户上下文和钱包 GET 路径；MCP 客户端只允许 initialize、initialized notification、tools/list，没有 tools/call。

历史验收文件保留原版本。客户端应读取版本并支持新增字段，不能继续假设固定六列。

## 下一次积分更新（schema 3）

`credit_refresh_time` 使用与续费日期相同的日期精度、时区和来源结构，但 `event=credit_refresh`。`credit_refresh_countdown` 独立计算剩余自然日；缓存命中时重算，旧采样日期过后标 overdue，不推算下次事件。日精度的 seconds_remaining 保持 null。

Design 读取 `next_credit_refresh_time`；原 `reset_time` 中的 membership_credit_refill 保留为同一事件的兼容映射，客户端应优先显示新字段，不计为两次补发。即梦 CLI 没返回更新时间，不能从会员等级或积分余额推算。积分桶 expires_at 是失效时间，不是补发时间。

手填配置增加 `billing_overrides.<provider>.credit_refresh_date`，仍需匹配当前 account_key，使用用户来源标识。不会覆盖当前提供方的有效日期。无数据时该字段和倒计时为 not_provided；错误日期只影响积分更新字段，不抹去余额或续费日期。

历史 schema 1/2 证据文件保留原版本；当前快照和 health 为 5。

## 全员重置预测（schema 4）

独立来源 `reset_forecast`，scope `external_forecast`。它记录 OpenAI Codex 负责人在 X 上不定期宣布的**全员额度重置**（社区称 Tibo 重置），与各账户自身的 5 小时 / 每周窗口是两类事件：本来源**永不写 `reset_time`**，也不进入账户卡片、菜单栏滚动和本机消耗，只在面板「重置预测」页展示。

三家追踪站各自的字段由 `agent_meter/reset_forecast.py` 归一化到同一行结构：`raw_24h/raw_48h`（站内模型值）、`headline_24h/headline_48h`（该站对外公布的答复）、`band_24h/band_48h`（该站自评区间）、`self_reported`（信心、注记、Brier/回测样本与状态）、`cadence`（间隔统计与样本口径）、`promise`（承诺横幅）、`typical_window`（常见公告时段）、`last_reset`、`updated_at`、`provenance`。

合成规则：`ensemble.horizons.<24h|48h>` 的区间与加权中位数**只用各站自己公布的数值**（`basis=published_answer`；某站没公布时才回退到站内模型值并标 `cadence_model_fallback`）。权重完全取自各站上报的质量字段——自报信心、校准状态、样本量、数据新鲜度——系数常量在模块顶部，逐行随 `weight_components` 下发，便于核对。超过 48 小时未更新的来源整体剔除（`forecast_source_stale`），不按 0 处理。

`known_reset_countdown.targets[]` 每项带 `kind`（`promised_reset` / `typical_window`）、`precision`（`window` / `label_only`）、`open_at/close_at`、`state`（`upcoming` / `inside_window` / `elapsed_awaiting_landing` / `no_clock` / `label_only`）与 `sources`。只有拿到可机读的时间或时段才给 `seconds_remaining_*`；公告只说"会重置"没给时间时保留 null 并在面板显示"未给时间"，与日精度续费倒计时不给秒数同一原则。时段类目标按"下一个每日出现窗口"滚动。

历史 `history_events[]` 按各站共享的 X 状态 ID 去重合并，`sources` 列出印证家数；`announced_at`（公告）与 `effective_at`（观测落地）、`official_window`（官方窗口）是三个不同事实，不相加也不互相覆盖；推文正文不进快照，只留各站的摘要文本（截断 240 字）。

失败与节流：三家全挂且无缓存时来源为 `error`、code `reset_forecast_sources_unavailable`；有缓存则按 `stale` 返回旧值并保留原观测时间。默认 45 分钟抓一次（`reset_forecast_refresh_minutes`），有来源失败时缩短到 5 分钟重试，缓存写在 `.runtime/reset-forecast.json`（0600）。三家都拒绝默认 User-Agent，请求固定带应用 UA；纯公开只读 GET，不发送任何本机数据、不带 Cookie。

`codexreset.org` 没有 JSON 接口，预测对象内嵌在页面脚本里且 `score24h` 在历史序列中重复 400+ 次，解析锚定 `forecast:$R[` 到 `semanticSignals` 的区间；锚点缺失即 `forecast_object_not_found`，字段缺失即 `unsupported_forecast_contract`，两者都只让该源降级，不影响其余两源。

预测类两个指标不计入应用覆盖矩阵（`COVERAGE_METRICS` 排除），否则每个应用都会凭空多出两项"缺失"。`verify` 对每条区间、中位数、分歧标签、去重与倒计时状态做独立重算，共 33 项。

### 2026-12 重构：公告窗口、落地判定、逐站状态与其他厂商新闻

模块拆分：`reset_forecast.py` 只做编排与缓存；站点适配器在 `forecast_sites.py`，合成在 `forecast_pool.py`，倒计时在 `forecast_targets.py`，事件与落地规则在 `forecast_history.py`，其他厂商新闻在 `reset_news.py`。旧模块里的公开名字（`collect_reset_forecast`、`combine`、`default_fetchers`、`SOURCES`……）保持不变。

- **单位显式**：站点的「已公布的百分数」与「0–1 的模型占比」分别走 `_percent` / `_fraction`，不再靠数值大小猜。此前公布值恰为 1（即 1%）会被读成 100%。越界值（<0、>100、NaN、布尔）一律丢弃而不是透传。
- **公告窗口取自站点的信号窗口**：Tibo Radar 的 `official_signal.window` 带 `start_at`（公告时刻）、`end_at`、`target_at`、`target_kind`、`time_zone`。此前适配器把信号顶层的 `at`（帖子自己的发布时间）当成窗口终点，于是「明天下午 4 点太平洋时间」的公告被显示成「已过 · 等待落地」。现在 `promise` / `countdown targets` 带 `target_at`（站点说的时间点）、`band_basis`、`time_zone`、`signal{type,tier,score}`、`post_id`；`target_kind == "center"` 时窗口按目标点前后对称展开（`band_basis=target_center_symmetric`），`open_at` 是窗口开启时刻而不是公告时刻。倒计时目标新增 `seconds_remaining_target`。没有窗口的信号只算无时间承诺（`has_clock=false`），不造窗口。
- **公告窗口过去 12 小时仍没落地就不再显示**；若该帖子已在历史里被标为落地（按帖子 ID 对应），倒计时当场退役。常见公告时段只在站点时区是 UTC 时按小时滚动，其他时区只显示文字。
- **落地与公告分开**：历史事件新增 `landing`（`observed` 站点观测到 / `verified` 核实档案 / `pending` 预告待验证 / `unknown` 站点没说）与 `reset_kind`（`hard` / `banked`）。只有 `observed` / `verified` 的 `kind=reset` 且置信 high/medium 才算「已落地」，桌宠、系统通知与落地账本共用 `forecast_history.recent_landing`；排在它前面的预告或重置卡帖子不会遮住它。同一帖子被多站报告时取最强证据。此前「明天下午 4 点重置」这类预告在历史恢复后会被当成已落地并触发庆祝与通知。
- **逐站状态与退避**：缓存升到 schema 2（`.runtime/reset-forecast.json`，每站一份：最近一次成功读数、失败次数、下次尝试时间、历史），读到旧布局会转换而不是丢弃。失败的站按 5、10、20、40 分钟退避、封顶到正常刷新间隔，健康的站不会被一起重抓；失败后保留最近一次成功读数并标 `status=stale`（按其年龄降权，超过 48 小时才变为错误），不再整站消失。每行带 `health{failures,last_ok_at,last_attempt_at,next_try_at,last_error}` 与我们自己的 `observed_at`。到期的站点并行抓取。
- **历史不再被刷新清空**：此前 `default_fetchers(cache is None)` 只在没有缓存时才抓历史，第二次联网刷新会把缓存里的历史覆盖成空，「重置记录」长期为空。现在历史随各站刷新一起抓，抓取失败时保留已有历史。
- **codex-reset 的实时警报**：`latest_alert` 不再覆盖 `last_reset`（它是对一次已公告重置的观察，不是已发生的重置），单独放在行的 `alert` 里。
- **合成**：下限加权中位数的定义不变，只给累计权重加了浮点容差；`ensemble.median_rule="lower_weighted_median"`。全部站点读数过旧时，指标状态 `error`、原因 `forecast_source_stale`。
- **其他厂商重置新闻**：`reset_forecast.news = {basis, events[], providers{}, feeds[]}`，来源是公开追踪站 claude-resets.com 的目录（`/api/resets`，顶层 `meta` + `providers`，事件字段 `id/date/kind/scope/note/url/verification`，可选 `resetType`〔`banked` / `regular`〕`usableUntil` `account`），2026-12-02 已对真实响应核对：Claude 22 条全部解析，其中 3 次重置卡发放由 `resetType=banked` 识别。读取节奏与预测相同，失败不影响预测。事件 `{id: "<provider>:<post>", provider, kind(reset|banked|policy|原词), reset_type, announced_at, usable_until, scope, summary, url, verification, sources}`；Codex 已有专门来源，不在新闻里重复。`providers` 给出每家的重置次数与最近一次全员重置 / 重置卡发放时间。这是新闻，不是预测：不写 `reset_time`、不触发通知、不发送任何本机数据。开关：配置 `enable_reset_news`，或应用的 `PUT /v1/preferences` 里 `disabled_sources` 含 `reset_news`。
- `verify` 对新闻（去重、排序、不重复自有来源、链接 https）、窗口（目标点落在窗口内）和落地词汇各加了检查。

## Claude 重置卡（limit resets，schema 6）

claude.ai「设置 › 用量 › Limit resets」里的存量重置，在额度卡片里作为 `reset_cards` 指标展示。Anthropic 没有公开文档；字段最初来自社区一份样本（Claude-Usage-Tracker issue 358，2026-11），2026-12-02 已用真实账户的桌面端会话实测，字段名与类型一致：`GET /api/organizations/{org}/usage?cedar_ember=1` 才会返回 `cedar_ember` 块，不带参数时该键为 null。块名是内部名、可能改名，所以全部字段可选，格式变化只影响这一个指标，不影响额度窗口。

- 只有网页登录与 Claude 桌面端会话两条路线会带 `?cedar_ember=1`；Claude Code 钥匙串 OAuth 路线读不到，指标为 `not_connected`、原因 `claude_reset_cards_need_web_session`，账户卡片显示「重置卡 未读取」而不是静默没有。服务器拒绝该参数（400 / 404 / 422）时自动改用不带参数的地址重试，指标为 `not_provided` / `claude_reset_cards_param_rejected`。
- 每个 `grants[]` 按 `resets_left` 展开成同样多张卡，形状与 Codex 的重置卡一致：`available_count`、`cards[]{status, reset_type, granted_at, expires_at, expiration_state}`、`next_known_expiry`、`details_state`；Claude 另带 `grant_id`、`label`、`clears[]`、`usable_now`、`use_requires_limit`、`gives_back_weekly`、`unavailable_reason`，指标级有 `usable_now_count`、`upcoming[]`（还没开始的授予）、`eligible`、`at_limit`、`cooldown_until`、`paused`、`expired_grants`、`skipped_grants`。卡片按到期时间排序，最多保留 24 张，`available_count` 仍是精确值。
- 已用完（`resets_left=0`）、已过期（`ends_at` 已过，未用的会作废）、尚未开始的授予不计入张数。一张暂停或被阻塞的卡仍算持有（会作废），但不计入 `usable_now_count`。没有任何授予是真实的 0 张，不是缺失；`cedar_ember` 为 null 才是「没返回」（`not_provided` / `claude_reset_cards_not_returned`）。块里的授予全部读不懂才算契约变化（`error` / `unsupported_claude_reset_contract`，来源状态 `partial`）。
- 因为形状与 Codex 一致，到期提醒（3 天 / 24 小时）、菜单栏滚动、桌宠提醒、集卡的「用掉 / 作废」记账和多设备同步都自动覆盖 Claude，无需额外代码。


## 2026年10月30日 价格预览与人民币展示

新增认证只读端点 `GET /v1/prices/USD` 与 `GET /v1/prices/CNY`，响应形状同 `GET /v1/prices`，额外返回 `user_patterns` 标记已保存的自定义价格。预览按请求币种读取内置/同步价，自定义覆盖按当前汇率换算；不修改磁盘配置或快照。默认 `GET /v1/prices` 仍返回已保存币种，`PUT` 仍负责保存。

应用所有 USD/CNY 金额统一展示人民币。快照的 `exchange_rate` 包含 USD/CNY 报价、报价时间与状态（`live` / `cached` / `fallback`）。完整联网采集每 5 分钟最多刷新一次 Yahoo Finance USD/CNY 报价。行情较旧或网络失败时使用缓存，没有缓存时使用 7.25 离线参考值，界面标记来源。此规则取代前端旧的双币种分列；原始 API 金额保留原币种以便独立核对。Token 费用、生图费用和账户余额各自独立，不因统一币种而混成一个总数。

## 2026-11-12 本机升级批次（schema 6）

契约冻结件见 [local-upgrade-batch-plan-2026-11-12.md](local-upgrade-batch-plan-2026-11-12.md)。

### Design 媒体积分估算（minimax_design.media_credits）

- 数据：各 Hub 项目 `.hilo/completed-results.json`（配置 `design_media_ledger_dir`，默认 `~/Movies/Hub/Projects`，按 cloudTaskId 跨项目去重）+ 网关 `GET /api/v1/billing/pricing`（loopback 白名单守卫）。
- `basis=local_price_table`、`unit=minimax_credits`、`reference_only=true`、`wallet_reconciliation=never`：**仅参考估算，绝不与钱包余额对冲**；只计刊例基础价，参考图/视频附加费、免费额度、促销不计（`price_scope` 声明）。
- periods today/7d/30d/all：totals{tasks,priced_tasks,unpriced_tasks,credits}、media_types（image/video）、groups（model/resolution/price_rule/price_unit/unit_price/block_seconds/tasks/credits/seconds）、unpriced{by_reason,by_model}。Decimal 定点字符串；分项和==总量。
- 无模型元数据/分辨率/时长的任务记 unpriced，**不猜价、未知≠零**；真机 311 任务中 41 计价（partial，reason `design_media_tasks_unpriced`）。
- 错误码：`design_media_invalid_endpoint` / `gateway_unreachable` / `pricing_unavailable` / `ledger_not_found`（not_connected）；`ledger_read_failed` / `unsupported_ledger_schema` / `ledger_entries_invalid`（error）。
- 排除在 COVERAGE_METRICS 外（Design 专属参考值，同 image_generation 先例）；受 minimax_design 来源开关约束。
- verify：独立重数各周期任务 + 逐组金额算术复核（`design_media.*`，30 项含 landings）。

### Claude 桌面会话复用（claude 来源凭据链）

- 链：claude.ai 网页会话 → **桌面 App 自身会话**（`agent_meter/claude_desktop.py` + `agent_meter/helpers/claude_auth.mjs`）→ Claude Code 钥匙串。桌面路径 `diagnostics.credential_route="desktop_session"`。
- 解密：钥匙串 `Claude Safe Storage`/`Claude Key` → PBKDF2-HMAC-SHA1(值,"saltysalt",1003,16) → AES-128-CBC(key, IV=16 空格, blob[3:])，sha256(host_key) 前缀校验；完整 cookie 罐 + 真实 UA 调 `/api/organizations/{uuid}/usage`。密钥经 env/stdin、cookie 纯内存。
- 偏差备案：Claude.app 的 RunAsNode fuse 禁用，故用普通 node 解密（zcode_desktop 先例），UA 从 bundle 静态组装。
- 错误码前缀 `claude_desktop_`（not_installed/cookies_missing/not_logged_in/keychain_denied/session_expired 等）；受同一 claude 开关约束，本机 token 账本独立性不变。

### 重置预测增强（落地校验 + 手动公告）

- `POST /v1/forecast/announcement` body `{announced_at: epoch秒, note?}` → 事件（`origin="manual"`，post_id=`manual:<sha256(秒+归一note)[:16]>`，同时间同 note 去重）；存 `.runtime/reset-forecast-manual.json`（0600），采集时并入 history_events。只补公告事实，不生成概率、不触发通知。非法时间 400 `manual_announcement_invalid`。
- `GET /v1/forecast/landings` → scorecard{n_records,window_hits,n_with_window,window_hit_rate,deviation_seconds,announcement_to_landing_seconds,weighted_median_24h/48h,records}。
- 落地记录：采集后 `record_landing` 写 `.runtime/reset-forecast-landings.json`（0600），按 event_id 首次观测胜出；落地判定镜像 pet.recent_landing 口径；观测时间优先 effective_at、回退 announced_at 并标 observed_basis；「命中」=落在官方窗口内。损坏存储拒写（`landing_store_corrupt`/`manual_store_corrupt`），不中断采集。

### 本地导出（免费本机功能）

- `GET /v1/export/json` / `GET /v1/export/csv`：只投影缓存快照（`peek()`，**绝不触发采集**；无快照=空导出）。
- JSON：{schema:1, generated_at, timezone, usage_daily[], quota_observations[], cards|null}。usage_daily 行带 ledger 署名（date/ledger/app/model/requests/fresh_input/output/reasoning/cache_read/cache_write/unclassified/total_tokens），各账本独立不合并；codex 官方账户用量在 account_tokens 天然排除。CSV 同字段平铺、CRLF、RFC4180、按 (date,ledger,app,model) 排序、缺失为空单元格。
- **金额不导出**（价格表是估算口径，只给原始量）。
- `GET /v1/export/all-devices/json` / `GET /v1/export/all-devices/csv`：手动选择时导出本机和已同步设备的逐日用量。JSON 标记 `scope="all_devices"`，CSV 加入 `device` 列。`local` 为本机，`synced-1` 等仅为本次文件内的编号。已同步行没有原账本编号，保留为空。导出仅含用量字段，设备名字、原设备标识、账户额度和奖卡留在原处。
- `GET /v1/periods/week` / `GET /v1/periods/month` 返回本机自然周期对照。`GET /v1/periods/all-devices/week` / `GET /v1/periods/all-devices/month` 同样以北京时间自然日汇总，并加入缓存中其他设备的数据。`scope` 分别为 `local` 或 `all_devices`。

### 签到扩展（snapshot.rewards）

- TRAE `today.bonus_items[]`：birthday_bonus（随签到常开只读查询）、work_lottery（端点不明标 unknown、不发请求）；{item,title,credits=None,state,reason}。**均不进 claimable、绝不自动领**；领取拒绝码 `trae_bonus_claim_not_supported`。研究文档的 `ug/work_lottery/*`、`pay/query_birthday_bonus` 实属 TRAE 同一 SDK，非 WorkBuddy（备案偏差）。
- minimax_code provider：会话 `{"cookie",...}`；公开契约需 token/Bearer+`yy` 头，cookie 不足 → `minimax_code_not_supported`，未实测不进可用矩阵；无 cookie → `minimax_code_not_authenticated`。CLAIMABLE 已含 minimax_code（框架占位，领取当前被拒）。

### 2026 年终总结投影（GET /v1/year-summary）

只读缓存投影，绝不触发采集。沿用 Bearer token 鉴权；唯一允许的 query 参数是 `year`（2000–2100 整数字符串，否则 400 `invalid_year`），其它任何 query 参数均 400 `unsupported_query`。费用按本机价格表谷价（`basis=daily_rollup_base_price_no_peak_split`）估算，未计价 Token 单列。

- 既有顶层字段：`schema, year, timezone, generated_at, through_day, scope, basis, totals, daily, monthly, by_app, by_model, peaks, collection, notes`。
- `totals` 含 `tokens, requests, fresh_input, output, reasoning, cache_read, cache_write, unclassified, cost_cny, cost_is_lower_bound, images, active_days, days_in_year, app_count, model_count, device_count, cache_hit_rate`。
- `by_app[]` 每项含 `{app, tokens, requests, cost_cny, share, unpriced_tokens}`；`by_model[]` 保持原有按 `(app, model)` 的 Top 15（同样新增 `unpriced_tokens`）。
- **跨应用合并模型榜 `by_model_name[]`**（新增）：按模型名跨应用合并，最多列 200 条，每项 `{model, tokens, requests, cost_cny, share, unpriced_tokens, app_count, apps: [{app, tokens, share_of_model}]}`（`apps` 最多前 3 个应用，按 Token 降序）。
- `model_ranking_summary`（新增）：`{total_models, listed_models, omitted_models, omitted_tokens, listed_tokens}`，供前端显示「全年共 N 个模型」与榜单覆盖率而不把列表长度误当模型总数。

### 原生积分 ↔ Token 投影（GET /v1/credit-tokens，schema 1）

只读本机 WorkBuddy 逐响应账单日志的投影，**绝不触发采集、不联网、不读取对话正文**，也**完全不做金额换算**（`currency_conversion: false`、`basis: "native_credits_to_tokens_no_currency_conversion"`，费用价格表不参与计算）。沿用 Bearer token 与 Host 校验，**不接受任何 query 参数**（否则 400 `unsupported_query`）。

- 缓存与开关：按文件缓存解析结果，内存结果 TTL 为 `min(20, max(5, 采集TTL//6))` 秒且随采集 `generation` 失效，响应深拷贝返回。受 `workbuddy` 来源开关与省资源模式约束：关闭时返回 `workbuddy.status = "disabled"`（`reason = "disabled_by_source_switch"`），省资源跳过返回 `"skipped_low_resource"`，找不到日志目录返回 `"not_found"`（`"workbuddy_projects_not_found"`），均不读取文件；上述情况顶层结构保留，各周期与明细为空或省略。
- 顶层：`{schema: 1, generated_at, timezone, basis, currency_conversion: false, scope: "local_ledgers", workbuddy, other_tools[], notes{paid_only, blended, free_zero, unknown_credit, aux_separate, remote_gap, no_fx}}`。
- `workbuddy`：`{id: "workbuddy", name, unit: "workbuddy_credits", capability, status, reason?, periods, diagnostics}`（`diagnostics` 含文件数、记录数、畸形行、`monetary_conversion_used: false` 等计数与口径标记）。
- `workbuddy.periods` 键为 `today / 7d / 30d / all`（`Asia/Shanghai` 日历），每项 `{start, end, summary, models[], aux}`：
  - `summary`：`requests, tokens, paid_requests, paid_credits(字符串), paid_credits_num, paid_tokens, free_requests, free_tokens, unknown_credit_requests, unknown_credit_tokens, byok_requests, paid_tokens_per_credit(null|number), blended_tokens_per_credit(null|number), paid_credit_per_1m_overall(null|number，付费综合均价·积分/百万Token), blended_credit_per_1m_overall(null|number，含免费摊薄·积分/百万Token), sku_count, paid_sku_count, free_only_sku_count, linear_sku_count, segmented_sku_count`。
  - `models[]` 按实扣积分降序：`sku, display_name, model, upstream_models[], kind(paid|free|unknown_credit), requests, tokens, thinking_tokens_in_output(已含在输出内不重复加), quota_flagged_requests, paid{requests, credits, credits_num, fresh_input, cache_read, cache_write, output, tokens, tokens_per_credit, credit_per_1m_overall}, blended_tokens_per_credit, blended_credit_per_1m_overall, free{requests, fresh_input, cache_read, cache_write, output, tokens, original_credit_sum, original_credit_rows}, unknown_credit{requests, fresh_input, cache_read, cache_write, output, tokens, byok_requests}, adjustment_credits, spread_tokens_per_credit{p25,p50,p75}|null, credit_per_1m_spread{p25,p50,p75}|null（逐请求 credit×1e6/total_tokens 的分位数，升序排列）, formula, monthly[]`。综合均价口径严格为 `credits × 1e6 ÷ tokens`（分子分母同一批请求），全免费或实扣为 0 时一律为 `null`（无定义，不是 0）。
  - `formula`：`kind` 为 `linear`（`active` 为本周期整体拟合）、`segmented`（`active` 为最近吻合区间，`interval_only: true`，`segments[]` 给出各时间区间 `{label, start_day, end_day, requests, share_of_paid, fit}`，`label` 为该区间付费样本首末日期）、`approximate`（`active = null`，拒绝跨档给单一公式，用 `credit_per_1m_spread` 与逐月实测均价展示）、`insufficient`、`not_applicable`。`fit` 含 `sample_requests, credit_per_1m{fresh_input, cache_read, output}, tokens_per_credit{fresh_input, cache_read, output}, exact_match_rate, median_rel_error, within_5pct_rate, r2, non_negative`（单价单位均为「原生积分 / 百万 Token」）。**分项单价只来自拟合系数，绝不用总积分除以单类 Token 硬凑**。
  - `monthly[]`：`month, requests, paid_requests, free_requests, unknown_credit_requests, free_share_of_explicit, paid_credits, paid_tokens, free_tokens, paid_tokens_per_credit, blended_tokens_per_credit, credit_per_1m_overall, blended_credit_per_1m_overall, pricing_tag(paid_only|free_only|mixed_free_paid|no_platform_credit), exact_match_rate, fit_reliable, fit_credit_per_1m`。`fit_reliable` 为当月付费样本 ≥12 且 `_clean_linear(fit, 0.90)` 通过；`fit_credit_per_1m` 只在 `fit_reliable == true` 时返回（经过小数取整清理的拟合系数），否则为 `null`，防止把低命中率的假拟合系数当单价展示。全免费月份 `paid_tokens_per_credit`、`blended_tokens_per_credit`、`credit_per_1m_overall`、`blended_credit_per_1m_overall` 均为 `null`（0 积分免费产出，比值无定义，不是 0）。模型卡级 `blended_credit_per_1m_overall` 用本 SKU 本周期全部免费 Token 摊薄（与 `blended_tokens_per_credit` 互为倒数口径），逐月行则用当月免费 Token 摊薄。
  - `aux`：`{requests, credits, credits_num, by_source[{source, requests, credits, credits_num}]}`，为 `type == "credit-usage"` 且无本地 Token 的独立扣费（如 `team_member`、`generation_tool`），不计入任何模型比值。
- 关键边界：`credit` 缺失（`null`，如 `custom-local:` 自带 Key）按请求 SKU（`requestModelId`，缺失回退 `model`）单独归类为 `unknown_credit`，**不当作 0 积分、不混入摊薄**；`credit = 0` 是免费额度，只进入同 SKU 摊薄分子。`other_tools` 列出 Qoder CN 与仅账户积分池工具不直接换算的原因（`convertible: false`）。研究细节见 [WorkBuddy 积分等效实测](research/workbuddy-credit-token-equivalence-2026-12-24.md)。
