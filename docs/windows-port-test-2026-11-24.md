# Windows 版实机可用性测试（2026-11-24）

测试对象：`feat/windows-port` 分支（worktree `.claude/worktrees/windows-port`，提交 `f14c715`，Alpha 45）。
测试设备：DESKTOP-IU3NI7E（在线 Windows 设备），代码经打包传输部署到 `C:\Users\Kaitian\Downloads\02-开发代码\agent-meter-windows`。
分两轮：第一轮 SAC 强制模式下测数据层与构建；用户关闭 SAC 后第二轮补完 C# 测试执行与 UI 实机验证。

## 测试环境

- Windows 11 专业版 25H2，build 26200（文档标注的开发验证环境为 26300）；**显示缩放 150%（AppliedDPI=144）**。
- 第一轮 Smart App Control（SAC）强制模式（`VerifiedAndReputablePolicyState=1`）；第二轮用户已关闭（状态 0）。
- Python 3.13.18（本机可用解释器为豆包内置运行时）；`.venv-win` 按 `windows/requirements.txt` 装齐。
- .NET SDK 9.0.311（不在 PATH，临时前置）；已装 .NET 8.0.24 桌面运行时与 targeting pack。
- WebView2 Runtime 158.0.4370.33 已安装。
- 本机已安装 WorkBuddy、OpenCode 等 Agent 工具，具备真实本机账本；无 Codex/Kimi/Claude 登录态。

## 结果总览

| 项目 | 第一轮（SAC 开） | 第二轮（SAC 关） |
| --- | --- | --- |
| Python 采集层测试（test.ps1 unittest 部分） | 280 项通过，1 项按设计跳过 | 同左，复跑确认 |
| C# 测试工程（AccountPreferences.Tests） | 编译通过，运行被 SAC 拦截 | **6 组检查全部通过**（账户附加信息/重置卡/托盘来源与图标、结构化导出、每日积分手动领取与通知、多机同步、登录启动隔离、账户/面板/主题/价格/提醒/报告/桌宠基础） |
| PyInstaller 后端打包 + .NET 8 自包含发布 | 成功（NuGet 换华为云镜像，见环境记录） | 产物沿用 |
| 后端真实采集（源码直跑与打包 exe） | 通过，数据逐位一致 | 打包 exe 作为 UI 子进程正常唤起（`--history-worker`） |
| 导航绘制冒烟 `--navigation-paint-smoke` | 被 SAC 拦截 | **部分通过**：账户/应用/用量页真实鼠标点击切换、周期与筛选切换、窄弹层用量对比、440px 模型排行数值均过；**150% DPI 下 380px 窄弹层模型排行文本适配断言失败**（「窄弹层模型名称或来源名称显示不完整」），后续主题/预算等检查未执行到 |
| 3D 桌宠冒烟 `--pet3d-smoke` | 被 SAC 拦截 | **全部通过**：gauge/cat/bot/tibo/blob 五套形象透明与动画像素、网络隔离、cat 拖起/放下/点击/刷新动作、左右视线跟随与关闭跟随、原生 3D 悬浮窗首帧、精灵图桌宠帧通知 |
| 真实数据窗口模式 `--window` | 被 SAC 拦截 | **通过**，见下节与截图 |
| 桌面桌宠「显示」 | — | 点击后创建 240×240 可见悬浮窗（窗口枚举确认）；渲染正确性由 pet3d 冒烟覆盖 |

## 真实数据核对（UI ↔ 后端逐位一致）

`--local-only` 发现 12 个应用账本位，2 个有真实数据、10 个按固定错误码报不可用（未当作零）：

- **WorkBuddy**：累计 796 请求 / 82,562,801 tokens；近 30 天 64 请求 / 9,672,668 tokens；今日 0。峰谷拆分与缓存命中率 97.2% 正常。
- **OpenCode**：累计 113 请求 / 8,761,832 tokens，缓存命中率 98.7%。

UI「用量」页切到「全部」后实测显示：累计 Token 总量 91.32M（= 82,562,801 + 8,761,832）、API 等价估算 $1.7914、缓存命中 97.3%、按应用 WorkBuddy 82.5M / OpenCode 8.76M——与后端采集逐位一致。「今日」页正确显示 0 与「2 个账本相加」。账户页 Codex 卡正确提示「未找到 Codex；请安装并登录后刷新」；应用页数据覆盖提示「部分来源不完整」、各应用「今日未提供/未找到记录」；桌宠页麻薯静态预览与「额度未知 · 等待数据 · 静态预览」提示正确，形象选择（麻薯/比特/量量等）可用。

截图（150% DPI 实机）：`windows-test-2026-11-24/real-accounts.png`、`real-usage-all.png`、`real-pet.png`。

## 发现的问题

### 1. SAC 强制模式下未签名构建不可用（第一轮，环境级）

- 本地编译的测试 exe/DLL、发布的 `AgentMeter.Windows.exe` 均被 CodeIntegrity 3077 拦截（0x800711C7）。
- PyInstaller 后端 exe 按哈希走云端信誉、判定不稳定：同一源码一次构建放行并采集成功，`--clean` 重建后即被拦。
- 预览版未签名（OVERVIEW 已注明）。**建议 Win 发布链路补 Authenticode 签名**，对齐 macOS 的签名/公证；在此之前 SAC 强制模式机器应视为不支持环境并在 FAQ 注明。

### 2. 150% DPI 布局缺陷（第二轮，产品级，可复现）

- 导航冒烟在 380px 窄弹层模型排行处断言失败：`ModelRankingView.cs` 的列宽为固定像素（tokens 64 / cost 64 / source 54），不随 DPI 缩放后的字体度量，模型名文本宽度超出标签宽度。
- 实机截图同类现象：用量页累计总量「91.32...」、构成图例「2.4... / 578... / 88....」被 AutoEllipsis 截断；各页头部副标题（如「本机账本 · Token 与模型」）上半被裁切/重叠。
- 数据本身正确，属显示层降级；文档已把「多屏与高 DPI」列为待验收项，本轮给出首个实机证据。建议布局常量按 `DeviceDpi` 缩放或改用 TableLayoutPanel/自动度量。
- 冒烟因此中断，七主题高亮、加载态、预算进度与预算对话框校验等后续检查本轮未执行到（其逻辑已被 C# 单元测试覆盖）。

## 环境绕过记录（仅测试机，未改仓库源码）

- NuGet：系统代理 127.0.0.1:7897 对 nuget.org TLS 握手异常（直连正常）；测试机副本根目录加 `NuGet.config` 用华为云镜像后还原成功。
- dotnet 不在 PATH：命令临时前置 `C:\Program Files\dotnet`。
- `--rewards-status` 需 stdin 传请求 JSON（空 `{}` 即可），缺 stdin 会阻塞等待。
- 截图/点击需先 `SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2)`，否则 150% 下坐标被虚拟化、截到错误区域。
- 打包缺 `Python-LICENSE.txt`：本机 Python 为内置运行时、根目录无 LICENSE.txt，属环境差异，独立安装 Python 不受影响。

## 未验证项

- 真实账户查询（需 Codex/Kimi/Claude 登录态）、WorkBuddy/MiMo/Qoder/TRAE 应用内登录、真实双机同步、Windows 通知实际弹出、登录启动注册表项实机生效。
- 100% DPI 下的完整导航冒烟（本机 150%，失败点之后的检查未执行到；可在 100% DPI 机器或 CI 复跑确认全绿）。
- 托盘图标数字的实机目视（逻辑已由 C# 测试覆盖）。

## 复现入口

```powershell
cd C:\Users\Kaitian\Downloads\02-开发代码\agent-meter-windows
$env:Path = 'C:\Program Files\dotnet;' + $env:Path
powershell -NoProfile -ExecutionPolicy Bypass -File windows\test.ps1   # SAC 关闭后全绿
.\windows\dist\AgentMeter\AgentMeter.Windows.exe --navigation-paint-smoke <out>  # 150% DPI 下窄弹层模型排行断言失败
.\windows\dist\AgentMeter\AgentMeter.Windows.exe --pet3d-smoke <out>   # 全过
.\windows\dist\AgentMeter\AgentMeter.Windows.exe --window              # 真实数据窗口
.\windows\dist\AgentMeter\AgentMeter.Windows.exe --render-demo <out>   # 离屏渲染 7 主题×7 页（无需前台焦点，DPI 验证首选）
```

## 第三轮：高 DPI UI 重构（彻底优化）

用户反馈 Win 版界面在 150% 缩放下「极其丑」：用量数字被省略号截断（`1.…` / `$0.…`）、头部副标题裁切、模型排行列宽溢出。本轮根治该问题并统一排版，保留现有七套主题配色不变。

### 根因

字体用磅值（point），GDI 会随 DPI 自动放大；但布局坐标与控件尺寸写死像素、不随 DPI 缩放。150%（DeviceDpi=144）下文字放大 1.5 倍而容器仍是 96dpi 尺寸，于是溢出、截断、错位。第二轮导航冒烟在 150% 下的模型排行断言失败即此因。

### 方案

- 新增 `windows/AgentMeter.Windows/UiScale.cs`：统一缩放因子 `Factor = DeviceDpi / 96`，提供 `S/P/Sz/Pad/Rect` 助手。布局像素一律以 96dpi 逻辑值书写，仅在赋给控件边界（Location/Size/Bounds/Padding）时缩放一次；内部累加变量保持逻辑值。`Program` 构造早期 `UiScale.SetFromDpi(DeviceDpi)`。
- 因 100 个 .cs 手工不现实，用三个 Python 变换脚本批量转换（构造器 `new Point/Size/Rectangle/Padding`、对象初始化器标量、含物理读的 resize 行字面偏移），共约 650 处；再手工修复变换引入的双重缩放（物理 `ClientSize` 派生宽度被再缩放）、逻辑累加器误缩放、精灵像素空间（`PetPage.AlphaBounds`）与原生窗口物理尺寸（`PetWindow.NativeSize`）误缩放、`PanelPlacement` 屏幕放置助手还原为物理像素等。
- 图像输出/原生文件（ShareCardRenderer、TrayIndicatorIcon、Pet3dRenderer、SpritePet 等）排除在变换外。

### 验证

- `dotnet build` / `publish` 0 错；C# 六组单测全部通过（测试工程补链 `UiScale.cs`）。
- `--render-demo` 离屏渲染（DrawToBitmap，不依赖前台焦点）在 150% 下产出 **7 主题 × 7 页共 54 张**，逐一目视：账户/应用/用量/报告/预测/桌宠/收集各页副标题完整、卡片对齐、数字无截断、七标签紧凑不溢出；浅色瓷白主题同样正确缩放。
- 账户页真实数据实机截图（150%）确认窗口缩放至约 682×1076、副标题「账户额度与本机消耗」与状态栏完整。

### 前后对比

| 页面 | 修复前（150%） | 修复后（150%） |
| --- | --- | --- |
| 用量 | 数字省略号截断、副标题裁切（`windows-test-2026-11-24/real-usage-all.png`） | `1.77M` / `$2.464` 完整、环图图例齐全（`windows-test-2026-11-24/dpi-after-usage.png`） |
| 账户 | 副标题裁切（`real-accounts.png`） | 副标题/卡片/状态栏完整（`dpi-after-accounts.png`） |
| 桌宠 | 副标题裁切（`real-pet.png`） | 精灵正确缩放、形象选择齐全（`dpi-after-pet.png`） |

### 残留与说明

- 用量环中心「缓存命中」小字略压环底（UsageCompositionRing 既有绘制设计，纯装饰、不影响读数），未在本轮改动。
- 真实数据用量页的实机切页截图受「合成点击需目标真正前台、后台 SetForegroundWindow 静默失败」限制未取得，改以离屏渲染验证（机制与实机一致）。
- 改动范围：33 个视图/对话框 .cs + 新增 `UiScale.cs` + 测试工程 csproj，已同步回 worktree `feat/windows-port`。Win 侧 dist 已重 publish（self-contained win-x64）。