using System.Drawing;
using System.Globalization;
using System.Text.Json;

using static AgentMeter.Windows.UiScale;

namespace AgentMeter.Windows;

/// <summary>进程页：只列出由 harness 启动的进程（Windows 通过 PowerShell CIM 采集进程表）。</summary>
internal sealed partial class MeterWindow
{
    readonly System.Windows.Forms.Timer processesTimer = new();
    string? processesJson;
    string? processesError;
    bool processesLoading;
    DateTime processesLoadedAt = DateTime.MinValue;

    const string ProcessDemoJson = """
    {"schema_version":1,"generated_at":{"epoch_seconds":1800000000},"scope":"harness_spawned_only","platform":"darwin","status":"available","reason":null,
     "totals":{"harness_count":1,"process_count":2,"cpu_percent":14.2,"rss_bytes":314572800},
     "harnesses":[{"app":"claude","label":"Claude Code","pid":4200,"alive":true,"uptime_seconds":3720,"started_at":{"epoch_seconds":1799996280},"project_path":null,"project_alias":"agent-meter","process_count":2,"cpu_percent":14.2,"rss_bytes":314572800,"truncated":false,
      "processes":[
       {"pid":4210,"ppid":4200,"depth":1,"name":"bash","command":"bash -lc npm test","kind":"test","state":"S","cpu_percent":3.1,"rss_bytes":20971520,"uptime_seconds":1800,"started_at":{"epoch_seconds":1799998200},"ports":[],"orphaned":false,"core":false},
       {"pid":4220,"ppid":4210,"depth":2,"name":"node","command":"node ./node_modules/.bin/vitest","kind":"test","state":"S","cpu_percent":11.1,"rss_bytes":293601280,"uptime_seconds":1790,"started_at":{"epoch_seconds":1799998210},"ports":[5173],"orphaned":false,"core":false}]}],
     "notes":["only_harness_descendants","no_environment_read","read_only_no_signals"]}
    """;

    async Task RefreshProcessesAsync(bool force = false)
    {
        if (demo)
        {
            processesJson = ProcessDemoJson; processesError = null; processesLoadedAt = DateTime.UtcNow;
            if (view == View.Processes && lastSnapshot is not null) ReRenderCurrentPage();
            return;
        }
        if (view != View.Processes || !Visible || processesLoading) return;
        if (!force && DateTime.UtcNow - processesLoadedAt < TimeSpan.FromSeconds(2)) return;
        processesLoading = true; processesError = null;
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(25));
            var client = await EnsureBackendAsync(timeout.Token);
            processesJson = await client.GetAsync("/v1/processes", timeout.Token, 20);
            processesLoadedAt = DateTime.UtcNow;
            processesError = null;
        }
        catch (Exception ex) when (!shutdown.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or JsonException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            processesError = ex switch
            {
                BackendException backend => "本机后端返回错误（" + backend.StatusCode + "）",
                TimeoutException => "读取超时，请稍后重试",
                OperationCanceledException => "读取已取消",
                _ => "无法读取进程表，请稍后重试"
            };
        }
        finally
        {
            processesLoading = false;
            if (!IsDisposed && !Disposing && view == View.Processes && lastSnapshot is not null) ReRenderCurrentPage();
        }
    }

    static string ProcessCpu(double value) => value.ToString("0.0", CultureInfo.InvariantCulture) + "%";
    static string ProcessMemory(double bytes)
    {
        double mb = Math.Max(0, bytes) / (1024 * 1024);
        return mb >= 1024 ? (mb / 1024).ToString("0.00", CultureInfo.InvariantCulture) + " GB"
            : mb.ToString("0", CultureInfo.InvariantCulture) + " MB";
    }
    static string ProcessUptime(long? seconds)
    {
        long s = Math.Max(0, seconds ?? 0);
        if (s >= 3600) return (s / 3600) + " 小时 " + (s % 3600 / 60) + " 分";
        if (s >= 60) return (s / 60) + " 分 " + (s % 60) + " 秒";
        return s + " 秒";
    }

    void AddProcessStat(TableLayoutPanel grid, string label, string value, int column)
    {
        var box = new RoundedCard(theme) { Dock = DockStyle.Fill, Margin = Pad(column == 0 ? 0 : 4, 0, column == 3 ? 0 : 4, 0), BackColor = Card };
        var valueLabel = new Label
        {
            Text = value, AutoSize = false, TextAlign = ContentAlignment.MiddleCenter, Height = S(26),
            Font = new Font(Font.FontFamily, 12F, FontStyle.Bold), ForeColor = Primary, Location = P(4, 8)
        };
        var title = new Label
        {
            Text = label, AutoSize = false, TextAlign = ContentAlignment.MiddleCenter, Height = S(16),
            Font = new Font(Font.FontFamily, 8F), ForeColor = Muted, Location = P(4, 36)
        };
        box.Resize += (_, _) => { valueLabel.Width = title.Width = Math.Max(S(0), box.ClientSize.Width - S(8)); };
        box.Controls.AddRange([valueLabel, title]);
        StyleCard(box);
        grid.Controls.Add(box, column, 0);
    }

    void AddProcessesPage()
    {
        AddHeading("进程", "只列出由 harness 启动的进程 · CPU、内存、监听端口 · 命令行已脱敏");
        var reload = new RoundedActionButton(theme)
        {
            Name = "processes-reload", Text = processesLoading ? "正在读取…" : "刷新进程表",
            Height = S(40), Margin = Pad(0, 0, 0, 12), ForeColor = Primary, Enabled = !processesLoading
        };
        reload.FlatAppearance.BorderColor = theme.Border;
        reload.Click += (_, _) => _ = RefreshProcessesAsync(force: true);
        content.Controls.Add(reload);
        if (processesLoading && processesJson is null)
        {
            AddCard("进程星图", "正在读取 harness 的进程…", "只读进程表，不触发采集", null);
            return;
        }
        if (processesError is not null && processesJson is null)
        {
            AddCard("进程星图", "无法读取进程表", processesError, null);
            return;
        }
        if (processesJson is null)
        {
            AddCard("进程星图", "尚未读取进程表", "点击「刷新进程表」查看 harness 启动的进程", null);
            return;
        }
        JsonDocument document;
        try { document = JsonDocument.Parse(processesJson); }
        catch (JsonException)
        {
            AddCard("进程星图", "无法读取进程表", "数据格式无法解析", null);
            return;
        }
        using (document)
        {
            var root = document.RootElement;
            string status = GetString(root, "status", "");
            string reason = GetString(root, "reason", "");
            if (status == "unsupported_platform")
            {
                AddCard("进程监控", "当前平台暂不支持",
                    "进程监控目前支持 macOS、Linux 与 Windows；当前平台不在支持列表时共享后端会明确返回「unsupported_platform」，不会伪造进程数据。", null);
                AddCreditWrappedCard("说明", "只读：只显示 harness 进程树里的进程，不读取环境变量、输出或文件，命令行已脱敏；这里不提供结束进程。", "processes-footnote");
                return;
            }
            if (status != "available")
            {
                AddCard("进程星图", status == "unavailable" ? "无法读取进程表" : "进程表暂不可用",
                    string.IsNullOrEmpty(reason) ? "原因未知" : "原因：" + reason, null);
                return;
            }
            var totals = GetValue(root, "totals");
            var grid = new TableLayoutPanel
            {
                Name = "processes-summary", ColumnCount = 4, RowCount = 1, Height = S(72),
                Margin = Pad(0, 0, 0, 12), BackColor = Background
            };
            for (int i = 0; i < 4; i++) grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            AddProcessStat(grid, "Harness", (GetNumber(totals, "harness_count") ?? 0).ToString("0", CultureInfo.InvariantCulture), 0);
            AddProcessStat(grid, "进程", (GetNumber(totals, "process_count") ?? 0).ToString("0", CultureInfo.InvariantCulture), 1);
            AddProcessStat(grid, "CPU", ProcessCpu(GetNumber(totals, "cpu_percent") ?? 0), 2);
            AddProcessStat(grid, "内存", ProcessMemory(GetNumber(totals, "rss_bytes") ?? 0), 3);
            content.Controls.Add(grid);

            var harnesses = GetValue(root, "harnesses");
            if (harnesses.ValueKind != JsonValueKind.Array || harnesses.GetArrayLength() == 0)
            {
                AddCard("没有 harness 在运行", "启动 Claude Code、Codex、Kimi Code 等之后，它们启动的 shell、构建、开发服务器和 MCP 服务会出现在这里。",
                    "未发现由 harness 启动的进程", null);
            }
            else
            {
                foreach (var group in harnesses.EnumerateArray())
                {
                    if (group.ValueKind != JsonValueKind.Object) continue;
                    string label = GetString(group, "label", "Harness");
                    bool alive = GetValue(group, "alive").ValueKind == JsonValueKind.True;
                    var box = new RoundedCard(theme, theme.Accent) { BackColor = Card, Margin = Pad(0, 0, 0, 12) };
                    int top = 12;
                    var titleLabel = new Label
                    {
                        Text = label + (alive ? "" : " · 遗留进程"), AutoSize = true,
                        Font = new Font(Font.FontFamily, 10F, FontStyle.Bold), ForeColor = alive ? Primary : Muted,
                        Location = P(16, top)
                    };
                    var state = new Label
                    {
                        Text = alive ? "运行中" : "harness 已退出", AutoSize = false, AutoEllipsis = true,
                        Height = S(20), TextAlign = ContentAlignment.MiddleRight,
                        Font = new Font(Font.FontFamily, 8F, FontStyle.Bold), ForeColor = alive ? theme.Accent : Muted,
                        Location = P(220, top + 2)
                    };
                    box.Resize += (_, _) => { state.Width = Math.Max(S(80), S(130)); state.Left = Math.Max(S(120), box.ClientSize.Width - state.Width - S(16)); };
                    box.Controls.AddRange([titleLabel, state]);
                    top += 24;
                    var subtitleParts = new List<string>();
                    string alias = GetString(group, "project_alias", "");
                    if (alias.Length > 0) subtitleParts.Add(alias);
                    if (GetNumber(group, "uptime_seconds") is double uptime) subtitleParts.Add((alive ? "已运行 " : "最久 ") + ProcessUptime((long)uptime));
                    if (GetNumber(group, "pid") is double pid) subtitleParts.Add("PID " + pid.ToString("0", CultureInfo.InvariantCulture));
                    string summary = string.Join(" · ", subtitleParts);
                    if (summary.Length > 0)
                    {
                        var sub = new Label { Text = summary, AutoSize = false, AutoEllipsis = true, Height = S(18), Font = new Font(Font.FontFamily, 8.5F), ForeColor = Muted, Location = P(16, top) };
                        box.Resize += (_, _) => sub.Width = Math.Max(S(0), box.ClientSize.Width - S(32));
                        box.Controls.Add(sub);
                        top += 22;
                    }
                    var metrics = new Label
                    {
                        Text = "进程 " + ((GetNumber(group, "process_count") ?? 0)).ToString("0", CultureInfo.InvariantCulture) +
                               " · CPU " + ProcessCpu(GetNumber(group, "cpu_percent") ?? 0) +
                               " · 内存 " + ProcessMemory(GetNumber(group, "rss_bytes") ?? 0),
                        AutoSize = false, AutoEllipsis = true, Height = S(18), Font = new Font(Font.FontFamily, 8.5F, FontStyle.Bold),
                        ForeColor = Primary, Location = P(16, top)
                    };
                    box.Resize += (_, _) => metrics.Width = Math.Max(S(0), box.ClientSize.Width - S(32));
                    box.Controls.Add(metrics);
                    top += 24;

                    var rows = GetValue(group, "processes");
                    int count = rows.ValueKind == JsonValueKind.Array ? rows.GetArrayLength() : 0;
                    if (count == 0)
                    {
                        var empty = new Label
                        {
                            Text = alive ? "它现在没有启动任何进程" : "没有遗留进程", AutoSize = true,
                            Font = new Font(Font.FontFamily, 8.5F), ForeColor = Muted, Location = P(16, top)
                        };
                        box.Controls.Add(empty);
                        top += 22;
                    }
                    else
                    {
                        int shown = 0;
                        foreach (var row in rows.EnumerateArray())
                        {
                            if (shown++ >= 15) break;
                            if (row.ValueKind != JsonValueKind.Object) continue;
                            int depth = Math.Clamp((int)(GetNumber(row, "depth") ?? 1), 1, 5);
                            int indent = S(16) + (depth - 1) * S(10);
                            string name = GetString(row, "name", "process");
                            string command = GetString(row, "command", "");
                            var ports = GetValue(row, "ports");
                            var portText = new List<string>();
                            if (ports.ValueKind == JsonValueKind.Array)
                                foreach (var port in ports.EnumerateArray())
                                    if (port.ValueKind == JsonValueKind.Number && port.TryGetInt32(out int number)) portText.Add(":" + number);
                            string line = name + (portText.Count > 0 ? "  " + string.Join(" ", portText.Take(3)) : "");
                            var nameLabel = new Label
                            {
                                Text = line, AutoSize = false, AutoEllipsis = true, Height = S(18),
                                Font = new Font(Font.FontFamily, 9F, FontStyle.Bold), ForeColor = Primary, Location = P(indent, top)
                            };
                            string rightText = ProcessCpu(GetNumber(row, "cpu_percent") ?? 0) + "  " + ProcessMemory(GetNumber(row, "rss_bytes") ?? 0) +
                                               "  " + ProcessUptime((long?)(GetNumber(row, "uptime_seconds") ?? 0));
                            var rightLabel = new Label
                            {
                                Text = rightText, AutoSize = false, AutoEllipsis = true, Height = S(18), TextAlign = ContentAlignment.MiddleRight,
                                Font = new Font(Font.FontFamily, 8F), ForeColor = Muted, Location = P(200, top)
                            };
                            box.Resize += (_, _) =>
                            {
                                rightLabel.Width = Math.Max(S(110), box.ClientSize.Width / 2 - S(16));
                                rightLabel.Left = Math.Max(S(140), box.ClientSize.Width - rightLabel.Width - S(16));
                                nameLabel.Width = Math.Max(S(60), rightLabel.Left - nameLabel.Left - S(6));
                            };
                            box.Controls.AddRange([nameLabel, rightLabel]);
                            top += 20;
                            if (command.Length > 0 && command != name)
                            {
                                var cmdLabel = new Label
                                {
                                    Text = command, AutoSize = false, AutoEllipsis = true, Height = S(16),
                                    Font = new Font(Font.FontFamily, 7.5F), ForeColor = Muted, Location = P(indent + S(8), top)
                                };
                                box.Resize += (_, _) => cmdLabel.Width = Math.Max(S(60), box.ClientSize.Width - cmdLabel.Left - S(16));
                                box.Controls.Add(cmdLabel);
                                top += 18;
                            }
                        }
                        if (GetValue(group, "truncated").ValueKind == JsonValueKind.True)
                        {
                            var truncated = new Label
                            {
                                Text = "进程太多，只显示前面部分", AutoSize = true, Font = new Font(Font.FontFamily, 8F),
                                ForeColor = Muted, Location = P(16, top)
                            };
                            box.Controls.Add(truncated);
                            top += 20;
                        }
                    }
                    box.Height = top + S(10);
                    StyleCard(box);
                    content.Controls.Add(box);
                }
            }
            AddCreditWrappedCard("说明",
                "只读：只显示 harness 进程树里的进程，不读取环境变量、输出或文件，命令行已脱敏；这里不提供结束进程。后台遗留的进程只有在它还挂在 harness 下时被看到过，才会被认领。",
                "processes-footnote");
        }
    }
}
