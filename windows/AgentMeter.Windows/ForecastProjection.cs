using System.Text.Json.Nodes;

namespace AgentMeter.Windows;

/// <summary>
/// Windows 预测页的展示投影：复用共享后端的预测数据，只保留公开字段，
/// 权重与加权中位数口径与 agent_meter.forecast_pool 保持一致。
/// </summary>
internal static class ForecastProjection
{
    static readonly Dictionary<string, string> Names = new(StringComparer.Ordinal)
    {
        ["willreset"] = "WillReset", ["codex_reset"] = "Tibo Radar", ["codexreset_org"] = "Reset Monitor"
    };
    static readonly HashSet<string> Kinds =
        ["reset", "reset_preview", "preview", "banked", "credits", "limits", "boost", "milestone"];
    static readonly HashSet<string> DisabledReasons = ["disabled_by_user", "disabled_in_config", "local_only_mode"];
    const double UnknownConfidenceWeight = 0.4;
    const double CloseSpread = 15;
    const double Half = 0.5 - 1e-9;

    internal static JsonObject Project(JsonObject? source, List<JsonObject> allSources, long now)
    {
        if (source is null || DisabledReasons.Contains(SharedSnapshotProjection.Str(Get(source, "diagnostics"), "reason")))
            return new JsonObject { ["status"] = "disabled" };
        var output = Summary(source, now);
        var reserves = new JsonArray();
        foreach (var item in allSources)
        {
            var cards = Get(Get(Get(item, "metrics"), "reset_cards"), "value") as JsonObject;
            if (cards is null) continue;
            double? rawCount = SharedSnapshotProjection.Num(cards, "available_count");
            if (rawCount is not double countNumber || countNumber <= 0 || Math.Floor(countNumber) != countNumber) continue;
            long? nextExpiry = null;
            if (Get(cards, "cards") is JsonArray cardRows)
                foreach (var node in cardRows)
                {
                    double? stamp = SharedSnapshotProjection.Epoch(Get(node, "expires_at"));
                    if (stamp is double value && (nextExpiry is null || value < nextExpiry)) nextExpiry = (long)stamp;
                }
            string id = SharedSnapshotProjection.Str(item, "id");
            string provider = id.Split('#')[0];
            string label = SharedSnapshotProjection.Str(item, "account_label");
            if (label.Length == 0) label = provider;
            reserves.Add(new JsonObject
            {
                ["provider"] = provider, ["label"] = label,
                ["count"] = (long)countNumber,
                ["next_expiry"] = nextExpiry.HasValue ? JsonValue.Create(nextExpiry.Value) : null
            });
        }
        if (reserves.Count > 0) output["reserves"] = reserves;
        return output;
    }

    static JsonObject Summary(JsonObject source, long now)
    {
        var metrics = Get(source, "metrics") as JsonObject;
        var value = Get(Get(metrics, "reset_forecast"), "value") as JsonObject;
        if (value is null)
            return new JsonObject
            {
                ["status"] = "unavailable", ["reason"] = "reset_forecast_sources_unavailable", ["sources"] = new JsonArray()
            };
        var rows = new JsonArray();
        var ensembleRows = new List<JsonObject>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var item in Rows(Get(value, "sources")))
        {
            string key = SharedSnapshotProjection.Str(item, "source");
            if (!Names.ContainsKey(key) || !seen.Add(key)) continue;
            string state = SharedSnapshotProjection.Str(item, "status") is "available" or "stale"
                ? SharedSnapshotProjection.Str(item, "status") : "unavailable";
            var row = new JsonObject { ["name"] = Names[key], ["status"] = state };
            var normalized = new JsonObject { ["source"] = key, ["status"] = state };
            long? updated = Epoch(Get(item, "updated_at"));
            if (updated.HasValue)
            {
                row["updated_at"] = updated.Value;
                normalized["updated_at"] = new JsonObject { ["epoch_seconds"] = updated.Value };
            }
            foreach (string horizon in new[] { "24h", "48h" })
            {
                var (number, basis) = PooledValue(item, horizon);
                number = Number(number);
                if ((state is "available" or "stale") && number.HasValue)
                {
                    row[horizon] = number.Value;
                    row[horizon + "_basis"] = basis;
                    normalized[(basis == "published_answer" ? "headline_" : "raw_") + horizon] = number.Value;
                }
            }
            var reported = Get(item, "self_reported") as JsonObject ?? new JsonObject();
            var calibration = Get(reported, "calibration") ?? Get(reported, "backtest");
            calibration = Get(calibration, "24h");
            string confidence = SharedSnapshotProjection.Str(reported, "confidence");
            var calibration24 = Get(Get(Get(reported, "calibration") is JsonObject direct && direct.Count > 0
                ? direct : Get(reported, "backtest"), "24h"), "state");
            string calibrationState = calibration24 is JsonValue calibrationValue &&
                calibrationValue.TryGetValue<string>(out var stateText) ? stateText : "";
            normalized["self_reported"] = new JsonObject
            {
                ["confidence"] = confidence is "high" or "medium" or "low" ? confidence : null,
                ["calibration"] = new JsonObject
                {
                    ["24h"] = new JsonObject
                    {
                        ["state"] = calibrationState is "calibrated" or "experimental" ? calibrationState : null
                    }
                }
            };
            double? sample = RawNumber(Get(Get(item, "cadence"), "interval_sample"));
            bool validSample = sample.HasValue && sample >= 0 && Math.Floor(sample.Value) == sample.Value;
            normalized["cadence"] = new JsonObject
            {
                ["interval_sample"] = validSample ? JsonValue.Create((long)sample!.Value) : null
            };
            rows.Add(row);
            ensembleRows.Add(normalized);
        }
        var (horizons, used) = Combine(ensembleRows, now);
        var countdown = Get(Get(metrics, "known_reset_countdown"), "value") as JsonObject;
        var targets = new List<(string Kind, long Close, long? Open, JsonArray Releases)>();
        foreach (var item in Rows(Get(countdown, "targets")))
        {
            string kind = SharedSnapshotProjection.Str(item, "kind");
            long? close = Epoch(Get(item, "close_at"));
            long? opened = Epoch(Get(item, "open_at"));
            var names = Sources(item, "sources");
            if (kind is not ("promised_reset" or "typical_window") ||
                SharedSnapshotProjection.Str(item, "precision") != "window" ||
                !close.HasValue || names.Count == 0 || (opened.HasValue && opened > close)) continue;
            targets.Add((kind, close.Value, opened, names));
        }
        targets = targets.OrderBy(item => item.Kind != "promised_reset").ThenBy(item => item.Close).Take(6).ToList();
        var targetRows = new JsonArray();
        foreach (var target in targets)
        {
            targetRows.Add(new JsonObject
            {
                ["kind"] = target.Kind,
                ["open_at"] = target.Open.HasValue ? JsonValue.Create(target.Open.Value) : null,
                ["close_at"] = target.Close, ["sources"] = target.Releases
            });
        }
        var history = new List<(long Announced, JsonObject Row)>();
        foreach (var item in Rows(Get(value, "history_events")))
        {
            long? announced = Epoch(Get(item, "announced_at"));
            var names = Sources(item, "sources");
            if (!announced.HasValue || names.Count == 0) continue;
            string kind = SharedSnapshotProjection.Str(item, "kind");
            history.Add((announced.Value, new JsonObject
            {
                ["kind"] = Kinds.Contains(kind) ? kind : "event",
                ["announced_at"] = announced.Value,
                ["effective_at"] = Epoch(Get(item, "effective_at")) is long effective ? JsonValue.Create(effective) : null,
                ["confirmed"] = SharedSnapshotProjection.Bool(item, "confirmed"),
                ["sources"] = names
            }));
        }
        var historyRows = new JsonArray();
        foreach (var item in history.OrderByDescending(entry => entry.Announced).Take(40)) historyRows.Add(item.Row);
        string sourceStatusText = SharedSnapshotProjection.Str(source, "status");
        string cacheState = SharedSnapshotProjection.Str(value, "cache_state");
        return new JsonObject
        {
            ["status"] = sourceStatusText is "available" or "partial" or "stale" ? sourceStatusText : "unavailable",
            ["cache_state"] = cacheState is "fresh" or "stale" or "served_from_cache" ? cacheState : null,
            ["sources"] = rows, ["ensemble"] = horizons, ["targets"] = targetRows, ["history"] = historyRows,
            ["promises"] = PromiseRows(value), ["news"] = NewsProjection(value)
        };
    }

    static JsonArray Sources(JsonObject item, string key)
    {
        var output = new JsonArray();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        if (Get(item, key) is JsonArray list)
            foreach (var node in list)
                if (node is JsonValue value && value.TryGetValue<string>(out var source) &&
                    Names.ContainsKey(source) && seen.Add(source)) output.Add(Names[source]);
        return output;
    }

    static List<JsonObject> Rows(JsonNode? value) =>
        value is JsonArray list ? list.OfType<JsonObject>().ToList() : [];

    static JsonNode? Get(JsonNode? node, string key) =>
        node is JsonObject obj && obj.TryGetPropertyValue(key, out var value) ? value : null;

    static long? Epoch(JsonNode? stamp)
    {
        double? value = stamp is JsonObject obj ? RawNumber(Get(obj, "epoch_seconds")) : null;
        return value is double number && number >= 0 && number <= 253402300799.0 ? (long)number : null;
    }

    static double? Number(JsonNode? node)
    {
        if (node is not JsonValue value || !value.TryGetValue<double>(out var number)) return null;
        return double.IsFinite(number) && number >= 0 && number <= 100 ? number : null;
    }

    static double? RawNumber(JsonNode? node)
    {
        if (node is not JsonValue value || !value.TryGetValue<double>(out var number)) return null;
        return double.IsFinite(number) ? number : null;
    }

    static string? SafeText(JsonNode? node, int limit)
    {
        if (node is JsonValue value && value.TryGetValue<string>(out var text) &&
            text.Length > 0 && text.Length <= limit) return text;
        return null;
    }

    static string? SafeUrl(JsonNode? node, int limit = 500)
    {
        if (node is JsonValue value && value.TryGetValue<string>(out var text) &&
            text.Length <= limit && (text.StartsWith("https://", StringComparison.Ordinal) ||
            text.StartsWith("http://", StringComparison.Ordinal))) return text;
        return null;
    }

    static JsonNode? SafeNumber(double? value) => value.HasValue ? JsonValue.Create(value.Value) : null;

    static JsonNode? PromiseRows(JsonObject value)
    {
        var rows = new JsonArray();
        foreach (var item in Rows(Get(value, "promises")).Take(10))
        {
            string source = SharedSnapshotProjection.Str(item, "source");
            if (!Names.ContainsKey(source)) continue;
            rows.Add(new JsonObject
            {
                ["source"] = source, ["name"] = Names[source],
                ["label"] = SafeText(Get(item, "label"), 80),
                ["quote"] = SafeText(Get(item, "quote"), 400),
                ["url"] = SafeUrl(Get(item, "url")),
                ["at"] = Epoch(Get(item, "at")) is long at ? JsonValue.Create(at) : null,
                ["has_clock"] = SharedSnapshotProjection.Bool(item, "has_clock"),
                ["floor_percent"] = SafeNumber(Number(Get(item, "floor_percent"))),
                ["open_at"] = Epoch(Get(item, "open_at")) is long openAt ? JsonValue.Create(openAt) : null,
                ["close_at"] = Epoch(Get(item, "close_at")) is long closeAt ? JsonValue.Create(closeAt) : null,
                ["target_at"] = Epoch(Get(item, "target_at")) is long targetAt ? JsonValue.Create(targetAt) : null,
                ["target_kind"] = SafeText(Get(item, "target_kind"), 30),
                ["time_zone"] = SafeText(Get(item, "time_zone"), 40)
            });
        }
        return rows;
    }

    static JsonNode? NewsProjection(JsonObject value)
    {
        if (Get(value, "news") is not JsonObject raw) return null;
        var events = new JsonArray();
        foreach (var item in Rows(Get(raw, "events")).Take(40))
        {
            string provider = SharedSnapshotProjection.Str(item, "provider");
            long? announced = Epoch(Get(item, "announced_at"));
            if (provider.Length == 0 || provider.Length > 30 || !announced.HasValue) continue;
            events.Add(new JsonObject
            {
                ["provider"] = provider,
                ["kind"] = SafeText(Get(item, "kind"), 20) ?? "event",
                ["scope"] = SafeText(Get(item, "scope"), 24),
                ["announced_at"] = announced.Value,
                ["usable_until"] = Epoch(Get(item, "usable_until")) is long usable ? JsonValue.Create(usable) : null,
                ["summary"] = SafeText(Get(item, "summary"), 400),
                ["url"] = SafeUrl(Get(item, "url")),
                ["reset_type"] = SafeText(Get(item, "reset_type"), 20),
                ["verification"] = SafeText(Get(item, "verification"), 20)
            });
        }
        var providers = new JsonObject();
        if (Get(raw, "providers") is JsonObject rawProviders)
            foreach (var pair in rawProviders)
            {
                if (pair.Key.Length == 0 || pair.Key.Length > 30 || pair.Value is not JsonObject row) continue;
                providers[pair.Key] = new JsonObject
                {
                    ["name"] = SafeText(Get(row, "name"), 40) ?? pair.Key,
                    ["resets"] = NonNegativeInt(Get(row, "resets")),
                    ["banked"] = NonNegativeInt(Get(row, "banked")),
                    ["last_reset_at"] = Epoch(Get(row, "last_reset_at")) is long lastReset ? JsonValue.Create(lastReset) : null,
                    ["last_banked_at"] = Epoch(Get(row, "last_banked_at")) is long lastBanked ? JsonValue.Create(lastBanked) : null
                };
            }
        var feeds = new JsonArray();
        foreach (var item in Rows(Get(raw, "feeds")).Take(10))
        {
            string source = SharedSnapshotProjection.Str(item, "source");
            if (source.Length == 0 || source.Length > 30) continue;
            string status = SharedSnapshotProjection.Str(item, "status");
            feeds.Add(new JsonObject
            {
                ["source"] = source,
                ["name"] = SafeText(Get(item, "name"), 40) ?? source,
                ["site"] = SafeUrl(Get(item, "site")),
                ["status"] = status is "available" or "stale" or "error" ? status : "error",
                ["reason"] = SafeText(Get(item, "reason"), 60),
                ["observed_at"] = Epoch(Get(item, "observed_at")) is long observed ? JsonValue.Create(observed) : null
            });
        }
        return new JsonObject { ["events"] = events, ["providers"] = providers, ["feeds"] = feeds };
    }

    static long NonNegativeInt(JsonNode? node)
    {
        if (node is JsonValue value && value.TryGetValue<bool>(out _)) return 0;
        double? number = RawNumber(node);
        return number.HasValue && number >= 0 ? (long)number.Value : 0;
    }

    // ---- shared pooling (agent_meter.forecast_pool) -------------------------

    static (double? Value, string Basis) PooledValue(JsonObject row, string horizon)
    {
        if (Get(row, "headline_" + horizon) is JsonValue headline &&
            headline.TryGetValue<double>(out var published) && double.IsFinite(published))
            return (published, "published_answer");
        if (Get(row, "raw_" + horizon) is JsonValue raw &&
            raw.TryGetValue<double>(out var model) && double.IsFinite(model))
            return (model, "cadence_model_fallback");
        return (null, "no_answer");
    }

    static double Round2(double value) => Math.Round(value, 2, MidpointRounding.ToEven);
    static double Round4(double value) => Math.Round(value, 4, MidpointRounding.ToEven);

    static double? ScoreSource(JsonObject row, long now)
    {
        string status = SharedSnapshotProjection.Str(row, "status");
        if (status is not ("available" or "stale")) return null;
        double? age = null;
        long? stamp = Epoch(Get(row, "updated_at"));
        if (stamp.HasValue) age = Math.Max(0, Round2((now - stamp.Value) / 3600.0));
        double? fresh;
        if (!age.HasValue) fresh = 1.0;
        else if (age <= 6) fresh = 1.0;
        else if (age <= 24) fresh = 0.7;
        else if (age <= 48) fresh = 0.5;
        else fresh = null;
        if (!fresh.HasValue) return null;
        var reported = Get(row, "self_reported") as JsonObject;
        string confidence = SharedSnapshotProjection.Str(reported, "confidence");
        double confidenceWeight = confidence switch { "high" => 1.0, "medium" => 0.7, "low" => 0.4, _ => UnknownConfidenceWeight };
        string calibrationState = SharedSnapshotProjection.Str(Get(Get(reported, "calibration"), "24h"), "state");
        double calibrationWeight = calibrationState switch { "calibrated" => 1.25, "experimental" => 0.8, _ => 1.0 };
        double? sample = RawNumber(Get(Get(row, "cadence"), "interval_sample"));
        double sampleWeight = sample is null ? 1.0 : sample >= 30 ? 1.0 : sample >= 8 ? 0.85 : 0.6;
        return Round4(confidenceWeight * calibrationWeight * sampleWeight * fresh.Value);
    }

    static (JsonObject Horizons, List<string> Used) Combine(List<JsonObject> rows, long now)
    {
        var usable = new List<(JsonObject Row, double Weight)>();
        foreach (var row in rows)
        {
            double? weight = ScoreSource(row, now);
            if (weight is double w && w > 0 && PooledValue(row, "24h").Value.HasValue)
                usable.Add((row, w));
        }
        var horizons = new JsonObject();
        if (usable.Count == 0) return (horizons, []);
        foreach (string horizon in new[] { "24h", "48h" })
        {
            var entries = new List<(double Value, double Weight, string Source, string Basis)>();
            foreach (var (row, weight) in usable)
            {
                var (value, basis) = PooledValue(row, horizon);
                if (value.HasValue) entries.Add((Round2(value.Value), weight, SharedSnapshotProjection.Str(row, "source"), basis));
            }
            if (entries.Count == 0) continue;
            entries.Sort((a, b) =>
            {
                int compared = a.Value.CompareTo(b.Value);
                if (compared != 0) return compared;
                compared = a.Weight.CompareTo(b.Weight);
                if (compared != 0) return compared;
                compared = string.CompareOrdinal(a.Source, b.Source);
                return compared != 0 ? compared : string.CompareOrdinal(a.Basis, b.Basis);
            });
            double low = entries[0].Value, high = entries[^1].Value;
            double spread = Round2(high - low);
            double median = WeightedMedian(entries.Select(entry => (entry.Value, entry.Weight)).ToList());
            bool hasModel = entries.Any(entry => entry.Basis == "cadence_model_fallback");
            horizons[horizon] = new JsonObject
            {
                ["min"] = low, ["max"] = high,
                ["weighted_median"] = Round2(median), ["n"] = entries.Count,
                ["agreement"] = spread <= CloseSpread ? "close" : "split",
                ["has_model"] = hasModel
            };
        }
        return (horizons, usable.Select(item => SharedSnapshotProjection.Str(item.Row, "source")).ToList());
    }

    static double WeightedMedian(List<(double Value, double Weight)> entries)
    {
        double total = entries.Sum(entry => entry.Weight);
        if (total == 0) total = 1.0;
        double running = 0;
        foreach (var (value, weight) in entries)
        {
            running += weight / total;
            if (running >= Half) return value;
        }
        return entries[^1].Value;
    }
}
