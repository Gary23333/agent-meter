using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

using static AgentMeter.Windows.UiScale;

namespace AgentMeter.Windows;

/// <summary>2026 年终总结独立窗口：顶部深空栏 + 内联单文件 3D 页面（WebView2）。</summary>
internal sealed class YearSummaryWindow : Form
{
    static readonly Color SpaceBg = Color.FromArgb(7, 10, 23);
    static readonly Color InkPrimary = Color.FromArgb(237, 245, 255);
    static readonly Color InkSecondary = Color.FromArgb(179, 196, 227);
    static readonly Color InkTertiary = Color.FromArgb(133, 153, 189);
    static readonly Color BadgeBg = Color.FromArgb(33, 36, 56);

    const string BridgeScript = "(function(){ if(!window.chrome||!window.chrome.webview) return;"
        + " window.webkit=window.webkit||{}; window.webkit.messageHandlers=window.webkit.messageHandlers||{};"
        + " window.webkit.messageHandlers.yearSummary={postMessage:function(message){window.chrome.webview.postMessage(message);}};"
        + "})();";

    readonly Func<CancellationToken, Task<string>> fetch;
    readonly CancellationTokenSource lifetime = new();
    readonly WebView2 webView = new();
    readonly Label statusLabel = new();
    readonly Label subtitle = new();
    readonly Label toast = new();
    readonly Button fullscreen = new(), reload = new(), export = new();
    readonly System.Windows.Forms.Timer toastTimer = new() { Interval = 3000 };

    string? currentHtml;
    string? throughDay;
    int summaryYear = YearSummaryRules.Year;
    bool loading;
    bool initialized;

    public YearSummaryWindow(Func<CancellationToken, Task<string>> fetch, Icon? icon = null)
    {
        this.fetch = fetch;
        Text = YearSummaryRules.Title;
        if (icon is not null) Icon = icon;
        BackColor = SpaceBg; ForeColor = InkPrimary;
        Font = new Font("Microsoft YaHei UI", 10F);
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = Sz(1180, 880);
        MinimumSize = Sz(880, 660);
        KeyPreview = true;
        try { UiScale.SetFromDpi(DeviceDpi); } catch (Exception) { }

        var header = new Panel { Dock = DockStyle.Top, Height = S(56), BackColor = SpaceBg };
        var mark = new Label
        {
            Text = "AM", AutoSize = false, TextAlign = ContentAlignment.MiddleCenter,
            Font = new Font("Segoe UI", 9F, FontStyle.Bold), ForeColor = SpaceBg, BackColor = Color.FromArgb(94, 242, 255),
            Location = P(16, 13), Size = Sz(28, 28)
        };
        var title = new Label
        {
            Text = YearSummaryRules.Title, AutoSize = true, Font = new Font(Font.FontFamily, 13F, FontStyle.Bold),
            ForeColor = InkPrimary, Location = P(52, 9)
        };
        var badge = new Label
        {
            Text = " 深空年度星图 ", AutoSize = true, Font = new Font(Font.FontFamily, 8F),
            ForeColor = Color.FromArgb(115, 230, 255), BackColor = BadgeBg, Location = P(52 + S(122), 14)
        };
        subtitle.Text = YearSummaryRules.DateRange;
        subtitle.AutoSize = false; subtitle.AutoEllipsis = true;
        subtitle.Font = new Font(Font.FontFamily, 8.5F); subtitle.ForeColor = InkSecondary;
        subtitle.Location = P(53, 33); subtitle.Size = Sz(420, 18);
        var buttons = new FlowLayoutPanel
        {
            Dock = DockStyle.Right, Width = S(286), FlowDirection = FlowDirection.RightToLeft,
            WrapContents = false, BackColor = SpaceBg, Padding = Pad(0, 13, 12, 0)
        };
        foreach (var (button, text) in new[]
        {
            (export, "导出 HTML…"), (reload, "重新读取"), (fullscreen, "全屏")
        })
        {
            button.Text = text; button.AutoSize = true; button.FlatStyle = FlatStyle.Flat;
            button.BackColor = Color.FromArgb(32, 34, 54); button.ForeColor = InkPrimary;
            button.FlatAppearance.BorderColor = Color.FromArgb(61, 64, 91);
            button.Font = new Font(Font.FontFamily, 8.5F); button.Margin = Pad(6, 0, 0, 0);
            button.TabStop = true;
            buttons.Controls.Add(button);
        }
        export.Enabled = false;
        fullscreen.Click += (_, _) => WindowState = WindowState == FormWindowState.Maximized ? FormWindowState.Normal : FormWindowState.Maximized;
        reload.Click += async (_, _) => await LoadAsync();
        export.Click += (_, _) => ExportHtml();
        header.Controls.AddRange([mark, title, badge, subtitle, buttons]);

        var body = new Panel { Dock = DockStyle.Fill, BackColor = SpaceBg };
        statusLabel.Dock = DockStyle.Fill; statusLabel.TextAlign = ContentAlignment.MiddleCenter;
        statusLabel.ForeColor = InkSecondary; statusLabel.Font = new Font(Font.FontFamily, 10F);
        statusLabel.Text = "正在读取 " + YearSummaryRules.Year + " 年度数据…";
        statusLabel.BackColor = SpaceBg;
        webView.Dock = DockStyle.Fill; webView.Visible = false;
        webView.DefaultBackgroundColor = SpaceBg;
        body.Controls.Add(webView); body.Controls.Add(statusLabel);

        toast.AutoSize = false; toast.Size = Sz(360, 28); toast.TextAlign = ContentAlignment.MiddleCenter;
        toast.BackColor = Color.FromArgb(24, 26, 42); toast.ForeColor = Color.White;
        toast.Font = new Font(Font.FontFamily, 8.5F, FontStyle.Bold); toast.Visible = false;
        toast.Anchor = AnchorStyles.Top; toast.Location = P(410, 62);
        toastTimer.Tick += (_, _) => { toastTimer.Stop(); toast.Visible = false; };

        Controls.Add(body); Controls.Add(header); Controls.Add(toast);
        toast.BringToFront();

        Shown += async (_, _) => await StartAsync();
        FormClosed += (_, _) => lifetime.Cancel();
        KeyDown += async (_, e) =>
        {
            if (e.Control && e.KeyCode == Keys.R) { e.Handled = true; await LoadAsync(); }
            else if (e.Control && e.KeyCode == Keys.E) { e.Handled = true; ExportHtml(); }
            else if (e.KeyCode == Keys.F11) { e.Handled = true; WindowState = WindowState == FormWindowState.Maximized ? FormWindowState.Normal : FormWindowState.Maximized; }
        };
    }

    string Subtitle => string.IsNullOrEmpty(throughDay)
        ? YearSummaryRules.DateRange
        : YearSummaryRules.DateRange + " · 数据截至 " + throughDay;

    async Task StartAsync()
    {
        try
        {
            await InitializeWebViewAsync();
            await LoadAsync();
        }
        catch (WebView2RuntimeNotFoundException)
        {
            ShowStatus("未安装 WebView2 Runtime", "年终总结页面需要 Microsoft Edge WebView2 Runtime。");
        }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or System.ComponentModel.Win32Exception or COMException)
        {
            ShowStatus("暂时无法打开年终总结", "无法初始化页面组件。");
        }
    }

    async Task InitializeWebViewAsync()
    {
        if (initialized) return;
        ObjectDisposedException.ThrowIf(IsDisposed, this);
        WebViewSafety.EnsureNoOverrides();
        string profiles = Path.Combine(AccountPreferences.DefaultDirectory, "webprofiles");
        Directory.CreateDirectory(profiles);
        string profile = Path.Combine(profiles, "year-summary");
        Directory.CreateDirectory(profile);
        var options = new CoreWebView2EnvironmentOptions
        {
            AllowSingleSignOnUsingOSPrimaryAccount = false, AreBrowserExtensionsEnabled = false
        };
        var environment = await CoreWebView2Environment.CreateAsync(userDataFolder: profile, options: options);
        await webView.EnsureCoreWebView2Async(environment);
        var core = webView.CoreWebView2;
        core.Settings.AreHostObjectsAllowed = false;
        core.Settings.IsWebMessageEnabled = true;
        core.Settings.AreDevToolsEnabled = false;
        core.Settings.IsStatusBarEnabled = false;
        core.Settings.AreDefaultContextMenusEnabled = false;
        core.NavigationStarting += (_, e) =>
        {
            if (!e.Uri.StartsWith("about:blank", StringComparison.OrdinalIgnoreCase) &&
                !e.Uri.StartsWith("data:", StringComparison.OrdinalIgnoreCase)) e.Cancel = true;
        };
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.DownloadStarting += (_, e) => e.Cancel = true;
        core.LaunchingExternalUriScheme += (_, e) => e.Cancel = true;
        core.WebMessageReceived += (_, e) =>
        {
            string message;
            try { message = e.WebMessageAsJson; }
            catch (COMException) { return; }
            var parsed = YearSummaryShareCard.ParseMessage(message, summaryYear);
            if (parsed.Error is not null) { ShowToast("保存分享卡失败：" + parsed.Error); return; }
            if (parsed.Card is not null) SaveShareCard(parsed.Card);
        };
        await core.AddScriptToExecuteOnDocumentCreatedAsync(BridgeScript);
        initialized = true;
    }

    void ShowStatus(string title, string detail)
    {
        webView.Visible = false; statusLabel.Visible = true;
        statusLabel.Text = title + "\n" + detail;
    }

    static bool IsEmpty(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("totals", out var totals) ||
            totals.ValueKind != JsonValueKind.Object) return true;
        double Read(string key)
        {
            if (!totals.TryGetProperty(key, out var value) || value.ValueKind != JsonValueKind.Number) return 0;
            return value.TryGetDouble(out double number) && double.IsFinite(number) ? number : 0;
        }
        return Read("tokens") <= 0 && Read("requests") <= 0 && Read("images") <= 0 && Read("active_days") <= 0;
    }

    async Task LoadAsync()
    {
        if (loading || IsDisposed) return;
        loading = true; reload.Enabled = false; export.Enabled = false;
        ShowStatus("正在读取 " + YearSummaryRules.Year + " 年度数据…", "");
        try
        {
            if (!initialized) await InitializeWebViewAsync();
            string json = await fetch(lifetime.Token);
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (IsEmpty(root))
            {
                summaryYear = YearSummaryRules.Year; throughDay = null; currentHtml = null;
                subtitle.Text = Subtitle;
                ShowStatus(YearSummaryRules.Year + " 年还没有可总结的用量", "等有使用记录后，点「重新读取」再看。");
                return;
            }
            summaryYear = root.TryGetProperty("year", out var yearValue) && yearValue.TryGetInt32(out int year) && year >= 2000
                ? year : YearSummaryRules.Year;
            throughDay = root.TryGetProperty("through_day", out var through) && through.ValueKind == JsonValueKind.String
                ? through.GetString() : null;
            subtitle.Text = Subtitle;
            string resources = YearSummaryResources.FindRoot()
                ?? throw new InvalidDataException("找不到年终总结资源目录（应用内置或源码 year-summary）。");
            currentHtml = YearSummaryHTML.Assemble(resources, json);
            webView.Visible = true; statusLabel.Visible = false;
            webView.CoreWebView2.NavigateToString(currentHtml);
            // 导航文档不一定命中注入脚本；页面加载后再补一次桥接，保证分享卡按钮可用。
            _ = webView.CoreWebView2.ExecuteScriptAsync(BridgeScript);
            export.Enabled = true;
        }
        catch (Exception ex) when (ex is IOException or InvalidDataException or JsonException or BackendException or
            TimeoutException or System.Net.Http.HttpRequestException or InvalidOperationException or OperationCanceledException)
        {
            currentHtml = null;
            ShowStatus("暂时无法读取年终总结", ex switch
            {
                OperationCanceledException => "请求已取消。",
                TimeoutException => "读取超时，请稍后重试。",
                BackendException => "本机后端暂时不可用，请稍后重试。",
                InvalidDataException => ex.Message,
                _ => "无法读取年度数据，请稍后重试。"
            });
        }
        finally { loading = false; if (!IsDisposed) reload.Enabled = true; }
    }

    void ExportHtml()
    {
        if (currentHtml is null) return;
        using var dialog = new SaveFileDialog
        {
            Title = "导出" + YearSummaryRules.Title,
            Filter = "HTML 文件 (*.html)|*.html", AddExtension = true, OverwritePrompt = true,
            FileName = YearSummaryRules.ExportFilename(summaryYear)
        };
        if (dialog.ShowDialog(this) != DialogResult.OK) return;
        try
        {
            File.WriteAllText(dialog.FileName, currentHtml, new UTF8Encoding(false));
            ShowToast("已导出 " + Path.GetFileName(dialog.FileName));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException)
        { ShowToast("导出失败，请检查目标位置。"); }
    }

    void SaveShareCard(YearSummaryShareCard.Message card)
    {
        using var dialog = new SaveFileDialog
        {
            Title = YearSummaryRules.ShareCardSaveTitle(summaryYear),
            Filter = "PNG 图片 (*.png)|*.png", AddExtension = true, OverwritePrompt = true,
            FileName = card.FileName
        };
        if (dialog.ShowDialog(this) != DialogResult.OK) return;
        try
        {
            File.WriteAllBytes(dialog.FileName, card.Data);
            ShowToast("已保存 " + Path.GetFileName(dialog.FileName));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException)
        { ShowToast("保存失败，请检查目标位置。"); }
    }

    void ShowToast(string message)
    {
        toast.Text = message;
        toast.Visible = true;
        toast.BringToFront();
        toast.Left = Math.Max(S(10), (ClientSize.Width - toast.Width) / 2);
        toastTimer.Stop(); toastTimer.Start();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            lifetime.Cancel();
            toastTimer.Dispose();
            webView.Dispose();
            lifetime.Dispose();
        }
        base.Dispose(disposing);
    }
}
