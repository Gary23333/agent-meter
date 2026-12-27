using System.Drawing;

using static AgentMeter.Windows.UiScale;

namespace AgentMeter.Windows;

internal sealed partial class MeterWindow
{
    YearSummaryWindow? yearSummaryWindow;

    /// <summary>打开（或唤起）2026 年终总结独立窗口。</summary>
    public void OpenYearSummaryWindow()
    {
        if (!YearSummaryRules.IsAvailable()) return;
        if (yearSummaryWindow is { IsDisposed: false })
        {
            if (yearSummaryWindow.WindowState == FormWindowState.Minimized)
                yearSummaryWindow.WindowState = FormWindowState.Normal;
            yearSummaryWindow.Activate();
            return;
        }
        async Task<string> Fetch(CancellationToken token)
        {
            var client = await EnsureBackendAsync(token);
            return await client.GetAsync("/v1/year-summary?year=" + YearSummaryRules.Year, token, 60);
        }
        var icon = Icon is null ? null : (Icon)Icon.Clone();
        var window = new YearSummaryWindow(Fetch, icon);
        window.FormClosed += (_, _) =>
        {
            icon?.Dispose();
            if (ReferenceEquals(yearSummaryWindow, window)) yearSummaryWindow = null;
        };
        yearSummaryWindow = window;
        window.Show();
    }

    /// <summary>账户额度页与消耗页顶部的 2026 年终总结入口卡片。</summary>
    void AddYearSummaryEntry()
    {
        if (demo || !YearSummaryRules.IsAvailable()) return;
        var box = new RoundedCard(theme, Color.FromArgb(94, 242, 255))
        {
            Name = "year-summary-entry", Height = S(62), Margin = Pad(0, 0, 0, 12),
            BackColor = Card, Cursor = Cursors.Hand
        };
        var title = new Label
        {
            Text = YearSummaryRules.Title, AutoSize = true, Font = new Font(Font.FontFamily, 10F, FontStyle.Bold),
            ForeColor = Primary, Location = P(16, 10)
        };
        var note = new Label
        {
            Text = YearSummaryRules.EntrySubtitle, AutoSize = true, Font = new Font(Font.FontFamily, 8.5F),
            ForeColor = Muted, Location = P(16, 34)
        };
        var action = new Label
        {
            Text = YearSummaryRules.EntryAction + "  ›", AutoSize = true,
            Font = new Font(Font.FontFamily, 9F, FontStyle.Bold), ForeColor = Accent, Location = P(280, 22)
        };
        box.Controls.AddRange([title, note, action]);
        box.Resize += (_, _) => action.Location = P(Math.Max(S(130), box.ClientSize.Width - action.Width - S(18)), S(22));
        void Open(object? sender, EventArgs e) => OpenYearSummaryWindow();
        box.Click += Open; title.Click += Open; note.Click += Open; action.Click += Open;
        foreach (Control child in box.Controls)
            if (child is Label) child.BackColor = Color.Transparent;
        content.Controls.Add(box);
    }
}
