using System.Text;
using System.Text.Json;

namespace AgentMeter.Windows;

/// <summary>2026 年终总结的展示规则：可用期、文案与导出文件名。</summary>
internal static class YearSummaryRules
{
    public const int Year = 2026;
    public const string Title = "2026 年终总结";
    public const string MenuTitle = Title + "…";
    public const string DateRange = "2026.01.01 – 12.31";
    public const string EntrySubtitle = "全年用量 · 费用 · 奖章卡牌";
    public const string EntryAction = "查看年度报告";

    // 北京时间 2026-01-01 00:00 起可用，2027-02-01 00:00 起自动隐藏。
    static readonly DateTimeOffset Start = new(2025, 12, 31, 16, 0, 0, TimeSpan.Zero);
    static readonly DateTimeOffset End = new(2027, 1, 31, 16, 0, 0, TimeSpan.Zero);

    public static bool IsAvailable() => IsAvailable(DateTimeOffset.UtcNow);
    public static bool IsAvailable(DateTimeOffset now) => now >= Start && now < End;
    public static string ExportFilename(int year = Year) => $"AgentMeter-{year}年终总结.html";
    public static string ShareCardFilename(int year = Year) => $"AgentMeter-{year}年度分享卡.png";
    public static string ShareCardSaveTitle(int year = Year) => $"保存 {year} 年度分享卡";
}

internal static class YearSummaryResources
{
    public static string? FindRoot()
    {
        static bool Has(string dir) => File.Exists(Path.Combine(dir, "index.html"));
        string bundled = Path.Combine(AppContext.BaseDirectory, "YearSummary");
        if (Has(bundled)) return bundled;
        var env = Environment.GetEnvironmentVariable("AGENT_METER_HOME");
        if (!string.IsNullOrEmpty(env))
        {
            string source = Path.Combine(env, "year-summary");
            if (Has(source)) return source;
        }
        DirectoryInfo? dir = new(AppContext.BaseDirectory);
        for (int i = 0; i < 8 && dir is not null; i++, dir = dir.Parent)
        {
            string candidate = Path.Combine(dir.FullName, "year-summary");
            if (Has(candidate)) return candidate;
        }
        return null;
    }
}

/// <summary>把 year-summary/ 模板内联成无外部依赖的单文件 HTML。</summary>
internal static class YearSummaryHTML
{
    public const string StyleMarker = "<link rel=\"stylesheet\" href=\"./style.css\">";
    public const string ThreeMarker = "<script src=\"./vendor/three.global.js\"></script>";
    public const string AppMarker = "<script src=\"./app.js\"></script>";
    public const string DataMarker = "/*__YEAR_DATA__*/";

    public static string Sanitize(string text) => text
        .Replace("<", "\\u003c", StringComparison.Ordinal)
        .Replace(">", "\\u003e", StringComparison.Ordinal)
        .Replace("&", "\\u0026", StringComparison.Ordinal)
        .Replace("\u2028", "\\u2028", StringComparison.Ordinal)
        .Replace("\u2029", "\\u2029", StringComparison.Ordinal);

    public static string Assemble(string root, string dataJSON)
    {
        string Read(string relative)
        {
            string path = Path.Combine(root, relative);
            if (!File.Exists(path)) throw new InvalidDataException("缺少年终总结资源文件：" + relative + "。");
            return File.ReadAllText(path, Encoding.UTF8);
        }
        string template = Read("index.html");
        string style = Read("style.css");
        string three = Read(Path.Combine("vendor", "three.global.js"));
        string app = Read("app.js");
        foreach (string marker in new[] { StyleMarker, ThreeMarker, AppMarker, DataMarker })
            if (!template.Contains(marker, StringComparison.Ordinal))
                throw new InvalidDataException("年终总结模板缺少标记：" + marker + "。");
        // 先替换数据，避免内联脚本里恰好出现的标记被二次替换。
        string html = template.Replace(DataMarker, Sanitize(dataJSON), StringComparison.Ordinal);
        html = html.Replace(StyleMarker, "<style>\n" + style + "\n</style>", StringComparison.Ordinal);
        html = html.Replace(ThreeMarker, "<script>\n" + three + "\n</script>", StringComparison.Ordinal);
        html = html.Replace(AppMarker, "<script>\n" + app + "\n</script>", StringComparison.Ordinal);
        return html;
    }
}

/// <summary>WKWebView / WebView2 与年终总结页面之间的分享卡保存桥。</summary>
internal static class YearSummaryShareCard
{
    public const string HandlerName = "yearSummary";
    public const string MessageType = "saveShareCard";
    public const int MaxFileNameLength = 80;

    public sealed record Message(byte[] Data, string FileName);

    public static string SanitizeFileName(string? raw, int year = YearSummaryRules.Year)
    {
        string fallback = YearSummaryRules.ShareCardFilename(year);
        if (raw is null) return fallback;
        string normalized = raw.Replace('\\', '/');
        int slash = normalized.LastIndexOf('/');
        string last = slash >= 0 ? normalized[(slash + 1)..] : normalized;
        var clean = new StringBuilder();
        foreach (char ch in last)
        {
            if (char.IsControl(ch) || ch is '/' or '\\') continue;
            clean.Append(ch);
        }
        string name = clean.ToString().Trim();
        if (!name.EndsWith(".png", StringComparison.OrdinalIgnoreCase)) return fallback;
        string stem = name[..^4].Trim();
        if (stem.Length == 0 || stem is "." or "..") return fallback;
        int maxStem = MaxFileNameLength - 4;
        if (stem.Length > maxStem) stem = stem[..maxStem];
        return stem + ".png";
    }

    /// <summary>解析 WebView2 的 WebMessageReceived JSON；不是 saveShareCard 消息时返回 null。</summary>
    public static (Message? Card, string? Error) ParseMessage(string messageJson, int year = YearSummaryRules.Year)
    {
        JsonDocument document;
        try { document = JsonDocument.Parse(messageJson); }
        catch (JsonException) { return (null, null); }
        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return (null, null);
            if (!root.TryGetProperty("type", out var type) || type.ValueKind != JsonValueKind.String ||
                type.GetString() != MessageType) return (null, null);
            string fileName = SanitizeFileName(root.TryGetProperty("fileName", out var f) && f.ValueKind == JsonValueKind.String
                ? f.GetString() : null, year);
            if (!root.TryGetProperty("pngBase64", out var payload) || payload.ValueKind != JsonValueKind.String)
                return (null, "分享卡数据为空");
            string trimmed = (payload.GetString() ?? "").Trim();
            if (trimmed.Length == 0) return (null, "分享卡数据为空");
            byte[] data;
            try { data = Convert.FromBase64String(trimmed); }
            catch (FormatException) { return (null, "分享卡数据不是有效的 Base64 图片"); }
            if (data.Length == 0) return (null, "分享卡数据为空");
            if (data.Length < 8 || data[0] != 0x89 || data[1] != 0x50 || data[2] != 0x4E || data[3] != 0x47)
                return (null, "分享卡数据不是 PNG 图片");
            return (new Message(data, fileName), null);
        }
    }
}
