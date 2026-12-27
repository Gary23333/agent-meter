using System.Globalization;
using System.Text.Json;

namespace AgentMeter.Windows;

/// <summary>原生积分 ↔ Token 格式与文案（全部只使用原生积分与 Token，不做货币换算）。</summary>
internal static class CreditTokensFormat
{
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    static string Grouped(double value) => value.ToString("N0", Inv);

    public static string TokensPerCredit(double? value)
    {
        if (value is not double v || !double.IsFinite(v) || v <= 0) return "—";
        if (v >= 1e8) return (v / 1e8).ToString("0.00", Inv) + " 亿";
        if (v >= 1e5) return (v / 1e4).ToString("0.0", Inv) + " 万";
        if (v >= 1e4) return (v / 1e4).ToString("0.00", Inv) + " 万";
        return Grouped(v);
    }

    public static string TokenCount(long value)
    {
        double d = Math.Max(0, value);
        if (d >= 1e8) return (d / 1e8).ToString("0.00", Inv) + " 亿";
        if (d >= 1e6) return Grouped(Math.Round(d / 1e4)) + " 万";
        if (d >= 1e4) return (d / 1e4).ToString("0.0", Inv) + " 万";
        return Grouped(d);
    }

    public static string Credits(string? value)
    {
        if (string.IsNullOrWhiteSpace(value) ||
            !decimal.TryParse(value, NumberStyles.Number, Inv, out decimal dec)) return "—";
        return dec.ToString("#,##0.00", Inv);
    }

    public static string UnitPrice(double? value) =>
        value is double v && double.IsFinite(v) ? (Math.Abs(v) < 1 ? v.ToString("0.000", Inv) : v.ToString("0.00", Inv)) : "—";

    public static string OverallPrice(double? value)
    {
        if (value is not double v || !double.IsFinite(v) || v <= 0) return "—";
        if (v < 1) return v.ToString("0.000", Inv);
        if (v < 1000) return v.ToString("0.00", Inv);
        return v.ToString("0.0", Inv);
    }

    public static string MillionTokens(long value)
    {
        double m = Math.Max(0, value) / 1e6;
        string format = m >= 1000 ? "N1" : m >= 1 ? "N2" : "N3";
        return m.ToString(format, Inv);
    }

    public static string Percent(double? ratio)
    {
        if (ratio is not double r || !double.IsFinite(r)) return "—";
        double pct = r * 100;
        return Math.Abs(pct - Math.Round(pct)) < 0.05 ? Math.Round(pct).ToString("0", Inv) + "%" : pct.ToString("0.0", Inv) + "%";
    }

    public static double? FreeSavingsRatio(double? paid, double? blended) =>
        paid is double p && blended is double b && double.IsFinite(p) && double.IsFinite(b) && p > 0 && b >= 0 && b < p
            ? (p - b) / p : null;

    public static string KindBadge(string kind) => kind switch
    {
        "paid" => "付费模型", "free" => "纯免费", "unknown_credit" => "未走平台积分",
        "" => "未知", _ => kind
    };

    public static string FormulaBadge(string kind) => kind switch
    {
        "linear" => "线性稳定", "segmented" => "分段变价", "approximate" => "波动多档",
        "insufficient" => "样本不足", "not_applicable" => "无单价公式", _ => kind
    };

    public static string PricingTag(string tag) => tag switch
    {
        "paid_only" => "全付费", "free_only" => "全免费", "mixed_free_paid" => "付费+免费",
        "no_platform_credit" => "未走积分", _ => tag
    };

    public static string AuxSourceLabel(string source) => source switch
    {
        "team_member" => "团队协作子成员", "generation_tool" => "生成工具（语音转写等）",
        "" => "其他扣费来源", _ => source
    };

    public static double? MonthlyCostChange(IReadOnlyList<CreditMonthlyPoint> points)
    {
        var valid = points.Where(p => p.CreditPer1MOverall is double v && double.IsFinite(v) && v > 0)
            .Select(p => p.CreditPer1MOverall!.Value).ToList();
        if (valid.Count < 2 || valid[0] <= 0) return null;
        return (valid[^1] - valid[0]) / valid[0];
    }

    public static string? MonthlyCostBadge(IReadOnlyList<CreditMonthlyPoint> points)
    {
        if (MonthlyCostChange(points) is not double diff || Math.Abs(diff) < 0.10) return null;
        string dir = diff >= 0 ? "↑" : "↓";
        return "均价较首月 " + dir + " " + Math.Abs(diff * 100).ToString("0", Inv) + "%";
    }
}

internal sealed record CreditRate3(double? Fresh, double? Cache, double? Output)
{
    public bool HasAny => Fresh is not null || Cache is not null || Output is not null;
    public static CreditRate3 Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object)
            return new(null, null, null);
        return new(JsonHelp.Double(node, "fresh_input"), JsonHelp.Double(node, "cache_read"), JsonHelp.Double(node, "output"));
    }
}

internal sealed record CreditFit(
    int SampleRequests, CreditRate3 CreditPer1M, CreditRate3 TokensPerCredit,
    double? ExactMatchRate, double? MedianRelError, double? Within5PctRate, double? R2,
    string? Label, string? StartDay, string? EndDay, double? ShareOfPaid, bool IntervalOnly)
{
    public static CreditFit? Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object) return null;
        return new CreditFit(
            JsonHelp.Int(node, "sample_requests"), CreditRate3.Parse(node, "credit_per_1m"),
            CreditRate3.Parse(node, "tokens_per_credit"), JsonHelp.Double(node, "exact_match_rate"),
            JsonHelp.Double(node, "median_rel_error"), JsonHelp.Double(node, "within_5pct_rate"),
            JsonHelp.Double(node, "r2"), JsonHelp.String(node, "label"), JsonHelp.String(node, "start_day"),
            JsonHelp.String(node, "end_day"), JsonHelp.Double(node, "share_of_paid"),
            JsonHelp.Bool(node, "interval_only"));
    }
}

internal sealed record CreditSegment(string Label, string StartDay, string EndDay, int Requests, double? ShareOfPaid, CreditFit? Fit)
{
    public string Id => StartDay + "-" + EndDay + "-" + Label;
    public static CreditSegment Parse(JsonElement node) => new(
        JsonHelp.String(node, "label"), JsonHelp.String(node, "start_day"), JsonHelp.String(node, "end_day"),
        JsonHelp.Int(node, "requests"), JsonHelp.Double(node, "share_of_paid"), CreditFit.Parse(node, "fit"));
}

internal sealed record CreditFormula(string Kind, CreditFit? Overall, CreditFit? Active, IReadOnlyList<CreditSegment> Segments)
{
    public static CreditFormula Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object)
            return new CreditFormula("not_applicable", null, null, []);
        var segments = new List<CreditSegment>();
        if (node.TryGetProperty("segments", out var rows) && rows.ValueKind == JsonValueKind.Array)
            foreach (var row in rows.EnumerateArray())
                if (row.ValueKind == JsonValueKind.Object) segments.Add(CreditSegment.Parse(row));
        return new CreditFormula(JsonHelp.String(node, "kind", "not_applicable"), CreditFit.Parse(node, "overall"),
            CreditFit.Parse(node, "active"), segments);
    }
}

internal sealed record CreditPaidStats(int Requests, string Credits, double CreditsNum, long FreshInput, long CacheRead,
    long CacheWrite, long Output, long Tokens, double? TokensPerCredit, double? CreditPer1MOverall)
{
    public static CreditPaidStats Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object)
            return new CreditPaidStats(0, "0", 0, 0, 0, 0, 0, 0, null, null);
        string credits = JsonHelp.String(node, "credits", "0");
        double creditsNum = JsonHelp.Double(node, "credits_num")
            ?? (double.TryParse(credits, NumberStyles.Number, CultureInfo.InvariantCulture, out double parsed) ? parsed : 0);
        return new CreditPaidStats(JsonHelp.Int(node, "requests"), credits, creditsNum, JsonHelp.Long(node, "fresh_input"),
            JsonHelp.Long(node, "cache_read"), JsonHelp.Long(node, "cache_write"), JsonHelp.Long(node, "output"),
            JsonHelp.Long(node, "tokens"), JsonHelp.Double(node, "tokens_per_credit"), JsonHelp.Double(node, "credit_per_1m_overall"));
    }
}

internal sealed record CreditFreeStats(int Requests, long Tokens, long FreshInput, long CacheRead, long Output,
    double? OriginalCreditSum, int OriginalCreditRows)
{
    public static CreditFreeStats Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object)
            return new CreditFreeStats(0, 0, 0, 0, 0, null, 0);
        return new CreditFreeStats(JsonHelp.Int(node, "requests"), JsonHelp.Long(node, "tokens"),
            JsonHelp.Long(node, "fresh_input"), JsonHelp.Long(node, "cache_read"), JsonHelp.Long(node, "output"),
            JsonHelp.Double(node, "original_credit_sum"), JsonHelp.Int(node, "original_credit_rows"));
    }
}

internal sealed record CreditUnknownStats(int Requests, long Tokens, int ByokRequests)
{
    public static CreditUnknownStats Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object)
            return new CreditUnknownStats(0, 0, 0);
        return new CreditUnknownStats(JsonHelp.Int(node, "requests"), JsonHelp.Long(node, "tokens"), JsonHelp.Int(node, "byok_requests"));
    }
}

internal sealed record CreditMonthlyPoint(string Month, int Requests, int PaidRequests, int FreeRequests, int UnknownCreditRequests,
    double? FreeShare, string PaidCredits, long PaidTokens, long FreeTokens, double? PaidTokensPerCredit, double? BlendedTokensPerCredit,
    string PricingTag, double? ExactMatchRate, double? CreditPer1MOverall, double? BlendedCreditPer1MOverall, bool FitReliable,
    CreditRate3 FitCreditPer1M)
{
    public static CreditMonthlyPoint Parse(JsonElement node) => new(
        JsonHelp.String(node, "month"), JsonHelp.Int(node, "requests"), JsonHelp.Int(node, "paid_requests"),
        JsonHelp.Int(node, "free_requests"), JsonHelp.Int(node, "unknown_credit_requests"),
        JsonHelp.Double(node, "free_share_of_explicit"), JsonHelp.String(node, "paid_credits", "0"),
        JsonHelp.Long(node, "paid_tokens"), JsonHelp.Long(node, "free_tokens"),
        JsonHelp.Double(node, "paid_tokens_per_credit"), JsonHelp.Double(node, "blended_tokens_per_credit"),
        JsonHelp.String(node, "pricing_tag"), JsonHelp.Double(node, "exact_match_rate"),
        JsonHelp.Double(node, "credit_per_1m_overall"), JsonHelp.Double(node, "blended_credit_per_1m_overall"),
        JsonHelp.Bool(node, "fit_reliable"), CreditRate3.Parse(node, "fit_credit_per_1m"));
}

internal sealed record CreditModelItem(string Sku, string DisplayName, string Model, IReadOnlyList<string> UpstreamModels,
    string Kind, int Requests, long Tokens, CreditPaidStats Paid, double? BlendedTokensPerCredit, double? BlendedCreditPer1MOverall,
    CreditFreeStats Free, CreditUnknownStats Unknown, string AdjustmentCredits, CreditFormula Formula,
    IReadOnlyList<CreditMonthlyPoint> Monthly)
{
    public string Title => string.IsNullOrEmpty(DisplayName) ? Sku : DisplayName;
    public double? PaidTokensPerCredit => Paid.TokensPerCredit;

    public static CreditModelItem Parse(JsonElement node)
    {
        var upstream = new List<string>();
        if (node.TryGetProperty("upstream_models", out var list) && list.ValueKind == JsonValueKind.Array)
            foreach (var item in list.EnumerateArray())
                if (item.ValueKind == JsonValueKind.String && item.GetString() is { Length: > 0 } value) upstream.Add(value);
        var monthly = new List<CreditMonthlyPoint>();
        if (node.TryGetProperty("monthly", out var months) && months.ValueKind == JsonValueKind.Array)
            foreach (var item in months.EnumerateArray())
                if (item.ValueKind == JsonValueKind.Object) monthly.Add(CreditMonthlyPoint.Parse(item));
        return new CreditModelItem(
            JsonHelp.String(node, "sku"), JsonHelp.String(node, "display_name"), JsonHelp.String(node, "model"), upstream,
            JsonHelp.String(node, "kind"), JsonHelp.Int(node, "requests"), JsonHelp.Long(node, "tokens"),
            CreditPaidStats.Parse(node, "paid"), JsonHelp.Double(node, "blended_tokens_per_credit"),
            JsonHelp.Double(node, "blended_credit_per_1m_overall"), CreditFreeStats.Parse(node, "free"),
            CreditUnknownStats.Parse(node, "unknown_credit"), JsonHelp.String(node, "adjustment_credits", "0"),
            CreditFormula.Parse(node, "formula"), monthly);
    }
}

internal sealed record CreditAuxSource(string Source, int Requests, string Credits, double CreditsNum)
{
    public static CreditAuxSource Parse(JsonElement node) => new(
        JsonHelp.String(node, "source"), JsonHelp.Int(node, "requests"), JsonHelp.String(node, "credits", "0"),
        JsonHelp.Double(node, "credits_num") ?? 0);
}

internal sealed record CreditAuxInfo(int Requests, string Credits, double CreditsNum, IReadOnlyList<CreditAuxSource> BySource)
{
    public static CreditAuxInfo Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object)
            return new CreditAuxInfo(0, "0", 0, []);
        var sources = new List<CreditAuxSource>();
        if (node.TryGetProperty("by_source", out var rows) && rows.ValueKind == JsonValueKind.Array)
            foreach (var row in rows.EnumerateArray())
                if (row.ValueKind == JsonValueKind.Object) sources.Add(CreditAuxSource.Parse(row));
        return new CreditAuxInfo(JsonHelp.Int(node, "requests"), JsonHelp.String(node, "credits", "0"),
            JsonHelp.Double(node, "credits_num") ?? 0, sources);
    }
}

internal sealed record CreditPeriodSummary(int Requests, long Tokens, int PaidRequests, string PaidCredits, double PaidCreditsNum,
    long PaidTokens, int FreeRequests, long FreeTokens, int UnknownCreditRequests, long UnknownCreditTokens, int ByokRequests,
    double? PaidTokensPerCredit, double? BlendedTokensPerCredit, double? PaidCreditPer1MOverall, double? BlendedCreditPer1MOverall,
    int SkuCount, int PaidSkuCount, int FreeOnlySkuCount, int LinearSkuCount, int SegmentedSkuCount)
{
    public static CreditPeriodSummary Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var node) || node.ValueKind != JsonValueKind.Object)
            return new CreditPeriodSummary(0, 0, 0, "0", 0, 0, 0, 0, 0, 0, 0, null, null, null, null, 0, 0, 0, 0, 0);
        return new CreditPeriodSummary(
            JsonHelp.Int(node, "requests"), JsonHelp.Long(node, "tokens"), JsonHelp.Int(node, "paid_requests"),
            JsonHelp.String(node, "paid_credits", "0"), JsonHelp.Double(node, "paid_credits_num") ?? 0,
            JsonHelp.Long(node, "paid_tokens"), JsonHelp.Int(node, "free_requests"), JsonHelp.Long(node, "free_tokens"),
            JsonHelp.Int(node, "unknown_credit_requests"), JsonHelp.Long(node, "unknown_credit_tokens"),
            JsonHelp.Int(node, "byok_requests"), JsonHelp.Double(node, "paid_tokens_per_credit"),
            JsonHelp.Double(node, "blended_tokens_per_credit"), JsonHelp.Double(node, "paid_credit_per_1m_overall"),
            JsonHelp.Double(node, "blended_credit_per_1m_overall"), JsonHelp.Int(node, "sku_count"),
            JsonHelp.Int(node, "paid_sku_count"), JsonHelp.Int(node, "free_only_sku_count"),
            JsonHelp.Int(node, "linear_sku_count"), JsonHelp.Int(node, "segmented_sku_count"));
    }
}

internal sealed record CreditPeriodData(CreditPeriodSummary Summary, IReadOnlyList<CreditModelItem> Models, CreditAuxInfo Aux)
{
    public static CreditPeriodData Parse(JsonElement node)
    {
        var models = new List<CreditModelItem>();
        if (node.TryGetProperty("models", out var list) && list.ValueKind == JsonValueKind.Array)
            foreach (var item in list.EnumerateArray())
                if (item.ValueKind == JsonValueKind.Object) models.Add(CreditModelItem.Parse(item));
        return new CreditPeriodData(CreditPeriodSummary.Parse(node, "summary"), models, CreditAuxInfo.Parse(node, "aux"));
    }
}

internal sealed record CreditReport(string WorkbuddyStatus, string WorkbuddyReason, IReadOnlyDictionary<string, CreditPeriodData> Periods,
    IReadOnlyList<string> Notes)
{
    public static CreditReport? Parse(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            string status = "", reason = "";
            var periods = new Dictionary<string, CreditPeriodData>();
            if (root.TryGetProperty("workbuddy", out var workbuddy) && workbuddy.ValueKind == JsonValueKind.Object)
            {
                status = JsonHelp.String(workbuddy, "status");
                reason = JsonHelp.String(workbuddy, "reason");
                if (workbuddy.TryGetProperty("periods", out var periodMap) && periodMap.ValueKind == JsonValueKind.Object)
                    foreach (var period in periodMap.EnumerateObject())
                        if (period.Value.ValueKind == JsonValueKind.Object)
                            periods[period.Name] = CreditPeriodData.Parse(period.Value);
            }
            if (string.IsNullOrEmpty(status) && !string.IsNullOrEmpty(reason)) status = "error";
            var notes = new List<string>();
            if (root.TryGetProperty("notes", out var noteMap) && noteMap.ValueKind == JsonValueKind.Object)
                foreach (var note in noteMap.EnumerateObject())
                    if (note.Value.ValueKind == JsonValueKind.String && note.Value.GetString() is { Length: > 0 } text)
                        notes.Add(text);
            return new CreditReport(status, reason, periods, notes);
        }
        catch (JsonException) { return null; }
    }
}

internal static class JsonHelp
{
    public static string String(JsonElement e, string key, string fallback = "")
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(key, out var v) || v.ValueKind != JsonValueKind.String)
            return fallback;
        return v.GetString() ?? fallback;
    }

    public static double? Double(JsonElement e, string key)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(key, out var v) || v.ValueKind != JsonValueKind.Number)
            return null;
        return v.TryGetDouble(out double number) && double.IsFinite(number) ? number : null;
    }

    public static int Int(JsonElement e, string key)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(key, out var v)) return 0;
        if (v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out double number) && double.IsFinite(number))
            return (int)Math.Round(number);
        return 0;
    }

    public static long Long(JsonElement e, string key)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(key, out var v)) return 0;
        if (v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out double number) && double.IsFinite(number) && number >= 0)
            return (long)Math.Round(number);
        return 0;
    }

    public static bool Bool(JsonElement e, string key)
    {
        if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(key, out var v)) return false;
        return v.ValueKind == JsonValueKind.True;
    }
}
