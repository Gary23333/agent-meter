using System.Drawing;
using System.Text;
using System.Text.Json;

using static AgentMeter.Windows.UiScale;

namespace AgentMeter.Windows;

/// <summary>独立用量报告窗口（自然周/自然月 + 已结束自然日对照 + 导出）。</summary>
internal sealed class ReportWindow : Form
{
    readonly Func<string?> snapshotProvider;
    readonly VisualTheme theme;
    readonly bool demo;
    readonly FlowLayoutPanel content = new();
    readonly Label subtitle = new();
    string? lastSnapshot;

    public ReportWindow(Func<string?> snapshotProvider, VisualTheme theme, bool demo, Icon? icon = null)
    {
        this.snapshotProvider = snapshotProvider; this.theme = theme; this.demo = demo;
        Text = "用量报告";
        if (icon is not null) Icon = icon;
        BackColor = theme.Background; ForeColor = theme.Primary;
        Font = new Font("Microsoft YaHei UI", 10F);
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = Sz(560, 720);
        MinimumSize = Sz(460, 520);

        var header = new Panel { Dock = DockStyle.Top, Height = S(64), BackColor = theme.Background };
        var title = new Label
        {
            Text = "用量报告", AutoSize = true, Font = new Font(Font.FontFamily, 13F, FontStyle.Bold),
            ForeColor = theme.Primary, Location = P(16, 10)
        };
        subtitle.Text = "北京时间 · 本机账本相加，可能存在重叠";
        subtitle.AutoSize = false; subtitle.AutoEllipsis = true;
        subtitle.Font = new Font(Font.FontFamily, 8.5F); subtitle.ForeColor = theme.Secondary;
        subtitle.Location = P(17, 36); subtitle.Size = Sz(360, 18);
        var refresh = new RoundedActionButton(theme) { Text = "刷新", Size = Sz(60, 30), AccentText = true };
        refresh.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        refresh.Location = P(484, 16);
        refresh.Click += (_, _) => RefreshData();
        header.Controls.AddRange([title, subtitle, refresh]);
        header.Resize += (_, _) => { refresh.Left = Math.Max(S(300), header.ClientSize.Width - S(76)); subtitle.Width = Math.Max(S(120), refresh.Left - S(36)); };

        content.Dock = DockStyle.Fill; content.FlowDirection = FlowDirection.TopDown; content.WrapContents = false;
        content.AutoScroll = true; content.BackColor = theme.Background; content.Padding = Pad(14, 4, 14, 12);
        content.SizeChanged += (_, _) => { foreach (Control control in content.Controls) control.Width = Math.Max(S(300), content.ClientSize.Width - S(30)); };
        Controls.Add(content); Controls.Add(header);
        Shown += (_, _) => RefreshData();
    }

    static string FormatNumber(double n) => n >= 1_000_000_000 ? $"{n / 1_000_000_000:0.##}B" : n >= 1_000_000 ? $"{n / 1_000_000:0.##}M" : n >= 1_000 ? $"{n / 1_000:0.##}K" : $"{n:0}";
    static JsonElement Value(JsonElement e, string key) => e.ValueKind == JsonValueKind.Object && e.TryGetProperty(key, out var v) ? v : default;
    static string Str(JsonElement e, string key, string fallback = "") { var v = Value(e, key); return v.ValueKind == JsonValueKind.String ? v.GetString() ?? fallback : fallback; }
    static double? Number(JsonElement e, string key) { var v = Value(e, key); return v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out double n) ? n : null; }

    void StyleCard(RoundedCard box)
    {
        foreach (Control child in box.Controls)
            if (child is Label) child.BackColor = Color.Transparent;
    }

    void AddHeading(string title, string note)
    {
        var box = new Panel { Height = S(50), Margin = Pad(0, 2, 0, 1), BackColor = theme.Background };
        box.Controls.Add(new Label
        {
            Text = title, AutoSize = true, Font = new Font(Font.FontFamily, 11F, FontStyle.Bold),
            ForeColor = theme.Primary, Location = P(3, 4)
        });
        var noteLabel = new Label
        {
            Text = note, AutoSize = false, AutoEllipsis = true, Height = S(18), Font = new Font(Font.FontFamily, 8.5F),
            ForeColor = theme.Secondary, Location = P(3, 28)
        };
        box.Resize += (_, _) => noteLabel.Width = Math.Max(S(0), box.ClientSize.Width - S(6));
        box.Controls.Add(noteLabel);
        content.Controls.Add(box);
    }

    void AddCard(string name, string value, string detail, string? extra = null)
    {
        var box = new RoundedCard(theme) { Height = S(extra is null ? 94 : 118), Margin = Pad(0, 0, 0, 12), BackColor = theme.Card };
        box.Controls.Add(new Label
        {
            Text = name, AutoSize = true, Font = new Font(Font.FontFamily, 9.5F, FontStyle.Bold),
            ForeColor = theme.Secondary, Location = P(15, 11)
        });
        box.Controls.Add(new Label
        {
            Text = value, AutoSize = true, Font = new Font(Font.FontFamily, 13.5F, FontStyle.Bold),
            ForeColor = theme.Primary, Location = P(14, 30)
        });
        box.Controls.Add(new Label
        {
            Text = detail, AutoSize = true, ForeColor = theme.Secondary, Location = P(16, 66)
        });
        if (extra is not null)
            box.Controls.Add(new Label { Text = extra, AutoSize = true, ForeColor = theme.Secondary, Location = P(16, 90) });
        StyleCard(box); content.Controls.Add(box);
    }

    void AddButton(string text, string name, Action onClick)
    {
        var button = new RoundedActionButton(theme) { Name = name, Text = text, Height = S(42), Margin = Pad(0, 0, 0, 12), ForeColor = theme.Primary };
        button.FlatAppearance.BorderColor = theme.Border;
        button.Click += (_, _) => onClick();
        content.Controls.Add(button);
    }

    public void RefreshData()
    {
        lastSnapshot = snapshotProvider();
        content.SuspendLayout();
        while (content.Controls.Count > 0) content.Controls[0].Dispose();
        content.ResumeLayout();
        AddHeading("用量报告", "北京时间 · 本机账本相加，可能存在重叠");
        if (lastSnapshot is null)
        {
            AddCard("自然周与自然月", "暂无可用报告", "需要可读取的本机逐日用量记录");
            return;
        }
        try
        {
            using var document = JsonDocument.Parse(lastSnapshot);
            var root = document.RootElement;
            subtitle.Text = "北京时间 · 本机账本相加，可能存在重叠";
            var report = Value(root, "calendar_report");
            var periods = Value(report, "periods");
            if (periods.ValueKind != JsonValueKind.Object)
            {
                AddCard("自然周与自然月", "暂无可用报告", "需要可读取的本机逐日用量记录");
                return;
            }
            bool incomplete = Value(report, "incomplete").ValueKind == JsonValueKind.True;
            foreach (var (key, title, previous) in new[] { ("week", "本周", "上周"), ("month", "本月", "上月") })
            {
                var period = Value(periods, key);
                var current = Number(period, "current_tokens"); var before = Number(period, "previous_tokens");
                if (!current.HasValue || !before.HasValue) continue;
                string start = Str(period, "current_start"), end = Str(period, "current_end");
                string note = $"{previous} {FormatNumber(before.Value)} · 本期截至 {end}";
                string extra = $"本期开始 {start}" + (incomplete ? " · 部分来源不完整" : " · 当前周期未结束");
                AddCard(title, FormatNumber(current.Value) + " tokens", note, extra);
                var comparison = ReportComparison.Read(period);
                if (comparison is not null)
                    AddCard(title + " · 已结束自然日对照", comparison.Change,
                        $"前 {comparison.Days} 天：本期 {FormatNumber(comparison.Current)} · 上期 {FormatNumber(comparison.Previous)}",
                        incomplete ? "部分来源不完整 · 当前日未计入" : "当前日未计入 · 按相同天数对齐");
            }
            AddCard("统计说明", "自然周期比较", "当前周期尚未结束；上期为完整周期", "仅覆盖本机可读取记录，不等于账户总量");
            var rawSnapshot = lastSnapshot;
            AddButton("导出 Markdown 报告", "report-export-markdown", () => ExportMarkdown(rawSnapshot));
            AddButton("导出报告分享图", "report-export-image", () => ExportImage(rawSnapshot));
        }
        catch (JsonException)
        {
            AddCard("自然周与自然月", "暂无可用报告", "数据格式无法解析");
        }
    }

    void ExportMarkdown(string snapshotJson)
    {
        try
        {
            using var snapshot = JsonDocument.Parse(snapshotJson);
            string report = CalendarReportExport.Create(snapshot.RootElement, demo);
            using var dialog = new SaveFileDialog
            {
                Title = "导出本机用量报告", Filter = "Markdown 文件 (*.md)|*.md|文本文件 (*.txt)|*.txt",
                FileName = "AgentMeter-报告-" + DateTime.Now.ToString("yyyy-MM-dd") + ".md",
                AddExtension = true, OverwritePrompt = true
            };
            if (dialog.ShowDialog(this) != DialogResult.OK) return;
            File.WriteAllText(dialog.FileName, report, new UTF8Encoding(false));
            subtitle.Text = "报告已导出到所选位置";
        }
        catch (Exception ex) when (ex is InvalidDataException or IOException or UnauthorizedAccessException or JsonException or System.Security.SecurityException)
        {
            MessageBox.Show(this, ex is InvalidDataException ? ex.Message : "无法导出报告，请检查目标位置。",
                "导出未完成", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    void ExportImage(string snapshotJson)
    {
        try
        {
            using var snapshot = JsonDocument.Parse(snapshotJson);
            using var image = ShareCardRenderer.Render(snapshot.RootElement, theme, demo);
            using var dialog = new SaveFileDialog
            {
                Title = "导出报告分享图", Filter = "PNG 图片 (*.png)|*.png",
                FileName = "AgentMeter-分享图-" + DateTime.Now.ToString("yyyy-MM-dd") + ".png",
                AddExtension = true, OverwritePrompt = true
            };
            if (dialog.ShowDialog(this) != DialogResult.OK) return;
            image.Save(dialog.FileName, System.Drawing.Imaging.ImageFormat.Png);
            subtitle.Text = "报告分享图已导出到所选位置";
        }
        catch (Exception ex) when (ex is InvalidDataException or IOException or UnauthorizedAccessException or JsonException or System.Security.SecurityException or System.Runtime.InteropServices.ExternalException)
        {
            MessageBox.Show(this, ex is InvalidDataException ? ex.Message : "无法导出图片，请检查目标位置。",
                "导出未完成", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}

internal sealed partial class MeterWindow
{
    ReportWindow? reportWindow;

    public void OpenReportWindow()
    {
        if (reportWindow is { IsDisposed: false })
        {
            if (reportWindow.WindowState == FormWindowState.Minimized) reportWindow.WindowState = FormWindowState.Normal;
            reportWindow.Activate();
            return;
        }
        var icon = Icon is null ? null : (Icon)Icon.Clone();
        var window = new ReportWindow(() => lastSnapshot, theme, demo, icon);
        reportWindow = window;
        window.FormClosed += (_, _) =>
        {
            icon?.Dispose();
            if (ReferenceEquals(reportWindow, window)) reportWindow = null;
        };
        window.Show();
    }

    void AddReportEntry()
    {
        if (demo) return;
        var button = new RoundedActionButton(theme)
        {
            Name = "open-report-window", Text = "打开用量报告 · 自然周 / 自然月与分享图",
            Height = S(40), Margin = Pad(0, 0, 0, 12), ForeColor = Primary
        };
        button.FlatAppearance.BorderColor = theme.Border;
        button.Click += (_, _) => OpenReportWindow();
        content.Controls.Add(button);
    }
}
