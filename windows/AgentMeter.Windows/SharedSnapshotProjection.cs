using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace AgentMeter.Windows;

/// <summary>
/// 把共享后端（schema 6）的快照与配套投影（活动、预算、同步历史）整理成 Windows
/// 页面当前使用的显示模型。所有口径、价格与聚合都来自共享后端；这里只做展示映射，
/// 不再由 Windows 侧采集或重新实现业务规则。
/// </summary>
internal static class SharedSnapshotProjection
{
    static readonly (string Name, string Base)[] AccountSources =
    [
        ("Kimi Code", "kimi"), ("Claude Code", "claude"), ("DeepSeek API", "deepseek_api"),
        ("WorkBuddy", "workbuddy"), ("ZCode", "zcode"), ("Volcengine", "volcengine"),
        ("MiMo", "mimo"), ("Qoder CN", "qoder"), ("TRAE CN", "trae_cn")
    ];

    static readonly (string Name, string Base)[] HistorySources =
    [
        ("Codex", "codex"), ("Claude Code", "claude"), ("Gemini CLI", "gemini"),
        ("WorkBuddy", "workbuddy"), ("ZCode", "zcode"), ("DeepSeek Harness", "deepseek_harness"),
        ("Kimi Code", "kimi"), ("Kimi CLI（旧版）", "kimi_legacy"), ("OpenCode", "opencode"),
        ("MiniMax Code", "minimax_code"), ("MiMo Code", "mimo_code"), ("DevECo", "deveco")
    ];

    static readonly string[] Periods = ["today", "7d", "30d", "all"];
    static readonly string[] TotalFields = ["total_tokens", "requests", "fresh_input", "output", "reasoning", "cache_read", "cache_write", "unclassified"];
    static readonly string[] BreakdownFields = ["fresh_input", "output", "reasoning", "cache_read", "cache_write", "unclassified"];

    static readonly (string Id, string Name, string Series, string Rarity, string Description)[] Cards =
    [
        ("q5_50", "热身完毕", "five_hour", "common", "5 小时窗口用量达到 50% 即掉落"),
        ("q5_80", "八分饱", "five_hour", "rare", "5 小时窗口用量达到 80% 即掉落"),
        ("q5_90", "九成功力", "five_hour", "epic", "5 小时窗口用量达到 90% 即掉落"),
        ("q5_full", "满载而归", "five_hour", "legendary", "5 小时窗口用满即掉落"),
        ("q7_50", "周中漫步", "seven_day", "common", "7 天窗口用量达到 50% 即掉落"),
        ("q7_80", "周常达人", "seven_day", "rare", "7 天窗口用量达到 80% 即掉落"),
        ("q7_90", "极限一周", "seven_day", "epic", "7 天窗口用量达到 90% 即掉落"),
        ("q7_full", "七日满贯", "seven_day", "legendary", "7 天窗口用满即掉落"),
        ("rc_saved", "物尽其用", "reset_card", "epic", "重置卡在过期前用掉"),
        ("rc_wasted", "白白过期", "reset_card", "faded", "重置卡没用就过期了"),
        ("ck_daily", "每日签到", "checkin", "common", "领到当天的签到积分"),
        ("ck_7", "七日之约", "checkin", "rare", "连续签到满 7 天（每 7 天一张）"),
        ("ck_30", "月度全勤", "checkin", "epic", "连续签到满 30 天"),
        ("ck_100", "百日筑基", "checkin", "legendary", "连续签到满 100 天"),
        ("ck_task", "任务完成", "checkin", "common", "领到一份任务奖励"),
        ("ck_badge", "徽章猎人", "checkin", "rare", "任务奖励附带一枚官方徽章"),
        ("sp_welcome", "启程", "special", "rare", "打开卡册的第一天，收集从这里开始")
    ];

    static readonly HashSet<string> MedalCategories =
    [
        "day_peak", "lifetime", "streak", "apps", "record", "free",
        "cost_day", "cost_month", "cost_life", "img_day", "img_life", "img_streak", "creative"
    ];

    static readonly JsonSerializerOptions CompactOptions = new() { WriteIndented = false };

    internal static JsonObject Build(string snapshotJson, string? pricesJson, string? activityJson,
        string? budgetJson, string? syncHistoryJson, long now, bool syncStoreExists)
    {
        var snapshot = ParseObject(snapshotJson) ?? new JsonObject();
        var sources = (Get(snapshot, "sources") as JsonArray ?? []).OfType<JsonObject>().ToList();
        var byBase = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
        foreach (var source in sources)
        {
            string id = Str(source, "id");
            string baseId = id.Split('#')[0];
            if (baseId.Length > 0 && !byBase.ContainsKey(baseId)) byBase[baseId] = source;
        }
        long observed = (long?)Epoch(Get(snapshot, "collected_at")) ?? now;
        var prices = PriceInfo.Parse(pricesJson);
        var result = new JsonObject { ["version"] = 1, ["observed_at"] = observed };

        result["account"] = byBase.TryGetValue("codex", out var codex)
            ? FlattenAccount(codex)
            : new JsonObject { ["status"] = "disabled", ["reason"] = "disabled_in_config" };
        var other = new JsonObject();
        foreach (var (name, baseId) in AccountSources)
            other[name] = byBase.TryGetValue(baseId, out var source)
                ? FlattenAccount(source)
                : new JsonObject { ["status"] = "unavailable", ["reason"] = "not_configured" };
        var minimax = sources.Where(s => Str(s, "id").Split('#')[0] == "minimax_code")
            .OrderBy(s => Str(s, "id"), StringComparer.Ordinal).ToList();
        if (minimax.Count > 1 || minimax.Any(s => Str(s, "account_label").Length > 0))
        {
            var list = new JsonArray();
            foreach (var source in minimax) list.Add(FlattenAccount(source));
            other["MiniMax Code"] = list;
        }
        else if (minimax.Count == 1) other["MiniMax Code"] = FlattenAccount(minimax[0]);
        else other["MiniMax Code"] = new JsonObject { ["status"] = "unavailable", ["reason"] = "minimax_credential_not_connected" };
        result["other_accounts"] = other;

        var history = new JsonObject();
        var normalized = new List<(string Name, string Status, string Reason, JsonObject? Value)>();
        foreach (var (name, baseId) in HistorySources)
        {
            byBase.TryGetValue(baseId, out var source);
            JsonObject? value = null;
            string status, reason = "";
            if (source is null)
            {
                status = "unavailable"; reason = "source_unavailable";
            }
            else
            {
                var tokens = Get(Get(source, "metrics"), "tokens") as JsonObject;
                status = DisplayStatus(Str(tokens, "status", Str(source, "status")));
                reason = Str(tokens, "reason", DiagnosticReason(source));
                value = Get(tokens, "value")?.DeepClone() as JsonObject;
            }
            normalized.Add((name, status, reason, value));
            history[name] = CompactHistoryEntry(source, status, reason, value, prices, observed);
        }
        result["history"] = history;
        result["price_status"] = prices.Invalid ? "invalid" : "available";
        var codexSource = byBase.GetValueOrDefault("codex");
        var imageFiles = BuildImageFiles(codexSource);
        if (imageFiles is not null) result["image_files"] = imageFiles;
        result["daily_trend"] = RecentDailyTrend(normalized, observed);
        result["calendar_report"] = CalendarReport(normalized, observed);
        result["local_medals"] = BuildMedals(snapshot, normalized, ImageStatus(codexSource));
        result["activity"] = CompactActivity(ParseObject(activityJson), now);
        result["budget"] = ParseObject(budgetJson) ?? new JsonObject { ["status"] = "error", ["reason"] = "budget_calculation_failed" };
        result["forecast"] = ForecastProjection.Project(byBase.GetValueOrDefault("reset_forecast"), sources, now);
        result["quota_cards"] = BuildQuotaCards(snapshot);
        result["synced_quota"] = BuildSyncedQuota(sources, ParseObject(syncHistoryJson), syncStoreExists);
        return result;
    }

    internal static string Serialize(JsonObject value) => value.ToJsonString(CompactOptions);

    // ---- shared JSON helpers -------------------------------------------------

    static JsonNode? Get(JsonNode? node, string key) =>
        node is JsonObject obj && obj.TryGetPropertyValue(key, out var value) ? value : null;

    internal static string Str(JsonNode? node, string key, string fallback = "") =>
        Get(node, key) is JsonValue value && value.TryGetValue<string>(out var text) ? text : fallback;

    internal static double? Num(JsonNode? node, string key)
    {
        if (Get(node, key) is not JsonValue value) return null;
        double number;
        if (value.TryGetValue<double>(out var real)) number = real;
        else if (value.TryGetValue<long>(out var integer)) number = integer;
        else if (value.TryGetValue<decimal>(out var dec)) number = (double)dec;
        else return null;
        return double.IsFinite(number) ? number : null;
    }

    internal static long? Long(JsonNode? node, string key)
    {
        if (Get(node, key) is not JsonValue value) return null;
        if (value.TryGetValue<long>(out var integer)) return integer;
        if (value.TryGetValue<double>(out var number) && double.IsFinite(number)) return (long)Math.Round(number);
        return null;
    }

    internal static bool Bool(JsonNode? node, string key) =>
        Get(node, key) is JsonValue value && value.TryGetValue<bool>(out var flag) && flag;

    internal static double? Epoch(JsonNode? stamp)
    {
        if (stamp is JsonObject) return Num(stamp, "epoch_seconds");
        if (stamp is JsonValue value && value.TryGetValue<double>(out var number)) return number;
        return null;
    }

    static JsonObject? ParseObject(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try { return JsonNode.Parse(json) as JsonObject; } catch (JsonException) { return null; }
    }

    internal static string DisplayStatus(string? raw) => raw switch
    {
        "available" or "partial" or "error" => raw,
        "stale" => "partial",
        _ => "unavailable"
    };

    static string DiagnosticReason(JsonObject? source) => Str(Get(source, "diagnostics"), "reason");

    static string DecimalText(decimal value) => value.ToString(CultureInfo.InvariantCulture);

    // ---- account flattening --------------------------------------------------

    static JsonObject FlattenAccount(JsonObject source)
    {
        var output = new JsonObject { ["status"] = DisplayStatus(Str(source, "status")) };
        string reason = DiagnosticReason(source);
        if (reason.Length > 0) output["reason"] = reason;
        var metrics = Get(source, "metrics") as JsonObject;
        if (metrics is not null)
            foreach (string key in new[] { "quota", "credits", "reset_cards" })
                if (metrics.TryGetPropertyValue(key, out var metric) && metric is not null)
                    output[key] = metric.DeepClone();
        if (Get(source, "subscription") is JsonObject subscription)
            output["subscription"] = subscription.DeepClone();
        string label = Str(source, "account_label");
        if (label.Length > 0) output["label"] = label;
        return output;
    }

    // ---- history compaction --------------------------------------------------

    static JsonObject CompactHistoryEntry(JsonObject? source, string status, string reason, JsonObject? value,
        PriceInfo prices, long observed)
    {
        if (value is null)
        {
            return new JsonObject
            {
                ["status"] = status, ["reason"] = reason.Length > 0 ? reason : null, ["value"] = null
            };
        }
        var periods = Get(value, "periods") as JsonObject;
        var allTotals = Get(Get(periods, "all"), "totals") as JsonObject;
        if (allTotals is not null && Num(allTotals, "requests") == 0)
        {
            return new JsonObject
            {
                ["status"] = status == "partial" ? "partial" : "not_provided",
                ["reason"] = status == "partial" ? reason : "history_no_usage_records",
                ["value"] = null
            };
        }
        var costMetric = Get(Get(source, "metrics"), "cost") as JsonObject;
        var costPeriods = Get(Get(costMetric, "value"), "periods") as JsonObject;
        var selected = new JsonObject();
        var aliasesByPeriod = new Dictionary<string, Dictionary<string, HashSet<string>>>(StringComparer.Ordinal);
        var originalGroupsByPeriod = new Dictionary<string, JsonArray?>(StringComparer.Ordinal);
        foreach (string period in Periods)
        {
            var bucket = Get(periods, period) as JsonObject;
            var totals = Get(bucket, "totals") as JsonObject;
            if (totals is null || !totals.ContainsKey("total_tokens")) continue;
            var totalsOut = new JsonObject();
            foreach (string key in TotalFields)
                if (totals.TryGetPropertyValue(key, out var item) && item is not null) totalsOut[key] = item.DeepClone();
            var selectedPeriod = new JsonObject { ["totals"] = totalsOut };
            var sourceGroups = Get(bucket, "groups") as JsonArray;
            originalGroupsByPeriod[period] = sourceGroups;
            if (sourceGroups is not null)
            {
                var grouped = new Dictionary<string, long>(StringComparer.Ordinal);
                var aliases = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
                bool invalid = false;
                foreach (var row in sourceGroups)
                {
                    if (row is not JsonObject group) { invalid = true; continue; }
                    string model = Str(group, "model");
                    double? rawCount = Num(group, "total_tokens");
                    bool validCount = rawCount.HasValue && rawCount.Value >= 0 && Math.Floor(rawCount.Value) == rawCount.Value;
                    if (model.Length is > 0 and < 120 && validCount)
                    {
                        string safeName = prices.SafeName(model);
                        if (safeName == "未识别模型") invalid = true;
                        long count = (long)rawCount!.Value;
                        grouped[safeName] = grouped.GetValueOrDefault(safeName) + count;
                        if (!aliases.TryGetValue(safeName, out var originals))
                            aliases[safeName] = originals = new HashSet<string>(StringComparer.Ordinal);
                        originals.Add(model);
                    }
                    else invalid = true;
                }
                var ranked = grouped.Select(pair => (Model: pair.Key, Count: pair.Value))
                    .OrderByDescending(item => item.Count).ThenBy(item => item.Model, StringComparer.Ordinal).ToList();
                var groupsOut = new JsonArray();
                foreach (var item in ranked.Take(20))
                    groupsOut.Add(new JsonObject { ["model"] = item.Model, ["total_tokens"] = item.Count });
                selectedPeriod["groups"] = groupsOut;
                selectedPeriod["groups_truncated"] = ranked.Count > 20;
                selectedPeriod["groups_incomplete"] = invalid;
                aliasesByPeriod[period] = aliases;
            }
            selected[period] = selectedPeriod;
        }
        JsonObject? compactValue = null;
        if (selected.Count > 0)
        {
            compactValue = new JsonObject { ["periods"] = selected };
            var trend = SourceDailyTrend(status, value, observed);
            if (trend is not null) compactValue["daily_trend"] = trend;
        }
        var entry = new JsonObject
        {
            ["status"] = status, ["reason"] = reason.Length > 0 ? reason : null, ["value"] = compactValue
        };

        if (prices.HasModels && !prices.Invalid && costPeriods is not null)
        {
            var estimates = new JsonObject();
            foreach (string period in Periods)
            {
                var bucket = Get(periods, period) as JsonObject;
                var totals = Get(bucket, "totals") as JsonObject;
                var rawTotal = Num(totals, "total_tokens");
                var sourceGroups = originalGroupsByPeriod.GetValueOrDefault(period);
                if (rawTotal is double totalNumber && Math.Floor(totalNumber) == totalNumber && totalNumber == 0 &&
                    (sourceGroups is null || sourceGroups.Count == 0) &&
                    (status is "available" or "partial") &&
                    AllBreakdownZero(totals))
                {
                    estimates[period] = new JsonObject { ["amount_usd"] = "0", ["partial"] = status == "partial" };
                    continue;
                }
                if (!(status is "available" or "partial") || rawTotal is not double total || total <= 0 ||
                    sourceGroups is null || sourceGroups.Count == 0) continue;
                var costPeriod = Get(costPeriods, period) as JsonObject;
                if (costPeriod is null) continue;
                var modelCosts = Get(costPeriod, "models") as JsonObject;
                var selectedPeriod = Get(selected, period) as JsonObject;
                if (selectedPeriod is not null && modelCosts is not null && selectedPeriod["groups"] is JsonArray compactGroups &&
                    aliasesByPeriod.TryGetValue(period, out var aliases))
                {
                    var amounts = new JsonObject();
                    var unmatched = (Get(costPeriod, "unmatched_models") as JsonArray ?? [])
                        .OfType<JsonValue>().Select(v => v.TryGetValue<string>(out var s) ? s : "").Where(s => s.Length > 0).ToList();
                    var unsplit = (Get(costPeriod, "unsplit_models") as JsonArray ?? [])
                        .OfType<JsonValue>().Select(v => v.TryGetValue<string>(out var s) ? s : "").Where(s => s.Length > 0).ToHashSet(StringComparer.Ordinal);
                    foreach (var groupNode in compactGroups.OfType<JsonObject>())
                    {
                        string model = Str(groupNode, "model");
                        decimal amount = 0; bool known = false;
                        bool incomplete = status == "partial" || model == "未识别模型";
                        foreach (string original in aliases.GetValueOrDefault(model) ?? [])
                        {
                            if (modelCosts.TryGetPropertyValue(original, out var rawAmount) &&
                                rawAmount is JsonValue amountValue && amountValue.TryGetValue<string>(out var amountText) &&
                                decimal.TryParse(amountText, NumberStyles.Number, CultureInfo.InvariantCulture, out decimal parsed) &&
                                parsed >= 0 && parsed <= 1_000_000_000_000_000m)
                            {
                                amount += parsed; known = true;
                                if (unmatched.Any(name => name == original || name.StartsWith(original + " (", StringComparison.Ordinal)))
                                    incomplete = true;
                                if (unsplit.Contains(original) && prices.PeakFor(original) != 1.0) incomplete = true;
                            }
                            else incomplete = true;
                        }
                        if (known && amount <= 1_000_000_000_000_000m)
                            amounts[model] = new JsonObject { ["amount_usd"] = DecimalText(amount), ["partial"] = incomplete };
                    }
                    if (amounts.Count > 0) selectedPeriod["model_costs"] = amounts;
                }
                decimal periodAmount;
                if (Get(costPeriod, "amount") is JsonValue amountToken &&
                    amountToken.TryGetValue<string>(out var amountRaw) &&
                    decimal.TryParse(amountRaw, NumberStyles.Number, CultureInfo.InvariantCulture, out periodAmount) &&
                    periodAmount >= 0 && periodAmount <= 1_000_000_000_000_000m)
                {
                    long grouped = 0;
                    foreach (var row in sourceGroups.OfType<JsonObject>())
                        if (Num(row, "total_tokens") is double count && count >= 0 && Math.Floor(count) == count)
                            grouped += (long)count;
                    var unmatched = Get(costPeriod, "unmatched_models") as JsonArray;
                    bool peakMissing = false;
                    if (Get(costPeriod, "unsplit_models") is JsonArray unsplitArray)
                        foreach (var item in unsplitArray.OfType<JsonValue>())
                            if (item.TryGetValue<string>(out var model) && prices.PeakFor(model) != 1.0) peakMissing = true;
                    bool partial = status == "partial" || (unmatched is not null && unmatched.Count > 0) ||
                        grouped != (long)total || peakMissing;
                    estimates[period] = new JsonObject { ["amount_usd"] = DecimalText(periodAmount), ["partial"] = partial };
                }
            }
            if (estimates.Count > 0)
            {
                entry["estimates"] = estimates;
                if (Get(estimates, "today") is { } todayEstimate) entry["estimate"] = todayEstimate.DeepClone();
            }
        }
        return entry;
    }

    static bool AllBreakdownZero(JsonObject? totals)
    {
        if (totals is null) return true;
        foreach (string key in BreakdownFields)
            if (totals.ContainsKey(key) && Num(totals, key) != 0) return false;
        return true;
    }

    // ---- trends and calendar report -----------------------------------------

    static DateTime BeijingDate(long epoch) =>
        DateTimeOffset.FromUnixTimeSeconds(epoch).ToOffset(TimeSpan.FromHours(8)).Date;

    static JsonNode? SourceDailyTrend(string status, JsonObject value, long observed)
    {
        if (Get(value, "daily_buckets") is not JsonArray rows || rows.Count == 0) return null;
        DateTime today = BeijingDate(observed);
        var days = Enumerable.Range(0, 30).Select(offset => today.AddDays(-(29 - offset)).ToString("yyyy-MM-dd")).ToList();
        var totals = days.ToDictionary(day => day, _ => 0L, StringComparer.Ordinal);
        bool incomplete = status != "available";
        int validRows = 0;
        foreach (var rowNode in rows)
        {
            if (rowNode is not JsonObject row) { incomplete = true; continue; }
            string day = Str(row, "date");
            double? rawCount = Num(row, "tokens");
            if (!DateOnly.TryParseExact(day, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out _) ||
                rawCount is not double count || count < 0 || Math.Floor(count) != count)
            { incomplete = true; continue; }
            validRows++;
            if (totals.ContainsKey(day)) totals[day] += (long)count;
        }
        if (validRows == 0) return null;
        var outputDays = new JsonArray();
        foreach (string day in days) outputDays.Add(new JsonObject { ["date"] = day, ["tokens"] = totals[day] });
        return new JsonObject { ["days"] = outputDays, ["incomplete"] = incomplete };
    }

    static JsonNode? RecentDailyTrend(List<(string Name, string Status, string Reason, JsonObject? Value)> history, long observed)
    {
        DateTime today = BeijingDate(observed);
        var days = Enumerable.Range(0, 7).Select(offset => today.AddDays(-(6 - offset)).ToString("yyyy-MM-dd")).ToList();
        var totals = days.ToDictionary(day => day, _ => 0L, StringComparer.Ordinal);
        int sources = 0; bool incomplete = false;
        foreach (var item in history)
        {
            string reason = item.Reason;
            if (item.Status is "error" or "partial" ||
                (item.Status == "unavailable" && reason.Length > 0 && !reason.EndsWith("_not_found", StringComparison.Ordinal)))
                incomplete = true;
            if (item.Value is null) continue;
            var periods = Get(item.Value, "periods") as JsonObject;
            var allTotals = Get(Get(periods, "all"), "totals") as JsonObject;
            if (Num(allTotals, "requests") == 0) continue;
            if (Get(item.Value, "daily_buckets") is not JsonArray rows) { incomplete = true; continue; }
            sources++;
            foreach (var rowNode in rows)
            {
                if (rowNode is not JsonObject row) { incomplete = true; continue; }
                string day = Str(row, "date");
                double? rawCount = Num(row, "tokens");
                if (day.Length != 10 || rawCount is not double count || count < 0 || Math.Floor(count) != count)
                { incomplete = true; continue; }
                if (totals.ContainsKey(day)) totals[day] += (long)count;
            }
        }
        if (sources == 0) return null;
        var outputDays = new JsonArray();
        foreach (string day in days) outputDays.Add(new JsonObject { ["date"] = day, ["tokens"] = totals[day] });
        return new JsonObject { ["days"] = outputDays, ["sources"] = sources, ["incomplete"] = incomplete };
    }

    static JsonNode? CalendarReport(List<(string Name, string Status, string Reason, JsonObject? Value)> history, long observed)
    {
        DateTime today = BeijingDate(observed);
        DateTime week = today.AddDays(-(((int)today.DayOfWeek + 6) % 7));
        DateTime month = new(today.Year, today.Month, 1);
        DateTime lastMonth = month.AddMonths(-1);
        var bounds = new (string Kind, DateTime Previous, DateTime Current)[]
        {
            ("week", week.AddDays(-7), week), ("month", lastMonth, month)
        };
        var outPeriods = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
        foreach (var (kind, previous, current) in bounds)
        {
            int completed = Math.Max(0, Math.Min((today - current).Days, (current - previous).Days));
            outPeriods[kind] = new JsonObject
            {
                ["previous_start"] = previous.ToString("yyyy-MM-dd"),
                ["current_start"] = current.ToString("yyyy-MM-dd"),
                ["current_end"] = today.ToString("yyyy-MM-dd"),
                ["previous_tokens"] = 0, ["current_tokens"] = 0,
                ["comparable_days"] = completed,
                ["current_comparable_tokens"] = 0, ["previous_comparable_tokens"] = 0
            };
        }
        int sources = 0; bool incomplete = false;
        foreach (var item in history)
        {
            string reason = item.Reason;
            if (item.Status is "error" or "partial" ||
                (item.Status == "unavailable" && reason.Length > 0 && !reason.EndsWith("_not_found", StringComparison.Ordinal)))
                incomplete = true;
            if (item.Value is null) continue;
            var periods = Get(item.Value, "periods") as JsonObject;
            var allTotals = Get(Get(periods, "all"), "totals") as JsonObject;
            if (Num(allTotals, "requests") == 0) continue;
            if (Get(item.Value, "daily_buckets") is not JsonArray rows) { incomplete = true; continue; }
            sources++;
            foreach (var rowNode in rows)
            {
                if (rowNode is not JsonObject row) { incomplete = true; continue; }
                string rawDay = Str(row, "date");
                double? rawCount = Num(row, "tokens");
                if (!DateOnly.TryParseExact(rawDay, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var parsedDay) ||
                    rawCount is not double count || count < 0 || Math.Floor(count) != count)
                { incomplete = true; continue; }
                DateTime day = parsedDay.ToDateTime(TimeOnly.MinValue);
                foreach (var (kind, previous, current) in bounds)
                {
                    var target = outPeriods[kind];
                    if (day >= current && day <= today) target["current_tokens"] = (long)(Num(target, "current_tokens") ?? 0) + (long)count;
                    else if (day >= previous && day < current) target["previous_tokens"] = (long)(Num(target, "previous_tokens") ?? 0) + (long)count;
                    int elapsed = (int)(Num(target, "comparable_days") ?? 0);
                    if (day >= current && day < current.AddDays(elapsed))
                        target["current_comparable_tokens"] = (long)(Num(target, "current_comparable_tokens") ?? 0) + (long)count;
                    else if (day >= previous && day < previous.AddDays(elapsed))
                        target["previous_comparable_tokens"] = (long)(Num(target, "previous_comparable_tokens") ?? 0) + (long)count;
                }
            }
        }
        if (sources == 0) return null;
        var periodsOut = new JsonObject();
        foreach (var pair in outPeriods) periodsOut[pair.Key] = pair.Value;
        return new JsonObject { ["periods"] = periodsOut, ["sources"] = sources, ["incomplete"] = incomplete, ["timezone"] = "Asia/Shanghai" };
    }

    // ---- images, medals, cards ----------------------------------------------

    static JsonObject? BuildImageFiles(JsonObject? codex)
    {
        var metric = Get(Get(codex, "metrics"), "image_generation") as JsonObject;
        if (metric is null) return null;
        string status = Str(metric, "status");
        if (status is "available" or "partial")
        {
            var periods = ImagePeriods(metric);
            if (periods is not null)
                return new JsonObject
                {
                    ["status"] = "available", ["reason"] = null,
                    ["value"] = new JsonObject
                    {
                        ["periods"] = periods, ["basis"] = "codex_generated_images_png_files",
                        ["time_basis"] = "file_modified_time"
                    }
                };
            // The legacy compact view drops an incomplete image metric entirely.
            return null;
        }
        string reason = Str(metric, "reason");
        if (status == "error")
            return new JsonObject
            {
                ["status"] = "error",
                ["reason"] = reason.Length > 0 ? reason : "codex_image_parse_failed",
                ["value"] = null
            };
        return new JsonObject { ["status"] = "unavailable", ["reason"] = reason.Length > 0 ? reason : null, ["value"] = null };
    }

    static JsonObject? ImagePeriods(JsonObject metric)
    {
        if (Get(metric, "value") is not JsonObject value || Get(value, "periods") is not JsonObject sourcePeriods)
            return null;
        var periods = new JsonObject();
        var counts = new List<long>();
        foreach (string key in Periods)
        {
            double? raw = Num(Get(sourcePeriods, key), "images");
            if (raw is not double count || count < 0 || count > 50000 || Math.Floor(count) != count) return null;
            counts.Add((long)count);
            periods[key] = new JsonObject { ["files"] = (long)count };
        }
        if (counts[0] > counts[1] || counts[1] > counts[2] || counts[2] > counts[3]) return null;
        return periods;
    }

    static string ImageStatus(JsonObject? codex)
    {
        var metric = Get(Get(codex, "metrics"), "image_generation") as JsonObject;
        if (metric is null) return "not_available";
        string status = Str(metric, "status");
        if (status is "available" or "partial")
            return ImagePeriods(metric) is not null ? "available" : "incomplete";
        return status == "error" ? "incomplete" : "not_available";
    }

    static JsonNode? BuildMedals(JsonObject snapshot, List<(string Name, string Status, string Reason, JsonObject? Value)> history, string imageStatus)
    {
        if (Get(snapshot, "collection") is not JsonObject collection || Get(collection, "medals") is not JsonArray medals) return null;
        var rows = new JsonArray();
        foreach (var node in medals)
        {
            if (node is not JsonObject medal || !MedalCategories.Contains(Str(medal, "category"))) continue;
            var row = new JsonObject();
            foreach (string key in new[] { "id", "name", "category", "category_name", "target", "unit", "tier", "value", "progress", "earned", "earned_on" })
                if (medal.TryGetPropertyValue(key, out var value)) row[key] = value?.DeepClone();
            rows.Add(row);
        }
        if (rows.Count == 0) return null;
        bool incomplete = false; int availableSources = 0;
        foreach (var item in history)
        {
            if (item.Status is "error" or "partial" ||
                (item.Status == "unavailable" && item.Reason.Length > 0 && !item.Reason.EndsWith("_not_found", StringComparison.Ordinal)))
                incomplete = true;
            if (item.Status is "available" or "partial") availableSources++;
        }
        int earned = 0;
        foreach (var row in rows.OfType<JsonObject>()) if (Bool(row, "earned")) earned++;
        var stats = Get(collection, "stats") as JsonObject;
        return new JsonObject
        {
            ["medals"] = rows,
            ["sources"] = availableSources + (imageStatus == "available" ? 1 : 0),
            ["incomplete"] = incomplete,
            ["cost_status"] = availableSources == 0 ? "not_available" : incomplete ? "incomplete" : "available",
            ["image_status"] = imageStatus,
            ["earned"] = earned,
            ["total"] = rows.Count,
            ["active_days"] = (long)(Num(stats, "active_days") ?? 0),
            ["timezone"] = "Asia/Shanghai"
        };
    }

    static JsonObject BuildQuotaCards(JsonObject snapshot)
    {
        var counts = new Dictionary<string, long>(StringComparer.Ordinal);
        if (Get(Get(snapshot, "collection"), "cards") is JsonObject cards)
            foreach (var pair in cards)
                if (pair.Value is JsonObject entry && Num(entry, "count") is double count &&
                    count >= 0 && Math.Floor(count) == count)
                    counts[pair.Key] = (long)count;
        var list = new JsonArray();
        int distinct = 0;
        foreach (var card in Cards)
        {
            long count = counts.GetValueOrDefault(card.Id);
            if (count > 0) distinct++;
            list.Add(new JsonObject
            {
                ["id"] = card.Id, ["name"] = card.Name, ["series"] = card.Series, ["rarity"] = card.Rarity,
                ["description"] = card.Description, ["count"] = count
            });
        }
        return new JsonObject { ["status"] = "available", ["cards"] = list, ["distinct"] = distinct };
    }

    // ---- activity, sync quota ------------------------------------------------

    static readonly (string Id, string Name)[] ActivityNames =
    [
        ("codex", "Codex"), ("codex_images", "Codex 生图"), ("zcode", "ZCode"), ("kimi", "Kimi Code"),
        ("kimi_desktop", "Kimi 桌面端"), ("kimi_legacy", "Kimi CLI（旧版）"),
        ("deepseek_harness", "DeepSeek Harness"), ("claude", "Claude Code"), ("gemini", "Gemini CLI"),
        ("opencode", "OpenCode"), ("mimo_code", "MiMo Code"), ("deveco", "DevECo")
    ];

    internal static JsonObject CompactActivity(JsonObject? payload, long now)
    {
        if (payload is null) return new JsonObject { ["status"] = "error", ["apps"] = new JsonArray() };
        var names = ActivityNames.ToDictionary(pair => pair.Id, pair => pair.Name, StringComparer.Ordinal);
        var groups = new Dictionary<string, (int Sessions, int Recent, long Last)>(StringComparer.Ordinal);
        var invalidSources = new HashSet<string>(StringComparer.Ordinal);
        if (Get(payload, "activities") is JsonArray activities)
        {
            foreach (var node in activities)
            {
                if (node is not JsonObject row) continue;
                string app = Str(row, "app");
                if (!names.ContainsKey(app)) continue;
                double? stamp = Epoch(Get(row, "last_event_at"));
                if (stamp is not double value || value < 0 || value > now)
                { invalidSources.Add(app); continue; }
                var current = groups.GetValueOrDefault(app);
                current.Sessions++;
                if (now - value <= 15 * 60) current.Recent++;
                current.Last = Math.Max(current.Last, (long)value);
                groups[app] = current;
            }
        }
        var meta = Get(payload, "sources_meta") as JsonObject;
        bool incomplete = invalidSources.Count > 0 || meta is null;
        if (meta is not null)
            foreach (var pair in meta)
            {
                if (pair.Value is not JsonObject item) continue;
                string status = Str(item, "status"), reason = Str(item, "reason");
                if (status is "error" or "partial") incomplete = true;
                else if (status == "not_connected" && reason.Length > 0 &&
                         !reason.EndsWith("_not_found", StringComparison.Ordinal) && reason != "disabled_by_user")
                    incomplete = true;
            }
        var sources = new JsonObject();
        if (meta is not null)
            foreach (var (id, name) in ActivityNames)
            {
                if (Get(meta, id) is not JsonObject item) continue;
                string status = Str(item, "status"), reason = Str(item, "reason");
                string mapped;
                if (status is "available" or "partial")
                    mapped = status == "partial" || invalidSources.Contains(id) ? "partial" : "available";
                else if (status == "not_connected" && reason == "disabled_by_user") mapped = "disabled";
                else if (status == "not_connected" && reason.EndsWith("_not_found", StringComparison.Ordinal)) mapped = "not_found";
                else mapped = "unavailable";
                sources[name] = mapped;
            }
        var apps = groups.Select(pair => new
            {
                Name = names[pair.Key], Sessions = pair.Value.Sessions,
                RecentUpdates = pair.Value.Recent, LastUpdated = pair.Value.Last
            }).OrderByDescending(item => item.RecentUpdates).ThenByDescending(item => item.LastUpdated)
            .ThenBy(item => item.Name, StringComparer.Ordinal).ToList();
        var outputApps = new JsonArray();
        foreach (var app in apps)
            outputApps.Add(new JsonObject
            {
                ["name"] = app.Name, ["sessions"] = app.Sessions,
                ["recent_updates"] = app.RecentUpdates, ["last_updated"] = app.LastUpdated
            });
        return new JsonObject
        {
            ["status"] = incomplete ? "partial" : "available",
            ["window_hours"] = 24, ["idle_minutes"] = 15, ["observed_at"] = now,
            ["sources"] = sources, ["apps"] = outputApps
        };
    }

    static JsonObject BuildSyncedQuota(List<JsonObject> sources, JsonObject? syncHistory, bool syncStoreExists)
    {
        if (syncHistory is null) return new JsonObject { ["status"] = syncStoreExists ? "unavailable" : "disabled", ["accounts"] = new JsonArray() };
        if (!syncStoreExists) return new JsonObject { ["status"] = "disabled", ["accounts"] = new JsonArray() };
        var known = LocalKnownAccounts(sources);
        var deviceNames = new Dictionary<string, string>(StringComparer.Ordinal);
        if (Get(syncHistory, "devices") is JsonArray devices)
            foreach (var node in devices.OfType<JsonObject>())
            {
                string device = Str(node, "device");
                if (device.Length > 0) deviceNames[device] = Str(node, "name");
            }
        if (Get(syncHistory, "remote_quota") is not JsonArray remote) return new JsonObject { ["status"] = "available", ["accounts"] = new JsonArray() };
        var groups = new Dictionary<string, Dictionary<string, JsonObject>>(StringComparer.Ordinal);
        foreach (var node in remote.OfType<JsonObject>())
        {
            string account = Str(node, "account");
            double? remaining = Num(node, "remaining_percent");
            if (account.Length == 0 || known.Contains(account) || remaining is null) continue;
            var windows = groups.TryGetValue(account, out var existing)
                ? existing : groups[account] = new Dictionary<string, JsonObject>(StringComparer.Ordinal);
            string key = Str(node, "bucket") + "\u0001" + Str(node, "window");
            double observed = Num(node, "observed_at") ?? 0;
            if (!windows.TryGetValue(key, out var existingRow) || observed >= (Num(existingRow, "observed_at") ?? 0))
                windows[key] = (JsonObject)node.DeepClone();
        }
        var accounts = new JsonArray();
        foreach (string account in groups.Keys.OrderBy(key => key, StringComparer.Ordinal))
        {
            var rows = groups[account].OrderBy(pair => pair.Key, StringComparer.Ordinal).Select(pair => pair.Value).ToList();
            var newest = rows.OrderByDescending(row => Num(row, "observed_at") ?? 0).First();
            string provider = Str(newest, "provider");
            if (provider.Length == 0) provider = account.Split('~')[0];
            if (provider is "mcode" or "minimax") provider = "minimax_code";
            string device = Str(newest, "device");
            string name = deviceNames.GetValueOrDefault(device) ?? "";
            var values = new JsonArray();
            foreach (var row in rows)
            {
                double? reset = Num(row, "resets_at");
                values.Add(new JsonObject
                {
                    ["bucket"] = Str(row, "bucket"), ["window"] = Str(row, "window"),
                    ["window_minutes"] = Num(row, "window_minutes") is double minutes ? JsonValue.Create(minutes) : null,
                    ["remaining_percent"] = Num(row, "remaining_percent") is double remaining ? JsonValue.Create(remaining) : null,
                    ["resets_at"] = reset.HasValue ? new JsonObject { ["epoch_seconds"] = (long)reset.Value } : null
                });
            }
            accounts.Add(new JsonObject
            {
                ["provider"] = provider, ["device"] = name,
                ["observed_at"] = Num(newest, "observed_at") is double stamp ? JsonValue.Create(stamp) : null,
                ["quota"] = new JsonObject { ["status"] = "available", ["value"] = values }
            });
        }
        return new JsonObject { ["status"] = "available", ["accounts"] = accounts };
    }

    static HashSet<string> LocalKnownAccounts(List<JsonObject> sources)
    {
        var usable = new List<(JsonObject Source, string Provider)>();
        var keyless = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var source in sources)
        {
            var quota = Get(Get(source, "metrics"), "quota") as JsonObject;
            if (quota is null || Str(quota, "status") is not ("available" or "partial")) continue;
            string provider = ProviderOf(source);
            usable.Add((source, provider));
            if (Str(source, "account_key").Length == 0)
                keyless[provider] = keyless.GetValueOrDefault(provider) + 1;
        }
        var known = new HashSet<string>(StringComparer.Ordinal);
        foreach (var (source, provider) in usable)
        {
            var quota = Get(Get(source, "metrics"), "quota") as JsonObject;
            if (Get(quota, "value") is not JsonArray rows) continue;
            if (Str(source, "account_key").Length == 0 && keyless.GetValueOrDefault(provider) > 1) continue;
            string account = AccountOf(source);
            if (account.Length == 0) continue;
            bool any = false;
            foreach (var row in rows.OfType<JsonObject>())
            {
                string bucket = Str(row, "bucket");
                if (bucket.Length > 0 && bucket.Length <= 64) { any = true; break; }
            }
            if (any) known.Add(account);
        }
        return known;
    }

    static string ProviderOf(JsonObject source) =>
        Str(source, "id").Split('#')[0].Split(':')[0];

    static string AccountOf(JsonObject source)
    {
        string key = Str(source, "account_key");
        return key.Length > 0 ? key : ProviderOf(source);
    }

    // ---- price matching (mirrors agent_meter.prices) ------------------------

    internal sealed class PriceInfo
    {
        public bool Invalid;
        public bool HasModels;
        readonly Dictionary<string, string> index = new(StringComparer.Ordinal);
        readonly Dictionary<string, string> aliases = new(StringComparer.Ordinal);
        readonly Dictionary<string, double> peakMultipliers = new(StringComparer.Ordinal);
        readonly Dictionary<string, string> defaultIndex = new(StringComparer.Ordinal);

        public static PriceInfo Parse(string? json)
        {
            var info = new PriceInfo();
            if (string.IsNullOrWhiteSpace(json)) { info.Invalid = true; return info; }
            try
            {
                if (JsonNode.Parse(json) is not JsonObject root) { info.Invalid = true; return info; }
                if (Get(root, "file_status") is JsonValue fileStatus &&
                    fileStatus.TryGetValue<string>(out var statusText) && statusText == "invalid")
                    info.Invalid = true;
                if (Get(root, "default_patterns") is JsonArray defaults)
                    foreach (var node in defaults)
                        if (node is JsonValue value && value.TryGetValue<string>(out var pattern))
                        {
                            string key = Normalize(pattern);
                            if (key.Length > 0) info.defaultIndex[key] = pattern;
                        }
                if (Get(root, "models") is not JsonObject models) { info.Invalid = true; return info; }
                if (Get(root, "aliases") is JsonObject aliasMap)
                    foreach (var pair in aliasMap)
                        if (pair.Value is JsonValue value && value.TryGetValue<string>(out var target))
                            info.aliases[Normalize(pair.Key)] = target;
                foreach (var pair in models)
                {
                    if (pair.Value is not JsonObject row) continue;
                    string normalized = Normalize(pair.Key);
                    if (normalized.Length > 0) info.index[normalized] = pair.Key;
                    double peak = Num(row, "peak_multiplier") ?? 1.0;
                    info.peakMultipliers[pair.Key] = peak;
                }
                info.HasModels = info.index.Count > 0;
            }
            catch (JsonException) { return new PriceInfo { Invalid = true }; }
            return info;
        }

        internal static string Normalize(string? name)
        {
            if (string.IsNullOrEmpty(name)) return "";
            int slash = name.LastIndexOf('/');
            string tail = (slash >= 0 ? name[(slash + 1)..] : name).Trim().ToLowerInvariant();
            return tail.Replace('.', '-');
        }

        public string? Match(string model)
        {
            string key = Normalize(model);
            if (key.Length == 0) return null;
            if (aliases.TryGetValue(key, out var bound) && Normalize(bound) != key)
            {
                string targetKey = Normalize(bound);
                if (index.TryGetValue(targetKey, out var boundPattern)) return boundPattern;
                foreach (var candidate in index.Keys)
                    if (targetKey.Contains(candidate, StringComparison.Ordinal)) return index[candidate];
            }
            if (index.TryGetValue(key, out var exact)) return exact;
            string? best = null;
            foreach (string candidate in index.Keys)
                if (key.Contains(candidate, StringComparison.Ordinal) && (best is null || candidate.Length > best.Length))
                    best = candidate;
            return best is not null ? index[best] : null;
        }

        public string SafeName(string model)
        {
            string key = Normalize(model);
            return key.Length > 0 && defaultIndex.TryGetValue(key, out var pattern) ? pattern : "未识别模型";
        }

        public double PeakFor(string model)
        {
            string? pattern = Match(model);
            return pattern is not null && peakMultipliers.TryGetValue(pattern, out var value) ? value : 1.0;
        }
    }
}
