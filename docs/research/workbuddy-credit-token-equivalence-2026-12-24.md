# WorkBuddy 积分 ↔ 模型 Token 等效关系实测研究（2026-12-24）

> 口径约束：**全程只使用原生积分与 Token**。所有单价系数（积分 / 百万 Token）、购买力（Token / 积分）、摊薄比值与区间波动均不涉及人民币、美元或任何汇率换算；费用价格表不参与本页计算。不同平台的「积分」单位不同，绝不跨平台相加。

## 1. 结论摘要

1. **可以实测计算，但不是「一个模型一条永远不变的单价」**。WorkBuddy 本地会话日志 `~/.workbuddy/projects/**/*.jsonl` 在每次模型响应上同时记录了成对的 `providerData.rawUsage`（新输入 / 缓存命中 / 缓存未命中 / 输出 Token）与 `providerData.credit`（本次响应实扣原生积分）。按**请求 SKU（`requestModelId`，缺失时回退 `model`）**分组后，可以对纯付费请求做精确到账单舍入（0.01 积分，`ROUND_HALF_UP`）的线性还原。
2. **积分等效关系在记录里确实会变化**，实证存在三种机制（这也是「消耗页平均费用」或单一均价不可靠的原因）：
   - **切档真变价（分段变价）**：`hy4std`（显示名 Hy4）在 **2026-12-10 前后**切换单价档：之前纯买新输入约 **7,000 Token/积分**，之后约 **5,691 Token/积分**（新输入购买力少约 **18.7%**）。全年强行用一条公式拟合时精确命中账单的比例只有 **1.9%**。
   - **峰谷倍率与多档叠加（波动多档）**：`deepseek-v4.1-flash` 存在峰时 2× 与阶段性基准抬升，且叠加多档并存。付费总 Token ÷ 实扣积分的月度实测值为：9 月 **115.7 万**、10 月 **140.3 万**、11 月 **43.4 万**、12 月 **29.5 万** Token/积分；换成「积分 / 百万 Token」综合均价即 **0.864 → 0.713 → 2.30 → 3.39**（12 月每百万 Token 所花积分较 9 月上涨约 **292%**，10 月相对 9 月反而更省积分）。
   - **免费额度（0 积分）及其占比变化**：`hy4-preview` 8 月 100% 免费（732 次全部 0 积分），9 月变为 **48.0% 免费**（1,090 免费 / 1,182 付费，共 2,272 次请求），10 月又回到 100% 免费（268 次）。免费请求大幅拉高了「含免费摊薄」比值：9 月付费口径为 **88,635.3 Token/积分**，含同 SKU 当月免费 Token 摊薄后为 **180,895.4 Token/积分**（约 2.04 倍，免费加成 **+104%**）；若按全周期摊薄把 8 月和 10 月的免费 Token 也计入同一 SKU 分子，摊薄比值更是达到 **250,629.7 Token/积分**（较付费口径加成 **+182.8%**）。而在全免费月份实扣积分为 0，每积分 Token **无定义（null）**，绝不是 0。
3. **四类记录必须严格分开**，不能混在一个分母或分子里：
   - 实扣积分 `credit > 0`：进入付费实测比值；
   - `credit == 0`：真实消耗了 Token、扣 0 积分（免费/限免），只进入摊薄分子与本 SKU 免费统计，不能写成 `0 Token/积分`；
   - `credit` 字段缺失（JSON `null`）：本机全部出现在 `custom-local:ark-code-latest`（自带 Key / BYOK），**不是 0 积分**，Token 照实统计但不进任何积分换算比值；
   - `type == "credit-usage"` 的独立扣费（团队协作子成员、语音转写等）：只有积分扣费、本地没有对应模型 Token，单独列在 `aux` 中，绝不分摊到模型头上。
4. **本地明细能解释绝大部分积分扣费，但不是账户总扣费的全部**。与本地数据库 `workbuddy.db` 的 `session_usage.credit_json` 交叉核对：206 个非空会话扣费记录中，195 个仅按本地逐响应 `rawUsage.credit` 汇总即可对平（误差 ≤ 0.02 积分），再加上本地 `credit-usage` 后能对平 199 个；剩余约 7 个会话的数据库累计积分高于本地逐响应明细（例如会话记 `363.08` 而本地明细合计 `120.14`），说明远端子代理或云端工具的额外扣费不一定落本地逐响应日志。

## 2. 只读方法与数据红线

- **纯本地只读**：只读取 `~/.workbuddy/projects/**/*.jsonl`（逐行 JSON）与 `~/.workbuddy/workbuddy.db`（只读交叉核对）。不发起任何网络请求，不读取对话正文、提示词或密钥，不修改任何 WorkBuddy 文件。
- **重复与嵌套回显规避**：
  - 只认顶层 `providerData.rawUsage`（一行就是一次模型响应）与顶层 `type == "credit-usage"`；`toolResult.rawResponse.credit` 里嵌套的回显（实测 4 条）不会重复计入。
  - 这批记录的顶层 `uuid` 字段全为空，实测 `(sessionId, timestamp)` 组合重复数为 **0**，因此不依赖 `uuid` 去重。
- **Token 字段口径核对**（12,417 条 `rawUsage`）：
  - 其中 12,113 条带 `prompt_cache_hit_tokens / prompt_cache_miss_tokens`，`hit + miss == prompt_tokens` **0 例外**；
  - `prompt_tokens_details.cached_tokens` 与 `hit` 一致（12,116 / 12,417），而顶层 `cached_tokens` 是另一含义，不能当作缓存读；
  - `completion_tokens` 已经包含思考（reasoning）Token，思考只作为子部分展示，绝不重复加进总 Token；
  - 本机 `cache_creation_input_tokens`（缓存写）全为 0，模型结构里保留该列以兼容其他环境。
- **精确十进制舍入**：`credit` 全是精确两位小数的非负十进制数。拟合验证使用 `decimal.Decimal` 与 `ROUND_HALF_UP` 把预测积分四舍五入到 0.01 后与账单比对——早期用 `float` 验证时的「假离群」在精确十进制下全部消失。

## 3. 本机积分与 Token 结构盘点（2026-08-28 至 2026-12-21）

- 日志文件 **112** 个，`rawUsage` 响应记录 **12,417** 条；独立 `credit-usage` 记录 **117** 笔。
- 实扣积分 `credit > 0`：**8,158** 条，合计 **`6990.10`** 积分（与现有 `workbuddy_tokens` 的 `credit_charged` 逐位一致），付费响应 Token **2,062,950,167**。
- `credit == 0`（免费/限免）：**3,955** 条，免费 Token **674,099,045**。
- `credit` 缺失（`null`）：**304** 条，全部属于请求 SKU `custom-local:ark-code-latest`，Token **25,537,520**。注意它的 `providerData.model` 记的是上游模型名（`deepseek-v4-flash` 241 条、`glm-5-3-flash` 63 条）——如果按 `model` 分组会把自带 Key 免费混入 `deepseek-v4-flash` 的积分账单，**必须按 `requestModelId` 分组**。
- Token 守恒校验：付费 2,062,950,167 + 免费 674,099,045 + 未走积分 25,537,520 = **2,762,586,732**（与日志总 Token 完全一致）。
- 汇总口径比值（全部周期 `all`）：
  - **付费实测**：2,062,950,167 ÷ 6,990.10 ≈ **295,124.6 Token/积分**（29.5 万），等价于 **3.3884 积分/百万 Token**（约 **3.39**）；
  - **含免费摊薄**（付费 Token + 同 SKU `credit=0` Token，不含 BYOK）：≈ **391,560.8 Token/积分**（39.2 万），等价于 **2.5539 积分/百万 Token**（约 **2.55**），免费摊薄让每百万 Token 的积分消耗降低约 **24.6%**——但随着免费活动结束，这个摊薄效果会消失，所以界面把两个口径并列展示。
- 独立 `credit-usage` 扣费：共 **157.18** 积分（117 笔）：
  - `team_member`（团队协作子成员）：113 笔，`148.39` 积分；
  - `generation_tool`（生成工具，`AudioTranscribe` 语音转写）：4 笔，`8.79` 积分。
- 豁免原价参考 `original_credit`：共 384 行，**全部出现在 `credit == 0` 的行上**，表示被豁免的原价积分（`hy4flash-free` 259 行合计 `43.07`，`hy4free` 125 行合计 `201.1`）。`hy4free` 不满足单一拟合公式（命中率仅约 8%），所以只如实标注「部分记录带豁免前原价参考」，不硬凑单价。

## 4. 模型实测系数与三类变化机制

### 4.1 系数拟合方法

对付费记录拟合无截距线性模型（单位：积分 / 百万 Token）：

`credit = a × fresh_input + b × cache_read + c × output`

- 用最小二乘解出 `a, b, c` 后，用奥卡姆规整（在不降低精确命中数、平均误差不超舍入上限的前提下选更少小数位的干净系数）消除噪声尾数；
- 判定为稳定线性（`linear`）的条件：非负且账单精确命中（0.01 积分舍入后相等）比例 ≥ 95%，或精确命中 ≥ 85% 且中位相对误差 ≤ 0.8%、5% 误差内占比 ≥ 98%。
- 纯买购买力换算：`某类 Token 纯买时每积分可得 Token = 1,000,000 ÷ 该类积分单价`（三者独立相除，不代表混合请求的实测比值）。

本机干净的线性模型（付费整体口径，`all` 周期）：

| SKU | 积分/百万 Token（新输入 / 缓存读 / 输出） | 纯买新输入 Token/积分 | 纯买缓存读 Token/积分 | 纯买输出 Token/积分 | 精确命中率 |
| --- | --- | --- | --- | --- | --- |
| `hy4-preview` | 142.86 / 5.71 / 285.71 | 7,000 | 175,000 | 3,500 | ≥99%（样本 1,182 次付费） |
| `glm-5.3-flash` | ≈11.43 / 3.29 / 40 | ≈87,500 | ≈303,951 | 25,000 | 高 |
| `space-bunny` | ≈15 / 3 / 60 | ≈66,667 | ≈333,333 | ≈16,667 | 高 |
| `deepseek-v4-flash` | ≈42.86 / 1.43 / 128.57 | ≈23,333 | ≈699,300 | ≈7,778 | 高 |
| `minimax-m4` | ≈172.85 / 10.37 / 691.4 | ≈5,785 | ≈96,432 | ≈1,446 | 高 |
| `step-5` | ≈165 / 16.5 / 474 | ≈6,061 | ≈60,606 | ≈2,110 | 高 |

注意：缓存读的 Token/积分远高于新输入（因为缓存命中单价低很多），所以「每积分实际消耗了多少 Token」强烈取决于当次请求的缓存命中率。例如 `hy4-preview` 9 月付费实测混合均值为 **88,635 Token/积分**（其中约 95% Token 来自缓存读），远高于纯买新输入的 `7,000` 和纯买输出的 `3,500`。这也是界面同时给出「实测混合 Token/积分」和「三类纯买 Token/积分」的原因。

### 4.2 机制一：分段真变价（`segmented`）

以 `hy4std` 为例，按时间连续变点递归切分（最多 4 段）后得到两个清晰区间：

| 区间（标签为该段付费样本首末日期） | 新输入系数 | 缓存读系数 | 输出系数 | 纯买新输入 Token/积分 | 纯买缓存读 Token/积分 | 精确命中率 |
| --- | --- | --- | --- | --- | --- | --- |
| 切档前观测段（`11/04–11/05`，129 次） | 142.86 | 5.72 | 284.70 | **7,000** | ≈175,000 | ≈96.9% |
| 切档后观测段（`12/10–12/11`，186 次） | 175.72 | 7.03 | 351.0 | **5,691** | ≈142,248 | ≈96.8% |

（说明：`label` 取该连续区间首末两条付费样本的日期，本机 11/05 之后到 12/10 之前没有该 SKU 的付费调用，因此变价切点发生在 11/05 之后、12/10 之前。）按月看，`hy4std` 11 月均价为 **9.23 积分/百万 Token**（分项拟合新输入 142.86），12 月为 **17.14 积分/百万 Token**（分项拟合新输入 175.72），每百万 Token 均价较 11 月上涨约 **85.7%**。

后端不会把全年的混合样本硬拟合成一条公式展示，而是返回 `formula.kind = "segmented"`，在 `formula.active` 给出最近吻合区间（标 `interval_only: true` 与覆盖付费样本比例），并在 `formula.segments` 列出全部区间；界面用琥珀色提示「区间拟合，非全时段统一单价」，展开可见分段表与逐月实测。

### 4.3 机制二：峰谷与多档波动（`approximate`）

`deepseek-v4.1-flash` 的逐月实测：

| 月份 | 付费 Token / 实扣积分（Token/积分） | 结构说明 |
| --- | --- | --- |
| 2026-09 | **1,157,275.8**（≈115.7 万） | 谷时基准约 14.286 / 0.286 / 57.14 积分每百万 Token，峰时精确 2× |
| 2026-10 | **1,403,058.9**（≈140.3 万） | 缓存占比更高 + 时段结构不同，实测均价反而更省积分 |
| 2026-11 | **434,412.2**（≈43.4 万） | 11 月中下旬起不同日期并存约 2.2× 谷 / 4.35× 峰两档基准 |
| 2026-12 | **295,330.5**（≈29.5 万） | 12 月基准进一步抬升（谷约 9 月谷的 2.54×、峰约 5.08×） |

补充实证细节：
- 它的峰时窗口实测为 **09–12、14–17**（17 点后已回谷），与项目价格表里 DeepSeek 官方 API 的 `09–12、14–18` 不同——WorkBuddy 平台积分扣费不能直接套用官方 API 峰谷表；
- 全年逐请求 P25 / P50 / P75 的 Token/积分为约 `66.1 万 / 142.5 万 / 253.2 万`，离散度极大（后端单段拟合精确命中率接近 0）；
- 因此后端拒绝给出单一公式（`formula.kind = "approximate"`、`active = null`），改为提供 `spread_tokens_per_credit`（P25/P50/P75 Token/积分）、`credit_per_1m_spread`（P25/P50/P75 积分/百万 Token，逐请求 `credit × 1e6 ÷ total_tokens` 升序分位）与逐月实测列表，界面画出波动区间条并明确提示「随时段/峰谷波动，无单一稳定公式」。
- 本机全周期实测综合均价为 **1.219 积分/百万 Token**（约 **1.22**），逐请求 `credit_per_1m_spread` 为 P25 **0.395**、中位 P50 **0.702**、P75 **1.51** 积分/百万 Token；逐月综合均价（积分/百万 Token）为 9 月 **0.864** → 10 月 **0.713** → 11 月 **2.30** → 12 月 **3.39**，首尾每百万 Token 均价上涨 **+292%**（等价于每积分 Token 下降 74%）。

### 4.4 机制三：免费额度与免费占比变化（`free` 与摊薄）

- `credit = 0` 是**真实的 0 积分账单**，不是「未知」。未知 ≠ 0 指的是字段缺失（`null`）；而 `credit = 0` 时消耗了 Token、扣了 0 积分，此时「每积分 Token」在数学上除以 0 无定义——所以 UI 写 **「0 积分免费产出」**，绝不显示 `0 Token/积分` 或 `∞`。
- 以 `hy4-preview` 逐月免费占比（`free_requests / (paid_requests + free_requests)`）为例：
  - 8 月：100% 免费（732 免费 / 0 付费，免费 Token 114,662,769），摊薄比值无定义；
  - 9 月：免费占平台明示计费请求的 **48.0%**（1,090 免费 / 1,182 付费，共 2,272 次，`free_share_of_explicit = 0.4798`），当月付费实测 **88,635.3 Token/积分**、当月摊薄 **180,895.4 Token/积分**（当月免费 Token 190,642,601）；
  - 10 月：又回到 100% 免费（268 次全免费，免费 Token 29,433,531）。
  全周期该 SKU 免费请求合计正好为 732 + 1,090 + 268 = **2,090 次**（免费 Token 合计 **334,738,901**），总请求 **3,272** 次，付费 Token **183,152,384**，因此全周期 `blended_tokens_per_credit` = 517,891,285 ÷ 2,066.36 = **250,629.7 Token/积分**（较付费口径 88,635.3 高约 182.8%）。
- 所以「摊薄后每积分 Token」随平台限时免费活动剧烈变化，产品把它作为辅助参考；主展示口径见 §4.5（积分 / 百万 Token，付费实测均价为主、含免费摊薄并列）。

### 4.5 展示口径：积分 / 百万 Token 的分项单价与综合均价（为什么两种算法不能混用）

界面主口径采用与模型计费表一致的 **积分 / 百万 Token**，并区分 **新输入、缓存读、输出** 三类。这里有两条必须严格分开的数学路径：

1. **分项单价（新输入 / 缓存读 / 输出各收多少积分每百万 Token）——只能来自拟合系数 `credit_per_1m`**：
   - 一次请求同时消耗三类 Token，账单只给一个总 `credit`。绝不能用 `总积分 ÷ 新输入 Token` 去冒充「新输入单价」（那会把花在缓存读与输出上的积分全算到新输入头上，得出虚高几倍的假价格）。
   - 因此分项单价只在拟合可靠时给出：`formula.kind` 为 `linear`（`formula.active.credit_per_1m`）或 `segmented`（`active` 与 `segments[].fit.credit_per_1m`），以及月度 `fit_reliable == true` 时的 `fit_credit_per_1m`（已做干净小数取整；`fit_reliable` 要求付费样本 ≥12 且通过 `_clean_linear(fit, 0.90)` 账单舍入命中率门槛）。`fit_reliable == false` 时后端直接让 `fit_credit_per_1m = null`。
2. **综合均价（每百万混合 Token 实扣多少积分）——可以直接精确相除**：
   - `paid.credit_per_1m_overall = 实扣积分 × 1,000,000 ÷ 同批付费总 Token`，严格等于 `1,000,000 ÷ paid_tokens_per_credit`。分母是同批请求的混合总 Token，所以不拆假单价，任何付费样本下都成立（包括 `approximate` 与 `insufficient`）。
   - 综合均价同时受「单价」与「Token 构成（缓存读占比）」影响：以 `hy4-preview` 付费为例，分项单价是新输入 **142.86**、缓存读 **5.71**、输出 **285.70** 积分/百万 Token，但因为付费 Token 中缓存读占 **96.3%**（新输入 6.19 百万、缓存读 176.35 百万、输出 0.608 百万 Token），实测综合均价只有 **11.28 积分/百万 Token**。这也解释了为什么看 `142.86` 的模型实际「每百万 Token 才花 11.28 积分」。
3. **含免费摊薄均价（`blended_credit_per_1m_overall`）**：`实扣积分 × 1e6 ÷（付费 Token + 免费 Token）`，数值越低代表免费摊薄越省积分：
   - 模型卡级用本 SKU 本周期全部免费 Token 摊薄（与 `blended_tokens_per_credit` 严格互为倒数口径）：`hy4-preview` 全周期为 **3.99 积分/百万 Token**，比付费均价 11.28 省 **64.6%**；
   - 逐月行用当月免费 Token 摊薄：`hy4-preview` 9 月当月免费摊薄后为 **5.53 积分/百万 Token**（当月免费占比 48%）；
   - 全免费或实扣为 0 时全部为 `null`（无定义，不是 0）。

## 5. 本地对账与边界（`workbuddy.db` 交叉验证）

- `session_usage` 表的 `credit_json` 是 `{会话请求 ID: 累计积分}` 字典：46 个非空行共 206 个条目；
- 按 `conversationRequestId` 汇总本地 `rawUsage.credit`：能对平 **195 / 206**（误差 ≤ 0.02）；
- 再按 `conversationRequestId` 匹配本地 `credit-usage` 后：能对平 **199 / 206**；
- 剩余 **7** 个会话数据库累计值明显高于本地明细（如 `363.08` vs `120.14`），说明团队远端子代理或云端服务的扣费发生在服务端，本地会话日志只落了部分明细。
- `session_usage` 的 `quota` 字段（本机 2,596 行）内容是 `{model, percent, reset_at, shared_models}`，属于**模型专属额度池的使用百分比与重置时间**，不是积分单价倍率，不能拿来换算积分。

## 6. 为什么其他积分工具不直接放进换算表

- **Qoder CN**：本地会话账本只记积分、Token 字段被记为 0（未提供），且项目历史提交 `ab03432` 已明确剔除 Qoder 本机积分消耗账本、只保留账户积分显示。因此本功能**不重新采集 Qoder 本地积分**，只在 `other_tools` 放说明卡，避免把 `0` 当真实 Token 得出「0 Token/积分」的假结论。
- **仅提供账户积分池的工具**：只有积分余额或扣减流水，缺少「同一请求积分 + 同一请求 Token」的成对明细，用外部 API 价格表反推只是理论刊例估算，不是平台实际积分等效关系，因此也不混入实测表。
- 所有 `other_tools` 项均返回 `convertible: false` 与具体 `reason`，前端如实展示。

## 7. 接口与前端契约

### 7.1 后端 `GET /v1/credit-tokens`（`agent_meter/credit_tokens.py`）

- **鉴权与 HTTP 约束**：沿用全局 Bearer token、Host 白名单校验；不接受任何 query 参数（带 query 返回 `400 unsupported_query`）。
- **绝不触发采集**：只读本机日志（`records_cache` 按文件 mtime/size 缓存）与内存缓存（TTL `min(20, max(5, 采集TTL//6))` 秒，采集代次 `generation` 变化即失效），返回深拷贝。测试断言调用它不会触发 `collect_fn`。
- **尊重开关与省资源模式**：
  - 来源开关关闭 `workbuddy`：`status: "disabled"`，`reason: "disabled_by_source_switch"`（不读文件）；
  - 省资源模式跳过本地账本：`status: "skipped_low_resource"`；
  - 目录不存在：`workbuddy.status: "not_found"`（`reason: "workbuddy_projects_not_found"`）；读取异常：`"error"`。
- **顶层字段**：`{schema: 1, generated_at, timezone, basis: "native_credits_to_tokens_no_currency_conversion", currency_conversion: false, scope: "local_ledgers", workbuddy, other_tools, notes}`。
  - `workbuddy`: `{id, name, unit: "workbuddy_credits", capability, status, periods, diagnostics}`。`diagnostics` 记录畸形行数、缓存等式不一致数、文件数、Token 口径说明、`monetary_conversion_used: false`。
  - `periods`: 键为 `today / 7d / 30d / all`，每项 `{start, end, summary, models[], aux}`。
    - `summary`：`paid_credits`（精确字符串）、`paid_credits_num`、`paid_tokens_per_credit`、`blended_tokens_per_credit`、`paid_credit_per_1m_overall`、`blended_credit_per_1m_overall`、免费/未知/付费计数、`linear_sku_count`、`segmented_sku_count` 等。
    - `models[]`（按实扣积分降序）：`sku, display_name, model, upstream_models, kind(paid|free|unknown_credit), requests, tokens, thinking_tokens_in_output, quota_flagged_requests, paid{..., tokens_per_credit, credit_per_1m_overall}, blended_tokens_per_credit, blended_credit_per_1m_overall, free{..., original_credit_sum, original_credit_rows}, unknown_credit{..., byok_requests}, adjustment_credits, spread_tokens_per_credit{p25,p50,p75}, credit_per_1m_spread{p25,p50,p75}, formula{kind, overall, active, segments}, monthly[]`。
    - `monthly[]`：`month, requests, paid_requests, free_requests, unknown_credit_requests, free_share_of_explicit, paid_credits, paid_tokens, free_tokens, paid_tokens_per_credit, blended_tokens_per_credit, credit_per_1m_overall, blended_credit_per_1m_overall, pricing_tag(paid_only|free_only|mixed_free_paid|no_platform_credit), exact_match_rate, fit_reliable, fit_credit_per_1m`（`fit_credit_per_1m` 仅在 `fit_reliable=true` 时非空）。
    - `aux`：`{requests, credits, credits_num, by_source[{source, requests, credits, credits_num}]}`。
  - `other_tools`：非换算说明卡数组（`id, name, convertible: false, reason, local_token_status`）。
  - `notes`：7 条口径说明文本（纯积分/Token，无货币换算）。

### 7.2 菜单栏「积分对应」Tab（`Tab.credits`）

- 位于面板顶部胶囊栏「消耗」之后（`账户额度 · 应用 · 进程 · 重置预测 · 消耗 · 积分对应 · 桌宠 · 收集`），`rawValue = "credits"`，label **「积分对应」**。
- `PillTabs` 的 `fitsLabels` 横向内边距由 6 调至 5，8 个胶囊在 420px 面板内完整显示（七套主题 × 明暗预览图逐张核对无截断）。
- 不依赖 `store.displaySnapshot` 是否存在即可独立加载；`UsageStore.loadCreditTokens` 在非预览模式下请求 `/v1/credit-tokens`（20 秒本地节流 + 失败重试 bootstrap/ensureBackend）。
- 页面内容（主口径 **积分 / 百万 Token**，越低越省积分）：原生口径说明与手动刷新、四周期切换（今日/近7天/近30天/全部）、2×2 核心指标卡（实扣积分、付费 Token 百万量、`积分/百万 Token · 实扣` 综合均价附 Token/积分副标、`积分/百万 Token · 摊薄` 附免费省积分百分比）、筛选胶囊与搜索框、模型卡片：
  - `linear` / `segmented`：顶部实扣积分 + 综合均价，中间 **新输入 / 缓存读 / 输出** 三列分项积分单价表（大字号显示积分/百万 Token 系数，格内小字附纯买 Token/积分），附「缓存读占比高所以综合均价低」解释；`segmented` 保留琥珀色区间提示，展开看三列对齐的时间分段单价表（一眼对比 `142.86 → 175.72`）。
  - `approximate` / `insufficient`：大号实测综合均价（积分/百万 Token）+ 逐请求积分/百万 Token P25/P50/P75 波动区间条 + 三列百万 Token 消耗与占比，明确说明不硬拆假分项单价。
  - 展开逐月区：`逐月实测（积分 / 百万 Token）`、变化超过 10% 时给 `均价较首月 ↑/↓ xx%` 徽章（↑ 均价上涨配琥珀色、↓ 均价下降配薄荷绿）、每行主显当月综合均价与当月免费摊薄价，仅 `fitReliable` 时列出 `分项 新输入 a · 缓存读 b · 输出 c`；全免费月写 `0 积分免费产出（xx 百万 Token）`。
  - 纯免费卡与未走积分卡按百万 Token 列出 Token 量与三类构成；底部 `aux` 未关联 Token 扣费卡、`other_tools` 说明卡与可折叠的 7 条口径说明。
- 预览与测试用 `CreditTokensPreview.demoJSON` 由真实账本投影生成 6 个代表 SKU（`hy4-preview`、`hy4std`、`deepseek-v4.1-flash`、`glm-5.3-flash`、`hy4free`、`custom-local:ark-code-latest`），其 `summary` 严格等于这 6 张卡片之和，保证演示与单测数值自洽。
- 全部样式使用 `Card`、`theme.font`、`theme.number`、`theme.textColor(...)` 适配 7 套主题与明暗色；不显示任何金额符号。
- 桌宠动作跳转白名单 `PetWindow.swift` 的 `PetAction.tabs` 已同步加入 `"credits"`（满足 `testEveryPanelTabCanBeTheTargetOfAPetAction`）。

### 7.3 测试与验证结果（2026-12-24）

- Python 单测：`tests/test_credit_tokens.py`（12 项，含精确系数还原、积分/百万 Token 综合均价与倒数一致性、`fit_reliable` 门控与低命中月份 `fit_credit_per_1m=null`、免费摊薄积分/百万 Token 下降与无定义 null、无货币键断言、时间分段、BYOK 不进摊薄、`toolResult` 回显隔离、mtime 缓存失效、开关/省资源不读文件、HTTP 鉴权与禁 query 不触发采集）与 `tests/test_year_summary.py` 跨应用模型合并测试。
- 全量 Python 离线回归（`PATH` 避开 Kimi `node` 包装器、使用 Homebrew `python3.14`）：**1,243 项 OK（1 项跳过，0 失败）**。
- Swift 全量测试：**211 项通过、0 失败**（`CreditTokensTests` 覆盖新解析字段、`overallPrice`/`millionTokens`/`freeSavingsRatio`/`monthlyCostBadge` 格式化与方向、demo 自洽、无 `cny/usd/price/¥` 键或符号）。
- 视觉验收：`--tab credits` 在极光浅色、极光深色、霓虹暗色主题下渲染并人工核对截图，三列积分单价表、分段对比表、波动区间与逐月行均无截断或孤字换行；预览渲染 `alerts.txt` 为空。
- 真实接口端到端（线程内绑定独立 `18769` 端口 + 临时 runtime 目录读取真实 `~/.workbuddy/projects`，验证后 `shutdown`/`server_close`）：`GET /v1/credit-tokens` 返回 `200`，`summary.paid_credit_per_1m_overall = 3.3884`、`blended_credit_per_1m_overall = 2.5539`、共 15 个 SKU，`fit_reliable=false` 月份 `fit_credit_per_1m` 均为 `null`；关闭后 18769 端口确认关闭，8769 已安装 App 端口仍可连接未受影响。
