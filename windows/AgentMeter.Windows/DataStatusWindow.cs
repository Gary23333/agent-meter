using System.Drawing;
using System.Text;
using System.Text.Json;

using static AgentMeter.Windows.UiScale;

namespace AgentMeter.Windows;

/// <summary>本机保存的数据状态偏好（省资源模式与低资源时跳过的账本）。</summary>
internal sealed record StatusPreferences(bool LowResourceMode, IReadOnlyList<string> SkipLedgers)
{
    public static readonly string[] LedgerChoices =
    [
        "codex", "claude", "kimi", "workbuddy", "zcode", "minimax_code", "opencode",
        "deepseek_harness", "gemini", "antigravity", "mimo_code", "deveco", "kimi_legacy"
    ];
    public const string FileName = "status-preferences.json";

    public static StatusPreferences Load(string directory)
    {
        string path = Path.Combine(directory, FileName);
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllText(path));
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new(false, []);
            bool low = root.TryGetProperty("low_resource_mode", out var lowValue) && lowValue.ValueKind == JsonValueKind.True;
            var skip = new List<string>();
            if (root.TryGetProperty("skip_ledgers", out var rows) && rows.ValueKind == JsonValueKind.Array)
                foreach (var row in rows.EnumerateArray())
                    if (row.ValueKind == JsonValueKind.String && row.GetString() is { } id && LedgerChoices.Contains(id)) skip.Add(id);
            return new StatusPreferences(low, skip.Distinct().OrderBy(x => x, StringComparer.Ordinal).ToList());
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or System.Security.SecurityException)
        { return new(false, []); }
    }

    public void Save(string directory)
    {
        Directory.CreateDirectory(directory);
        string temporary = Path.Combine(directory, Path.GetRandomFileName());
        bool created = false;
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                created = true;
                JsonSerializer.Serialize(file, new
                {
                    schema = 1, low_resource_mode = LowResourceMode,
                    skip_ledgers = SkipLedgers.Where(LedgerChoices.Contains).Distinct().OrderBy(x => x, StringComparer.Ordinal).ToArray()
                });
            }
            File.Move(temporary, Path.Combine(directory, FileName), overwrite: true);
        }
        finally
        {
            try { if (created) File.Delete(temporary); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
        }
    }
}

/// <summary>数据状态与省资源设置：读取 /v1/status，切换低资源模式与跳过账本。</summary>
internal sealed class DataStatusWindow : Form
{
    readonly VisualTheme theme;
    readonly Func<CancellationToken, Task<string>> fetch;
    readonly Func<bool, IReadOnlyList<string>, CancellationToken, Task> save;
    readonly TextBox details = new();
    readonly CheckBox lowResource = new();
    readonly FlowLayoutPanel skipPanel = new();
    readonly List<CheckBox> skips = new();
    readonly Label message = new();
    readonly Button refresh = new(), apply = new();
    readonly CancellationTokenSource lifetime = new();
    bool loading;

    public DataStatusWindow(VisualTheme theme, Func<CancellationToken, Task<string>> fetch,
        Func<bool, IReadOnlyList<string>, CancellationToken, Task> save, Icon? icon = null)
    {
        this.theme = theme; this.fetch = fetch; this.save = save;
        Text = "数据状态与省资源";
        if (icon is not null) Icon = icon;
        BackColor = theme.Background; ForeColor = theme.Primary;
        Font = new Font("Microsoft YaHei UI", 10F);
        StartPosition = FormStartPosition.CenterParent;
        ClientSize = Sz(640, 680); MinimumSize = Sz(540, 560);

        lowResource.Name = "status-low-resource"; lowResource.Text = "启用低资源模式（延长缓存时间并跳过勾选的账本）";
        lowResource.AutoSize = true; lowResource.ForeColor = theme.Primary; lowResource.BackColor = theme.Background;
        lowResource.Location = P(18, 52);
        skipPanel.Location = P(18, 82); skipPanel.Size = Sz(604, 108); skipPanel.AutoScroll = true;
        skipPanel.BackColor = theme.Background; skipPanel.WrapContents = true;
        foreach (string id in StatusPreferences.LedgerChoices)
        {
            var box = new CheckBox
            {
                Name = "status-skip-" + id, Text = id, AutoSize = true, ForeColor = theme.Secondary,
                BackColor = theme.Background, Margin = Pad(0, 2, 16, 2), Font = new Font(Font.FontFamily, 8.5F)
            };
            skips.Add(box); skipPanel.Controls.Add(box);
        }
        var title = new Label
        {
            Text = "本机数据状态", AutoSize = true, Font = new Font(Font.FontFamily, 12F, FontStyle.Bold),
            ForeColor = theme.Primary, Location = P(18, 14)
        };
        var note = new Label
        {
            Text = "只读快照与来源状态；低资源模式会延长缓存并跳过勾选的账本。",
            AutoSize = true, ForeColor = theme.Secondary, Font = new Font(Font.FontFamily, 8.5F), Location = P(18, 34)
        };
        refresh.Text = "刷新"; refresh.AutoSize = true; refresh.Location = P(520, 60);
        refresh.FlatStyle = FlatStyle.Flat; refresh.BackColor = theme.Card; refresh.ForeColor = theme.Primary;
        refresh.FlatAppearance.BorderColor = theme.Border;
        refresh.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        refresh.Click += async (_, _) => await RefreshAsync();
        apply.Text = "保存并应用"; apply.AutoSize = true; apply.Location = P(436, 200);
        apply.FlatStyle = FlatStyle.Flat; apply.BackColor = theme.Card; apply.ForeColor = theme.Primary;
        apply.FlatAppearance.BorderColor = theme.Border;
        apply.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        apply.Click += async (_, _) => await ApplyAsync();
        message.Name = "status-message"; message.AutoSize = false; message.AutoEllipsis = true;
        message.Location = P(18, 204); message.Size = Sz(400, 22); message.ForeColor = theme.Secondary;
        message.BackColor = theme.Background;

        details.Multiline = true; details.ReadOnly = true; details.ScrollBars = ScrollBars.Vertical;
        details.BorderStyle = BorderStyle.FixedSingle; details.BackColor = theme.Card; details.ForeColor = theme.Primary;
        details.Font = new Font("Consolas", 9F); details.Location = P(18, 236); details.Size = Sz(604, 424);
        details.Anchor = AnchorStyles.Top | AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;
        details.Name = "status-details";

        Controls.AddRange([title, note, lowResource, skipPanel, message, refresh, apply, details]);
        Shown += async (_, _) =>
        {
            var prefs = StatusPreferences.Load(AccountPreferences.DefaultDirectory);
            lowResource.Checked = prefs.LowResourceMode;
            foreach (var box in skips)
                box.Checked = prefs.SkipLedgers.Contains((box.Name ?? "").Replace("status-skip-", ""));
            await RefreshAsync();
        };
        FormClosed += (_, _) => lifetime.Cancel();
    }

    static string FormatStamp(JsonElement root, string key)
    {
        if (!root.TryGetProperty(key, out var node)) return "—";
        if (node.ValueKind == JsonValueKind.Object && node.TryGetProperty("epoch_seconds", out var epoch) &&
            epoch.ValueKind == JsonValueKind.Number && epoch.TryGetInt64(out long seconds))
            return DateTimeOffset.FromUnixTimeSeconds(seconds).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss");
        if (node.ValueKind == JsonValueKind.Number && node.TryGetInt64(out long raw))
            return DateTimeOffset.FromUnixTimeSeconds(raw).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss");
        return node.ValueKind == JsonValueKind.String ? node.GetString() ?? "—" : "—";
    }

    async Task RefreshAsync()
    {
        if (loading || IsDisposed) return;
        loading = true; refresh.Enabled = false; message.Text = "正在读取本机状态…";
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(25));
            string json = await fetch(timeout.Token);
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            var text = new StringBuilder();
            text.AppendLine("快照时间：" + FormatStamp(root, "snapshot_at"));
            if (root.TryGetProperty("served_from_cache", out var cached)) text.AppendLine("来自缓存：" + (cached.ValueKind == JsonValueKind.True ? "是" : "否"));
            if (root.TryGetProperty("low_resource_mode", out var low)) text.AppendLine("低资源模式：" + (low.ValueKind == JsonValueKind.True ? "已开启" : "未开启"));
            if (root.TryGetProperty("effective_cache_ttl_seconds", out var ttl) && ttl.ValueKind == JsonValueKind.Number) text.AppendLine("有效缓存时间：" + ttl.GetRawText() + " 秒");
            if (root.TryGetProperty("disabled_sources", out var disabled) && disabled.ValueKind == JsonValueKind.Array)
                text.AppendLine("关闭的来源：" + string.Join(", ", disabled.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString())));
            if (root.TryGetProperty("stale_sources", out var stale) && stale.ValueKind == JsonValueKind.Array)
                text.AppendLine("旧数据来源：" + string.Join(", ", stale.EnumerateArray().Select(x => x.ValueKind == JsonValueKind.String ? x.GetString() : x.ToString())));
            if (root.TryGetProperty("unpriced_models", out var unpriced) && unpriced.ValueKind == JsonValueKind.Array)
                text.AppendLine("未定价模型：" + string.Join(", ", unpriced.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString())));
            text.AppendLine();
            text.AppendLine("来源状态：");
            if (root.TryGetProperty("sources", out var sources) && sources.ValueKind == JsonValueKind.Array)
            {
                foreach (var source in sources.EnumerateArray())
                {
                    if (source.ValueKind != JsonValueKind.Object) continue;
                    string id = JsonHelp.String(source, "id", "?");
                    string status = JsonHelp.String(source, "status", "?");
                    string reason = JsonHelp.String(source, "reason");
                    string error = JsonHelp.String(source, "last_error");
                    string line = id.PadRight(22) + " " + status;
                    if (reason.Length > 0) line += " · " + reason;
                    if (error.Length > 0 && error != reason) line += " · " + error;
                    text.AppendLine(line);
                }
            }
            details.Text = text.ToString();
            message.Text = "状态读取完成";
        }
        catch (Exception ex) when (!lifetime.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or JsonException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            message.Text = "读取状态失败：" + (ex is BackendException backend ? "后端返回 " + backend.StatusCode : ex is TimeoutException ? "超时" : "请稍后重试");
        }
        finally { loading = false; if (!IsDisposed) refresh.Enabled = true; }
    }

    async Task ApplyAsync()
    {
        if (loading) return;
        loading = true; apply.Enabled = false;
        try
        {
            var skip = skips.Where(box => box.Checked)
                .Select(box => (box.Name ?? "").Replace("status-skip-", "")).ToList();
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(20));
            await save(lowResource.Checked, skip, timeout.Token);
            message.Text = "已保存并应用；下次刷新将按新设置采集";
        }
        catch (Exception ex) when (!lifetime.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException or UnauthorizedAccessException or System.Security.SecurityException)
        {
            message.Text = "保存失败：" + (ex is BackendException backend ? "后端返回 " + backend.StatusCode : "请稍后重试");
        }
        finally { loading = false; if (!IsDisposed) apply.Enabled = true; await RefreshAsync(); }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) lifetime.Dispose();
        base.Dispose(disposing);
    }
}

internal sealed partial class MeterWindow
{
    DataStatusWindow? dataStatusWindow;

    public void OpenDataStatusWindow()
    {
        if (!demo && dataStatusWindow is { IsDisposed: false })
        {
            if (dataStatusWindow.WindowState == FormWindowState.Minimized) dataStatusWindow.WindowState = FormWindowState.Normal;
            dataStatusWindow.Activate();
            return;
        }
        var icon = Icon is null ? null : (Icon)Icon.Clone();
        var window = new DataStatusWindow(theme,
            async token =>
            {
                var client = await EnsureBackendAsync(token);
                return await client.GetAsync("/v1/status", token, 20);
            },
            async (low, skip, token) =>
            {
                new StatusPreferences(low, skip).Save(AccountPreferences.DefaultDirectory);
                var client = await EnsureBackendAsync(token);
                await PushBackendPreferencesAsync(client, token);
                if (!demo) await RefreshData();
            }, icon);
        dataStatusWindow = window;
        window.FormClosed += (_, _) =>
        {
            icon?.Dispose();
            if (ReferenceEquals(dataStatusWindow, window)) dataStatusWindow = null;
        };
        window.Show();
    }
}
