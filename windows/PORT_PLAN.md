# Windows 版移植与验收计划

目标是以 [Gary23333/agent-meter](https://github.com/Gary23333/agent-meter) v0.11.0（提交 `ac547d0`）为对照，完成具备相近功能完整度与视觉质量的 Windows 版本。系统托盘是常驻入口；账户额度与本机账本分别计量。保留原作者 MIT 版权声明，并在仓库、安装包中说明依赖与来源。

> **2026-12-28 v2 对齐改造状态（详见 `CHANGELOG.md` 未发布与 `docs/agent-knowledge/README.md`）**：Windows 后端已改为复用 macOS 的共享 `agent_meter` HTTP 服务（`AgentMeterBackend.exe serve`）；C# 通过 `SharedSnapshotProjection` / `ForecastProjection` 直接消费 `/v1/snapshot/cached`、`POST /v1/refresh` 与价格/活动/预算/同步历史端点，已移除 `windows/compat.py` 投影层。界面导航对齐 macOS 8 页（账户/应用/进程/预测/用量/积分对应/桌宠/收集），新增积分对应、进程（Windows PowerShell CIM 采集）、独立报告窗口、数据状态与省资源窗口、收集册补全、2026 年终总结、预测承诺/新闻/落地校验；同步本地载荷/导入与价格/预算/桌宠偏好已迁 HTTP。**实机验收（2026-12-28）**：已通过用户提供的 Windows 10 实机（SSH 隔离目录）执行 CI 等价步骤：Python 325 项测试、C# 测试、PyInstaller + self-contained 打包、`serve_smoke.py`（含 `/v1/processes`）、隔离刷新与后台/托盘/活动冒烟及演示启动均通过；实机修复了 `build.ps1` 的 `--add-data` 路径、跨平台测试假设与积分格式测试期望。随后通过 RDP 交互桌面会话补齐 C# 凭据管理器测试、`--render-demo`（107 张）、`--navigation-paint-smoke`、`--popup-ui-smoke`、`--pet3d-smoke`（11 张）与 `--webview-smoke`，全部退出码 0。已按用户要求持久安装到 `%LOCALAPPDATA%\Programs\AgentMeter` + 桌面快捷方式；针对实机首次打开无数据的情况补充未登录账户卡片、本机历史累计与「查看全部」入口，卡片详情不再溢出。GitHub Actions 已在 `feat/upgrade-2026-12` 通过 `workflow_dispatch` 全量运行成功（run 52159764273，含 `explorer-tray.ps1`）。已发布 Windows Alpha 55 预发布：`windows-v0.1.0-alpha.55`，便携包 SHA-256 `7b403c44c58e479b5f9269fb92ac9a12dc2dd06d867dc09e02e708bf1346764b`。本文件以下历史验收记录保持原样。

## 下一轮验收重点

1. **复核其他设备上的导航表现。** 已定位并修复正文切页后页头仍停留在旧选项的一种情形。接下来在 200% 和两块不同缩放的显示器上复核，记录面板在哪块屏上打开、是否恰逢刷新，并保留文字重叠或旧高亮出现时的画面。
2. **复核真实账户的刷新。** 首页已经支持按别名定位账户。接着用已授权的来源检查网络变慢、登录过期和额度窗口刚重置时的显示，特别核对上次结果的提示何时消失。
3. **走通最常用的数据路径。** 先选 Codex 和另一个已有授权的常用来源，从打开托盘、手动刷新一直核对到用量导出。额度按服务端同一时间窗口核对，本机 Token 按本机账本核对。README 分别标出已实测、仅有虚构数据验证和待适配的来源。

下一次面向用户的发版优先交付能在托盘里看到的修复，附复现条件、前后画面和验证范围。验证阶段使用 [中文问题反馈](https://github.com/FoxBai/agent-meter-windows/issues/new/choose) 收集版本、屏幕缩放、触发步骤。稳定版仍需覆盖实体设备上的常用操作。

## Alpha 49 在托盘中定位账户

Alpha 48 翻到第二组额度环后，正文还在 Codex；想看某个 MiniMax 账户，需要继续向下找。Alpha 49 把每个额度环连到自己的账户卡。下面左图是从任务栏打开后点击 Kimi 的画面，右图是第二组里点「演示3」后的窄面板。两处均为虚构账户。

| 点击 Kimi | 选择同一服务的不同账户 |
| --- | --- |
| <img src="assets/alpha49-kimi-details.png" width="315" alt="点击 Kimi 后，第一张卡显示 Kimi Code 的 64% 额度和钱包"> | <img src="assets/alpha49-multiple-accounts.png" width="315" alt="第二组的演示3圆环与明细卡都显示 99.9%"> |

四台隔离桌面分别从发布页下载 ZIP、校验并解压，从 Explorer 托盘图标打开。每档都先用鼠标点 Kimi，再按空格选 Codex，最后用 Tab 移回 Kimi 并按 Enter。每次都检查对应卡片是否出现在额度环正下方。随后在七页之间往返，导航纵向偏移均为 0。「用量」与「报告」的切换共抽取 135 帧，均只显示一项高亮。150% 的桌面在程序运行中改为 125%，也能从原图标重新打开。[100%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44990671607) · [125%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44990671679) · [150%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44990671843) · [175%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44990671713)

分批刷新另用受控的窗口测试覆盖。在保持明细展开、保持明细收起两种状态下，先发来「正在读取」的快照，再在等待期间用键盘展开和收起，最后送达完整数据。检查覆盖托盘收到的最新状态、明细内容、阅读位置及键盘焦点。[分批刷新与界面检查](https://github.com/FoxBai/agent-meter-windows/actions/runs/44990319598)

本次另尝试了 200% 缩放。隔离桌面的显示设置只提供 100%、125%、150%、175% 四项，测试在启动程序前结束。200% 和混合缩放双屏均待其他设备验收。[系统提供的缩放选项](https://github.com/FoxBai/agent-meter-windows/actions/runs/44989752453)

## Alpha 48 连续切页实测

Alpha 47 从「账户」切到「用量」时会收起额度环，把整排导航向上移。150% 缩放下，鼠标与原来的目标相距 174 个物理像素。Alpha 48 将导航固定在标题下方，账户页在它下面展示额度环，其余六页直接显示正文。这样保留了短屏上的可用空间，连续点击同一排即可切页。

固定导航后的第一份候选包还暴露出另一个问题。从「账户」切到「应用」时，正文已经出现「应用概览」，标题说明和紫色高亮仍留在账户页。自然画面与强制重绘后的导航相差 3172 个像素。最终实现先把标题和导航一起绘制出来，再重建正文控件。[保留失败画面的构建记录](https://github.com/FoxBai/agent-meter-windows/actions/runs/44986327407)

![同一切页步骤的真实画面。左图正文已是应用，高亮仍在账户。右图正文、说明和高亮都已切到应用。](assets/alpha48-navigation-comparison.png)

这次验收从任务栏的隐藏图标进入，按正序和逆序点击七个页面，对同一页两次进入时的导航截图逐像素比较。随后用左右方向键跨越首尾标签，检查选中项和键盘焦点，再点击刷新，按 Esc 收起并从托盘重新打开。另在「用量」「报告」往返时连续取样高亮，日志保存每次采样的时间和选中项。此检查使用隔离桌面上的演示数据。

从公开下载的 Alpha 48 便携包实测，四档缩放下七页导航的纵向偏移均为 0。对「用量」「报告」的八次切换共截取 138 帧，每帧均只有一项高亮。运行中从 150% 切回 125% 后，用量页也可从原托盘图标重新打开。[100%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44987083441) · [125%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44987083457) · [150%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44987083616) · [175%](https://github.com/FoxBai/agent-meter-windows/actions/runs/44987083539)

| 账户页 | 用量页 |
| --- | --- |
| <img src="assets/screenshot.png" width="325" alt="账户页选中第一个标签，额度环位于导航下方"> | <img src="assets/usage-preview.png" width="325" alt="用量页选中第三个标签，导航保持原位"> |

## Alpha 47 高缩放实测

在 1920 × 1080、Windows 缩放 150% 时，从任务栏通知区域打开面板并点击「用量」。Alpha 46 的弹层仍宽 440 个物理像素，文字随系统放大，导致「1.77M」和「$2.464」的下缘被裁掉。Alpha 47 中弹层按同一比例放大到 660 个物理像素。以下是同一组演示数据的真实窗口截图，可点图查看原始尺寸。

| Alpha 46 · 修复前 | Alpha 47 · 修复后 |
| --- | --- |
| [![旧版用量页，Token 和金额底部被截断](assets/alpha46-usage-150.png)](assets/alpha46-usage-150.png) | [![新版用量页，Token 和金额完整可读](assets/alpha47-usage-150.png)](assets/alpha47-usage-150.png) |

复测顺序为从隐藏图标打开 → 切到用量页 → 按 Esc 收起 → 再次点开 → 将图标设为常驻 → 长按松开 → 再次单击。每档缩放单独启动程序，读回显示器 DPI，截取数字和整条导航。数字底部留白以物理像素计，导航比较收起前后同一区域的像素。

| 从公开发布包实测 | 屏幕分辨率 | 弹层宽度 | Token / 金额底部留白 |
| --- | --- | ---: | ---: |
| [100% · 96 DPI](https://github.com/FoxBai/agent-meter-windows/actions/runs/44937152854) | 1024 × 768 | 440 px | 9 / 5 px |
| [125% · 120 DPI](https://github.com/FoxBai/agent-meter-windows/actions/runs/44937152834) | 1024 × 768 | 550 px | 12 / 8 px |
| [150% · 144 DPI](https://github.com/FoxBai/agent-meter-windows/actions/runs/44937152650) | 1920 × 1080 | 660 px | 14 / 8 px |
| [175% · 168 DPI](https://github.com/FoxBai/agent-meter-windows/actions/runs/44937152725) | 1920 × 1080 | 770 px | 16 / 9 px |

以上四档均通过。Alpha 46 在同一套 150% 检查中两项留白均为 0。另在 Alpha 47 运行期间，将同一块屏幕从 150% 调回 125%，点原图标重开后仍是用量页，弹层宽度调整到 550 px，数字完整。[旧版基线](https://github.com/FoxBai/agent-meter-windows/actions/runs/44936728108) · [运行中改变缩放](https://github.com/FoxBai/agent-meter-windows/actions/runs/44937152650)

隔离机只有一块屏幕，驱动最高提供 1920 × 1080，系统预设缩放最高为 175%。200% 和运行中跨不同缩放的显示器仍待实机验证。此次修复使用 Windows 整体缩放，部分自绘图形在分数倍率下仍有柔化。

## Alpha 46 同数据首屏对照

| macOS 原版 | Windows 托盘 |
| --- | --- |
| <img src="assets/alpha46-mac-account-420.png" width="360" alt="macOS 原版账户首屏"> | <img src="assets/alpha46-windows-account-420.png" width="360" alt="Windows Alpha 46 账户首屏"> |

两列均为 420 × 680。Windows 是隔离桌面上的真实窗口，macOS 图取自原版离线预览顶端的同尺寸区域。两端读取同一组虚构用量，演示时钟按运行日期平移以保留重置间隔。5 小时余量为 73%，7 天余量为 46%，今日 1,426,000 Token，重置卡共 3 张。原版以中文数量单位显示，Windows 保留 M 与 B。此对照验证账户首页的信息位置，真实任务栏与多屏缩放仍需实机复核。[Windows 检查](https://github.com/FoxBai/agent-meter-windows/actions/runs/44927035989) · [原版渲染](https://github.com/FoxBai/agent-meter-windows/actions/runs/44927082918)

## 与 Mac 版逐项对照

| 功能或界面 | Windows 当前状态 | 后续验收 |
| --- | --- | --- |
| 托盘入口、余量与交互 | 无边框弹层、外部点击及 Esc 收起、固定与更多菜单；数字图标可选来源或自动最低余量，过期数据回退；额度环超过四个时分页切换；细滚动轨道独立裁剪并验证拖动 | 实机验证隐藏图标、菜单、圆角阴影、退出清理、多屏和高 DPI；继续打磨小尺寸表现 |
| 账户额度 | Codex 已在本机实测；Kimi 本地服务、Claude Code 凭据、MiniMax 和 DeepSeek API 余额通过模拟测试；已加入默认关闭的 WorkBuddy 独立网页登录及积分查询，主动输入密钥的智谱和火山方舟 Coding Plan 额度，以及独立网页登录的 MiMo 平台余额和套餐（模拟验证） | 验证托盘开关交互及真实 Windows 账户和 WorkBuddy 登录；Qoder 中国区独立网页登录和只读额度已模拟验证，真实登录尚待验收；TRAE 中国区独立登录与只读额度正以模拟数据验证；继续适配即梦及其他原项目来源 |
| 应用和本机消耗 | 多个本地账本、四个统计周期、Token 构成圆环、缓存命中、按应用来源对比、随周期切换的模型排行、趋势及近 24 小时应用活动汇总已接入；额度、本机 Token、活动来源状态按应用汇总，并支持筛选和展开。应用页可见时单独刷新本机活动；Qoder 本机积分独立计量 | 验证真实账本、应用概览、定时刷新、趋势与排行界面；完善客户端路径、项目归因、历史导入和重复计数规则 |
| 模型与计费 | 使用上游内置价格和固定回退汇率，展示逐账本的美元 API 等价估算；支持本机自定义美元价格，日／周预算及异常速度提醒默认关闭 | 验证实际账本、预算提醒和价格编辑界面；移植模型目录同步、更多周期、峰谷与汇率设置 |
| 七套主题与卡片 | 七种配色、连续胶囊导航和服务语义图形已接入；账户页保留双周期仪表，其他页使用紧凑头部。账户时钟可见时按分钟更新。钱包、积分、套餐和 Codex 重置卡到期明细整合进对应卡片；本机汇总和逐日趋势明确未按账户区分 | 对照上游逐套实机检查与完善材质、动效、账户卡片、多账户归因和自适应布局；仍未达到完整视觉一致 |
| 通知与手动领取 | 低额度提醒默认关闭，可在托盘菜单开启并选择 10%、20%、30% 或 50% 阈值；同周期去重和过期快照过滤已做模拟测试；新增独立的 Codex 重置卡到期提醒。每日积分领取已接入 TRAE 签到与 WorkBuddy 已完成任务，只响应用户在窗口点击「立即领取」，没有自动开关、领取时刻或后台定时；打开窗口只读本机账本；结果写入本机 `rewards.json`，本次成功领取后发一条托盘通知。Qoder 因只有 macOS 桌面凭据而明确显示暂不支持 | 实机验证 Windows 通知；继续移植积分和订阅提醒；用真实 TRAE／WorkBuddy 账户验证一次手动领取与失败不重试 |
| 多机同步 | 托盘「多机同步」已接入创建空间、6 位短码加入、配对另一台设备、设备列表、立即同步、移除选中设备和断开本机。协议与 macOS 一致：X25519 配对、HKDF-SHA256、ChaCha20-Poly1305 加密、短码只存哈希、SAS 对照；主密钥存 Windows 凭据管理器，`sync.json` 只存空间／设备／服务地址。仅上传聚合指标，不上传会话或凭据。Python 固定向量、真实本地 `sync_server` 双设备端到端、Swift↔Python 向量和打包后端创建空间／push 已验证 | 真实 Mac↔Windows 双机联调（同一服务、核对 SAS、双向账本合并）；实机点验配对窗口布局、按钮状态与错误提示；离线、删除设备、损坏 store 场景仍需真机验收 |
| 多账号 | MiniMax 最多 5 个账户独立查询；密钥保存在 Windows 凭据管理器，账户列表和查询链路已用模拟数据测试 | 实机验证账户管理窗口和真实账户；扩展其他服务的隔离与切换 |
| 重置预测 | 默认关闭，区分公布值与模型值；新增上游加权中位数、站点范围、明确时间窗口倒计时及最多 40 条历史。超过 48 小时的来源不参加综合预测，时间到点只提示待确认 | 验证真实网站字段变化与界面交互；继续完善原版的承诺摘要、插画和落地验证，不把预测当作个人账户重置 |
| 用量报告与分享 | 已加入本机自然周、自然月的基础报告、Markdown 汇总和随主题切换的 PNG 分享图；深浅两种演示图已检查 | 验证报告与导出界面、真实账本和其他主题；完善内容开关及隐私说明 |
| 收集册和奖章 | 已初步复用上游规则计算本机用量、图片文件和 API 等价估算花费徽章，并提供 5 小时和 7 天额度掉落卡片；额度状态与卡册保存在本机 | 验证真实账本、账户与页面，补充签到、重置卡、创作积分等项目以及动效和分享；提示来源不完整与账本重叠 |
| 桌面宠物 | 已复用上游两套精灵图及五套 3D 形象，接入默认关闭的原生悬浮窗和额度／近期活动状态；弹层可选择形象，并在桌宠显示时同步画面与状态；3D 点击、拖放、刷新及可选视线跟随在隔离构建机验证 | 实机验证透明穿透、拖动、视线、多屏、生命周期、性能和高 DPI；继续移植更多状态与互动 |
| 中文体验与文档 | 中文首页、快速使用、安全和贡献说明正在调整；英文作为辅助 | Windows 新代码的说明与注释以中文为主，保证 README、实际行为及下载版本一致 |

## 当前证据和限制

- [Alpha 49 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.49) 对应提交 `c9f7afe`。便携包 SHA-256 为 `2a40c6422616755128d36370c642f76c59b6ec64640fe3ddb1ca65f04e1ff1ee`。已从 ZIP 单独解压核对程序版本、中文说明、第三方许可，并用虚构数据复核账本、零用量和预算历史。界面检查覆盖分批刷新期间的键盘操作及 94 张演示画面。[Windows 构建与界面检查](https://github.com/FoxBai/agent-meter-windows/actions/runs/44990319598) · [跨平台检查](https://github.com/FoxBai/agent-meter-windows/actions/runs/44990319591)

- [Alpha 48 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.48) 对应提交 `347b0c8`。便携包 SHA-256 为 `c59e63b5e4a9a5d7fe3dddc7ad89dda0a3e197ca35b0b94b14909c4b09bf2d43`。独立解压后已检查版本、虚构账本、零用量、错误价格及预算历史保护。[Windows 构建与界面检查](https://github.com/FoxBai/agent-meter-windows/actions/runs/44986715114) · [跨平台检查](https://github.com/FoxBai/agent-meter-windows/actions/runs/44986715119)

- [Alpha 47 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.47) 对应提交 `65e80e6`，发布包 SHA-256 为 `4cc46c0c5d21dd7db3c1a5b186cf077ac5ac4fe5ea39d311d284522bc4ece5a6`。[Windows 构建](https://github.com/FoxBai/agent-meter-windows/actions/runs/44936713285)与[跨平台检查](https://github.com/FoxBai/agent-meter-windows/actions/runs/44936713231)均已通过。

- [Alpha 46 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.46) 对应提交 `03aa1a4`。380、420 和 440 像素宽的隔离窗口都能在首屏看到今日用量与趋势。键盘展开和收起、焦点恢复、窗口重新显示和快照刷新后的导航均通过检查。已独立解压核对发布包，SHA-256 为 `9df9a32391441043dff79aca73d8b9db92fa39fa31136f3411f6810a1bf830dd`。

- [Alpha 45 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.45) 对应提交 `66618c6`；Windows 构建和跨平台检查通过，托盘弹层、导航重绘、零用量及价格损坏提示在隔离窗口验证。发布包独立解压，用虚构账本核对零用量、无效价格和预算历史保护；真实账本、系统通知、实体设备及高 DPI 仍待验收。SHA-256：`40c05da358aa71e82b009682add8e595980aa0152f8856a149c470e9551cd4eb`。

- [Alpha 44 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.44) 对应提交 `27fdaea`；Windows 构建、导航重绘、托盘弹层与深浅主题窄面板检查通过。四周期排行、费用和匿名名称过滤以虚构账本验证，最终发布包独立解压并核对哈希；真实账本、实体设备及高 DPI 仍待验收。跨平台 Python 与桌宠检查通过，macOS Swift 检查在发布时仍排队。SHA-256：`330cdd9054b9ea473106d8942f246a54f5784defe946b367abfc055cba5c949c`。

- [Alpha 43 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.43) 对应提交 `2af931a`；Windows 构建通过，预算的日／周计算、缺失数据、通知去重、损坏文件保护及深浅窗口使用隔离数据验证。发布包已用独立虚构账本重算并核对哈希；真实账本、系统通知、实体设备及高 DPI 仍待验收。SHA-256：`bef7946bae6444a5c80189902ac59bb7e947de80d46a60ca838e6b984b01a16d`。

- [Alpha 42 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.42) 对应提交 `b8a4d30`；Windows 构建通过，按应用对比的四周期、缺失费用与排序使用模拟账本检查，深色及窄版浅色实际窗口已核对。发布包独立解压与模拟数据验证通过；真实账本及实体设备仍待验收。SHA-256：`8012553626719189951010e1a65300eb91678c84be753cfbfd9f3567c14b9682`。

- [Alpha 41 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.41) 对应提交 `4b742ae`；Windows 构建与托盘启动检查通过，自动隐藏任务栏四方向、副屏和第三方工具栏使用模拟数据验证，首页截图取自隔离 Windows 的实际窗口。发布包独立解压与模拟数据验证通过。真实自动隐藏、多屏和高 DPI 仍待验收。SHA-256：`87def8bc2d84b5fd47a268522f080994dc11c38cdbbbc1e28fd935241e67b558`。

- [Alpha 40 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.40) 对应提交 `c801765`；Windows 构建通过，模拟快慢来源、错误状态、关闭账户后的迟到结果及托盘画面已检查，打包程序在隔离空目录完成完整刷新，发布包独立解压与模拟数据验证通过。真实账户、实体设备及高 DPI 仍待验收。SHA-256：`9347ef6f4d681053624fac371d14704deff667aad38ef9dd5a4940ea157f5a6c`。

- [Alpha 39 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.39) 对应提交 `8d303c4`；Windows 构建、后台唤起、托盘弹层生命周期和真实屏幕绘制检查通过。页面导航、应用筛选及用量周期切换后的画面已用虚构数据核对，发布包独立解压与模拟数据验证通过。真实设备上的新版、高 DPI、多屏及真实新增账户仍待验收。SHA-256：`4af5adc2b0051c18c9080132af54e684d9d6c2a000272d7bd64371c76b923e55`。

- [Alpha 38 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.38) 对应提交 `cb98224`；Windows 和跨平台检查通过。用量双卡片、周期切换、未知费用与窄屏标签在隔离环境检查，深浅截图已核对，便携包独立解压与模拟数据验证通过。真实账本与实体设备仍待验收。SHA-256：`996f4c9beb5b907483fbd378a84eaea3da11b528d9c4a449722725eb5487e03c`。

- [Alpha 37 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.37) 对应提交 `82c7c36`；Windows 和跨平台检查通过。模拟账本的 Token 构成、缓存比例、异常值及缺失状态通过检查，深浅主题和窄弹层截图已核对，便携包独立解压验证通过。真实账本与实体设备仍待验收。SHA-256：`7af19f87106592b3881358319e70eaaa6b15469f33865ff3775bd8195f6d0575`。

- [Alpha 36 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.36) 对应提交 `d461a07`；Windows 和跨平台检查通过。两类桌宠的画面通知、页面同步、隐藏回退及窄弹层截图在隔离环境检查，便携包独立解压与模拟数据验证通过。实体设备的动画性能、透明穿透、多屏与高 DPI 仍待验收。SHA-256：`164e4122bdf2c2d888d972d62ed5cb553e0c0fb2b6d7e88a90f8bb5c8b651aee`。

- [Alpha 35 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.35) 对应提交 `de1ead0`；Windows 和跨平台检查通过。视线跟随默认关闭、旧设置兼容、模拟左右位置及开关界面在隔离环境检查，便携包独立解压与模拟数据验证通过。实体鼠标、多屏、高 DPI 和性能仍待验收。SHA-256：`f72ceb41f23ff10749ccc67b6589af16cbbde4e8186c25621cfff1f0ed954e03`。

- [Alpha 34 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.34) 对应提交 `0a034ca`；Windows 和跨平台检查通过。动作队列顺序、拥塞恢复、四种原版动画状态及画面变化经过隔离检查，便携包独立解压与模拟数据验证通过。真实鼠标交互、透明穿透、高 DPI 和性能仍待验收。SHA-256：`c51f7bd48c4f1e706cd270c7565dff3ffbe7e2b58ee8d11b54cdcbe7665f5902`。

- [Alpha 33 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.33) 对应提交 `25fa1d2`；Windows 和跨平台检查通过。七种主题和窄弹层截图、桌宠选择与开关、横向滚动条和缩放后纵向位置均在隔离构建机检查；便携包独立解压及模拟数据验证通过。实体设备上的桌宠交互、性能、高 DPI 仍待验收。SHA-256：`876162ecf3d35718e47366805f924dce94fa6fb2dbe052c610a1d990d46f4c7c`。

- [Alpha 32 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.32) 对应提交 `0b0433d`；Windows 和跨平台检查通过。五套原版 3D 形象、透明帧、状态变化、外部请求拦截及原生窗口首帧在隔离构建机检查，便携包独立解压及模拟数据验证通过。真实设备的透明穿透、拖动、高 DPI 和性能仍待验收。SHA-256：`c9bbc1869a9638023365d6b25cfb3d6107266ffc8e654036a7ec530aac8d6add`。

- [Alpha 31 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.31) 对应提交 `7b1184d`；Windows 和跨平台检查通过。模拟 PNG 文件的时间统计、重定向保护、图片徽章及隐私投影已检查，便携包隔离解压通过；真实图片目录与实体设备仍待验收。SHA-256：`f807f37c5872f2c027cf44f7a9883d2b1b7f6c59cea4bab2f9f072e9b152c5ef`。

- [Alpha 30 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.30) 对应提交 `6142229`；Windows 和跨平台检查通过。完整与缺失价格的模拟账本、固定汇率、花费徽章界面和独立解压包已检查；真实账本与实体设备仍待验收。SHA-256：`f5fb94375b8e5c6a29f6ab8849feb0a7255957987e16f58101b8101670de7fb7`。

- [Alpha 29 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.29) 对应提交 `dbf6297`；Windows 和跨平台检查通过。保留测试域名用于验证独立 WebView 的模拟请求头捕获、关闭来源和资料清除，模拟账户接口、缺失数据界面和便携包也已检查；真实 TRAE 登录及凭据续取尚待验收。SHA-256：`e2ec785827bf43fd7b92a4b6165cd44d31bf3c6afd144315a526a8aa975dde74`。

- [Alpha 28 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.28) 对应提交 `a5b1af3`；Windows 和跨平台检查通过。Qoder 独立登录资料、Cookie 过滤和模拟账户接口通过隔离测试，账户卡片、多账户分页和刷新菜单演示已检查；真实 Qoder 登录、系统通知、多屏及高 DPI 尚待验收。SHA-256：`4002341fbec7135c18383a862e0906e10b988b2cf5d15c2c456f70ab0df6b15c`。

- [Alpha 27 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.27) 对应提交 `f78bd1d`；Windows 和跨平台检查通过，隔离环境检查了 Qoder 本机积分卡片、缺失记录和窄窗口，便携包通过模拟账本校验；真实 Qoder 本机数据仍待验收。SHA-256：`d6de27ba393dc3a7c752884490399291295fd152c8add894fc6f2e133c4d2e01`。

- [Alpha 26 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.26) 对应提交 `7ce5bdc`；Windows 和跨平台检查通过。独立提醒开关、到期阶段、过期快照和旧设置兼容经过模拟检查，托盘菜单与深色额度环演示已核对；通知实际显示仍待实体设备验收。SHA-256：`ce22f6dfc45dbc5304acde2802592b9eb34c85a0cc371f3ce9a0d12a3aaab7a8`。

- [Alpha 25 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.25) 对应提交 `5a0786e`；Windows 和跨平台检查通过。解压包在隔离的模拟账本中验证了 OpenCode v1/v2 去重、活动汇总和隐私字段，真实 OpenCode 安装仍待验收。SHA-256：`74a539a107125090a8d868ff60e5ca750f7496cde0056fdc6a6539ea9d411a9e`。

- [Alpha 24 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.24) 对应提交 `e9c33e6`；Windows 和跨平台检查通过。提醒阈值、旧设置兼容、过期数据过滤和异步账户结果经过模拟检查，隔离环境菜单演示与便携包校验通过；系统通知显示仍待实体设备验收。SHA-256：`d49ff83bd586bfed0e21efd7b69a847076354bc26c36ac6f1994d6365ed5ce78`。

- Codex 账户额度和本机历史已在开发电脑上读取；Codex 累计 Token 与原始记录独立重算一致。WorkBuddy 和 ZCode 今日及累计账本也与独立重算一致；不代表其他账户或版本均已验证。
- Kimi、OpenCode、MiniMax Code、MiMo Code、DevEco 和 Qoder CN 的新增读取器目前以模拟数据验证为主。Kimi 账户通过模拟本地服务测试；Claude Code 账户使用模拟本地凭据及模拟接口响应测试；两者均尚无真实 Windows 账户验收。OpenCode v2 助手消息和近期活动经过模拟测试；压缩记录和无法识别的数据标记不完整，真实账本仍待验收。
- 真实大账本首次扫描约 91 秒，同一进程内第二次约 1.3 秒；缓存只保存在内存，文件变化会重新读取。测试结果只适用于本机数据规模。
- GitHub Windows 运行器已构建便携包并通过隔离数据和程序启动检查；开发电脑也验证了解压启动。完整托盘交互与另一台独立实体电脑尚未验证。
- 此前公开的 [Alpha 7 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.7) 并非完整移植，尚未代码签名。该包对应提交 `033d7b9`；Windows 构建和跨平台检查通过，解压包已用隔离账本验证价格、活动汇总隐私、徽章与卡片、账户开关、DeepSeek 默认关闭和预测缓存，卡册展开与桌宠窗口在隔离构建机完成基础检查。主题、通知、完整托盘交互和真实新增账户仍待实机验收。
- [Alpha 8 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.8) 对应提交 `1e34c58`；独立构建机以虚构 Cookie 验证 WebView2 资料读取和清除，安装包通过隔离数据检查。WorkBuddy 真实登录尚未验证。
- [Alpha 9 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.9) 对应提交 `dfb9233`；构建与隔离数据检查通过，已检查账户卡片的深色、浅色和窄窗口演示图，真实设备仍需验收。
- [Alpha 10 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.10) 对应提交 `5be3690`；账户卡片的本机汇总、30 日曲线和滚动演示已检查，安装包通过隔离账本和隐私字段检查。
- [Alpha 11 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.11) 对应提交 `1067f97`；应用概览的筛选和展开在隔离构建机通过基础检查，深浅色和窄窗口演示已检查，实体设备仍需验收。
- [Alpha 12 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.12) 对应提交 `68d9010`；活动刷新条件、打包后的隔离数据读取和隐私字段过滤已检查，界面定时交互和资源占用仍需实机验收。
- 主分支提交 `9b8b412` 后，在隔离 Windows 构建机用虚构数据验证了活动刷新触发、间隔、切换页面取消、隐藏时停止及重新打开后恢复；实体设备上的定时器和资源占用仍需验收。
- [Alpha 13 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.13) 对应提交 `dc8d948`。Windows 构建与跨平台检查通过；隔离 Windows 构建机检查了弹层固定、菜单保护、子窗口保护、失焦收起、Esc 和翻页键，生成 59 张虚构数据预览，主要深浅主题、窄窗口和菜单已检查。ZIP 独立解压验证了本机账本、隐私字段、账户开关、卡册和预测合并／历史／缓存。真实任务栏、多屏、高 DPI、窗口阴影及真实新增账户仍未完成实机验收。

- [Alpha 14 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.14) 对应提交 `859e948`。Windows 与跨平台检查通过；隔离 Windows 构建机验证了托盘来源反复切换、图标克隆与释放、细轨道拖动、重置卡展开和收起。生成 63 张虚构数据预览，七种账户主题、深浅色到期状态、主要页面和图标尺寸已检查。最终 ZIP 独立解压验证通过，SHA-256 为 `120044d0b297632498ed9b62f81a662965251f4e1c8f603a551b210ede92e26f`。真实新增账户与多屏、高 DPI、隐藏图标区仍需实体设备验收。

- [Alpha 15 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.15) 对应提交 `ebe7419`。Windows 构建及跨平台检查通过；结构化本机 Token 汇总导出通过虚构数据隐私、未知值和零值检查。隔离 Windows 构建机生成 64 张演示预览，已查看窄面板导出入口；ZIP 独立解压并验证历史、隐私字段、卡册及预测缓存。SHA-256：`6fb3301b108a8d640d6b46c4334c488558fc505a79d58ff69bb1549de2a2e393`。真实保存对话框及实体设备验收仍待完成。

- [Alpha 16 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.16) 对应提交 `44180cb`；四周期切换、偏好、分周期费用与主题图表通过隔离检查。Windows 和跨平台检查通过；ZIP 独立解压验证通过，SHA-256：`9bfe8176501d200343415534ca2906e5dbc92e14626b80b899f4955998154f6d`。真实账户与多屏、高 DPI 仍需实体设备验收。

- [Alpha 17 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.17) 对应提交 `e11aff9`。自然日对照、跨月及零值边界通过测试，深浅主题和窄弹层演示已检查，ZIP 独立解压校验通过。Windows 构建和跨平台 Python、桌宠检查通过，该次 macOS Swift 检查因后续提交取消，Alpha 18 跨平台检查通过；真实设备验收仍未完成。SHA-256：`37c157d0d12421b49dbabf9eed3c9baf17dd04bc9f2f9dd8d3931987897703ce`。

- [Alpha 18 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.18) 对应提交 `2a10554`。Windows 构建、隔离注册表启停和后台启动检查通过，ZIP 独立解压校验通过。跨平台 Python、桌宠及 macOS Swift 检查通过；实体设备上的登录启动、多屏与高 DPI 仍需验收。SHA-256：`e9ba169d8a78f75025397e90546b2210fdae52c8e6455edd5a2f815e45256aea`。

- [Alpha 19 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.19) 对应提交 `fe0756d`。Windows 和跨平台检查通过；智谱密钥、固定接口、余额类型、托盘、提醒和无密钥状态以模拟数据验证，账户和设置窗口预览已检查；ZIP 独立解压验证通过。真实智谱账户、多屏及高 DPI 尚待实体设备验收。SHA-256：`6b500bf2922ae74cdc6b6e477f90fef99f11ac15e3cb1aef32c7655761f08280`。

- [Alpha 20 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.20) 对应提交 `ffe827c`。同周期费用汇总、未知值与免费价格通过检查；深浅主题、窄弹层和圆角导出按钮实渲染已检查。Windows 与跨平台检查通过，ZIP 独立解压验证通过。SHA-256：`e80f6b648aa8ff7bb6d4221c9c926f60d36cfe5ee1706956a32c433fd555e9a1`。真实新增账户、多屏与高 DPI 仍需实体设备验收。

- [Alpha 21 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.21) 对应提交 `1085ebe`。Windows 与跨平台检查通过；火山方舟签名、缺失凭据离线、窗口及额度展示以模拟数据验证，ZIP 独立解压通过。SHA-256：`8ba09f77d9aab6512fb12fbd8cc8469dc71281d225bec13afc13f2ca44b636d7`。真实账户及权限、多屏和高 DPI 尚待实体设备验收。

- [Alpha 22 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.22) 对应提交 `e8fd83c`。Windows 与跨平台检查通过；胶囊筛选、重置卡和收藏展开在隔离构建机检查，深浅主题圆角实渲染已核对，ZIP 独立解压通过。SHA-256：`3895d9596ddbc7b2e0a974af3d868f65008200bdc67522106769fec74bce74ea`。真实账户、多屏与高 DPI 仍需实体设备验收。

- 此前公开的 [Alpha 23 预览版](https://github.com/FoxBai/agent-meter-windows/releases/tag/windows-v0.1.0-alpha.23) 对应提交 `1bcb8f4`。Windows 和跨平台检查通过；MiMo Cookie 过滤、独立 WebView2 资料、模拟接口与错误状态已检查，账户和登录窗口预览已核对，ZIP 独立解压通过。SHA-256：`9f1da5f30b1899e6f14707bf5de77ff24a1012c026225d073b6bbce2f47268dc`。真实小米登录和账户、多屏及高 DPI 尚待实体设备验收。

## 安全与数据边界

托盘弹层的交互与视觉约定见 [Windows 托盘弹层设计](DESIGN.md)。

读取用量只应访问对应的本机账本和已授权账户接口；凭据、对话、账户快照和真实截图不得进入日志、测试夹具或公开仓库。缺失不等于零，不同服务的积分不混算，本机历史不等于账户总量。涉及联网、登录、导出、手动领取和桌宠分享时，分别说明数据来源、写操作和用户控制方式。

