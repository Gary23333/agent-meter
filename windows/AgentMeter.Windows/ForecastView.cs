using System.Text.Json;
using System.Text.Json.Nodes;

using static AgentMeter.Windows.UiScale;

namespace AgentMeter.Windows;

internal sealed partial class MeterWindow
{
    readonly System.Windows.Forms.Timer forecastClock = new();
    readonly List<(Label Label, ForecastWindow Window)> forecastClocks = [];
    readonly List<(Label Label, long? Epoch)> quotaResetLabels = [];
    long lastQuotaClockMinute = -1;
    bool allForecastHistory;
    bool allForecastNews;
    bool forecastLandingOpen;
    bool forecastLandingLoading;
    string? forecastLandingsJson;
    string? forecastLandingMessage;
    static readonly DateTimeOffset ForecastDemoNow = new(2026, 11, 14, 15, 0, 0, TimeSpan.FromHours(8));
    DateTimeOffset ForecastNow => demo ? ForecastDemoNow : DateTimeOffset.UtcNow;

    void UpdateForecastClocks()
    {
        if (!Visible) return;
        if (view == View.Accounts)
        {
            long minute = ForecastNow.ToUnixTimeSeconds() / 60;
            if (lastQuotaClockMinute != minute)
            {
                lastQuotaClockMinute = minute;
                foreach (var (label, epoch) in quotaResetLabels)
                    if (!label.IsDisposed) label.Text = QuotaResetClock.Detail(epoch, ForecastNow);
                foreach (Control gauge in gauges.Controls) gauge.Invalidate();
                foreach (var update in accountClockUpdates) update(ForecastNow);
            }
        }
        if (view != View.Forecast) return;
        foreach (var (label, window) in forecastClocks)
            if (!label.IsDisposed) label.Text = window.Countdown(ForecastNow);
    }
    Label ForecastLabel(RoundedCard card, string text, int top, float size = 10, bool strong = false, Color? color = null)
    {
        var label = new Label { Text = text, AutoEllipsis = true, Location = P(16, top), Height = S((int)(size * 2.3)),
            ForeColor = color ?? Muted, Font = new Font(Font.FontFamily, size, strong ? FontStyle.Bold : FontStyle.Regular), BackColor = Color.Transparent };
        card.Controls.Add(label);
        card.Resize += (_, _) => label.Width = Math.Max(S(0), card.ClientSize.Width - S(32));
        return label;
    }
    RoundedCard ForecastCard(int height)
    {
        var card = new RoundedCard(theme) { Height = S(height), Margin = Pad(0, 0, 0, 12), BackColor = Card };
        content.Controls.Add(card);
        return card;
    }
    void AddForecast(JsonElement forecast)
    {
        AddHeading("全局重置预测", "第三方独立统计 · 与个人额度周期无关");
        string state = GetString(forecast, "status", "disabled");
        if (state is "disabled" or "loading" or "error" or "unavailable")
        {
            var empty = ForecastCard(142);
            ForecastLabel(empty, "CODEX · 第三方预测", 14, strong: true);
            ForecastLabel(empty, state switch { "disabled" => "预测尚未开启", "loading" => "正在读取公开预测", _ => "暂时无法获取预测" }, 44, 17, true, Primary);
            ForecastLabel(empty, state == "disabled" ? "从托盘菜单开启第三方重置预测（联网）" : "不读取账户凭据或本机会话", 91, 9);
            ForecastLabel(empty, "WillReset · Tibo Radar · Reset Monitor", 116, 9);
            return;
        }
        var hero = ForecastCard(246);
        ForecastLabel(hero, "CODEX · 综合预测", 14, 10, true, Accent);
        var combined = GetValue(forecast, "ensemble");
        foreach (var (horizon, caption, index) in new[] { ("24h", "未来 24 小时", 0), ("48h", "未来 48 小时", 1) })
        {
            var range = ForecastRange.Read(GetValue(combined, horizon));
            var column = new Panel { Top = S(46), Height = S(135), BackColor = Color.Transparent };
            var title = new Label { Text = caption, Top = S(0), Height = S(22), Dock = DockStyle.None, ForeColor = Muted, BackColor = Color.Transparent };
            var amount = new Label { Text = range is null ? "—" : $"{range.Median:0.#}%", Top = S(23), Height = S(48),
                Font = new Font(Font.FontFamily, 27, FontStyle.Bold), ForeColor = Primary, BackColor = Color.Transparent };
            var note = new Label { Text = range is null ? "无可合并的来源" : $"{range.Sources} 站 · {range.Minimum:0.#}–{range.Maximum:0.#}%", Top = S(95),
                Height = S(24), ForeColor = Muted, BackColor = Color.Transparent, AutoEllipsis = true };
            column.Controls.AddRange([title, amount, note]);
            if (range is not null)
            {
                var band = new ForecastBand(theme, range) { Top = S(75), Height = S(14), BackColor = Card,
                    AccessibleName = $"{caption}加权中位数 {range.Median}%，站点范围 {range.Minimum}% 至 {range.Maximum}%" };
                column.Controls.Add(band);
                column.Resize += (_, _) => band.Width = column.Width - S(8);
            }
            column.Resize += (_, _) => title.Width = amount.Width = note.Width = column.Width;
            hero.Controls.Add(column);
            hero.Resize += (_, _) => { column.Width = (hero.Width - S(48)) / 2; column.Left = S(16) + index * (column.Width + S(16)); };
        }
        bool model = new[] { "24h", "48h" }.Any(key => ForecastRange.Read(GetValue(combined, key))?.HasModel == true);
        ForecastLabel(hero, model ? "加权中位数 · 含站点模型推算" : "加权中位数 · 采用站点公布值", 181, 9);
        ForecastLabel(hero, "色带为站点数值范围，不是置信区间", 205, 9);
        string cache = GetString(forecast, "cache_state", "");
        if (cache == "stale" || state is "partial" or "stale")
        {
            var note = ForecastCard(59);
            ForecastLabel(note, cache == "stale" ? "最新查询失败 · 正在展示旧缓存" : "部分来源不可用 · 仅合并有效数据", 9, 9, true, Accent);
            ForecastLabel(note, "超过 48 小时的来源不参加综合预测", 32, 9);
        }

        AddForecastPromises(GetValue(forecast, "promises"));

        AddHeading("时间窗口", "仅对站点给出的明确时间计时");
        var targets = GetValue(forecast, "targets");
        var clocks = targets.ValueKind == JsonValueKind.Array ? targets.EnumerateArray().Select(ForecastWindow.Read).OfType<ForecastWindow>().Take(6).ToArray() : [];
        if (clocks.Length == 0)
        {
            var empty = ForecastCard(78);
            ForecastLabel(empty, "没有明确时间 · 不生成倒计时", 13, 11, true, Primary);
            ForecastLabel(empty, "概率、文字承诺和个人周期均不替代具体时间", 46, 9);
        }
        foreach (var window in clocks)
        {
            var card = ForecastCard(154);
            ForecastLabel(card, window.Typical ? "公告常见时段 · 统计规律" : "站点转述的重置时间", 13, 10, true, Accent);
            var clock = ForecastLabel(card, window.Countdown(ForecastNow), 42, 16, true, Primary);
            forecastClocks.Add((clock, window));
            string time = window.Open.HasValue ? window.Open.Value.LocalDateTime.ToString("MM-dd HH:mm") + " — " : "";
            ForecastLabel(card, time + window.Close.LocalDateTime.ToString("MM-dd HH:mm") + " · 本地时间", 85, 9);
            ForecastLabel(card, window.Sources, 108, 9);
            ForecastLabel(card, window.Typical ? "常见公告时段不代表届时一定重置" : "到点后仍需确认是否实际发生", 130, 9);
        }

        AddHeading("来源对照", "各站独立发布 · 不可用不记作 0%");
        var rows = GetValue(forecast, "sources");
        if (rows.ValueKind == JsonValueKind.Array)
            foreach (var row in rows.EnumerateArray().Take(3))
            {
                var card = ForecastCard(133);
                ForecastLabel(card, GetString(row, "name", "第三方"), 13, 11, true, Primary);
                bool available = GetString(row, "status", "") is "available" or "stale";
                string Value(string key) {
                    var value = GetNumber(row, key);
                    return !available || value is null || value < 0 || value > 100 ? "未提供" : $"{value:0.#}% · " +
                        (GetString(row, key + "_basis", "") == "cadence_model_fallback" ? "模型值" : "公布值");
                }
                ForecastLabel(card, available ? "24 小时   " + Value("24h") : "暂时不可用", 45, 10, color: available ? Accent : Muted);
                ForecastLabel(card, available ? "48 小时   " + Value("48h") : "此来源未返回可用预测", 72, 10);
                var updated = ForecastPresentation.Stamp(row, "updated_at");
                ForecastLabel(card, updated is null ? "站点未提供更新时间" : "更新 " + updated.Value.LocalDateTime.ToString("MM-dd HH:mm") +
                    (ForecastNow - updated.Value > TimeSpan.FromHours(48) ? " · 已过时" : " · 本地时间"), 105, 9);
            }

        AddForecastNews(forecast);

        AddHeading("历史事件", "第三方记录 · 公告与实际生效分别展示");
        var history = GetValue(forecast, "history");
        var events = history.ValueKind == JsonValueKind.Array ? history.EnumerateArray().Where(row => ForecastPresentation.Stamp(row, "announced_at") is not null).Take(40).ToArray() : [];
        if (events.Length == 0)
        {
            var empty = ForecastCard(77);
            ForecastLabel(empty, "暂无可用历史", 13, 11, true, Primary);
            ForecastLabel(empty, "来源未返回记录，不代表过去没有发生过重置", 45, 9);
        }
        foreach (var row in events.Take(allForecastHistory ? 40 : 3))
        {
            var card = ForecastCard(123);
            card.Name = "forecast-history-card";
            ForecastLabel(card, ForecastPresentation.Kind(GetString(row, "kind", "")), 12, 11, true, Primary);
            ForecastLabel(card, "公告 " + ForecastPresentation.Stamp(row, "announced_at")!.Value.LocalDateTime.ToString("yyyy-MM-dd HH:mm"), 42, 9);
            var effective = ForecastPresentation.Stamp(row, "effective_at");
            ForecastLabel(card, effective is null ? "实际生效时间未提供" : "站点记录生效 " + effective.Value.LocalDateTime.ToString("MM-dd HH:mm"), 66, 9);
            ForecastLabel(card, ForecastPresentation.Sources(row) + (GetValue(row, "confirmed").ValueKind == JsonValueKind.True ? " · 站点标为已确认" : " · 未标记确认"), 94, 8.5F);
        }
        if (events.Length > 3)
        {
            var toggle = new RoundedActionButton(theme) { Name = "forecast-history-toggle", Text = allForecastHistory ? "收起历史事件" : $"查看全部 {events.Length} 条事件", Height = S(34),
                AccentText = true, Margin = Pad(0, 0, 0, 12) };
            toggle.FlatAppearance.BorderColor = theme.Border;
            toggle.Click += (_, _) => { allForecastHistory = !allForecastHistory; using var snapshot = JsonDocument.Parse(lastSnapshot!); Render(snapshot.RootElement); };
            content.Controls.Add(toggle);
        }
        AddForecastLanding();
    }

    static string ForecastLocalTime(long epoch) =>
        DateTimeOffset.FromUnixTimeSeconds(epoch).ToLocalTime().ToString("MM-dd HH:mm");
    static string ForecastFullTime(long epoch) =>
        DateTimeOffset.FromUnixTimeSeconds(epoch).ToLocalTime().ToString("yyyy-MM-dd HH:mm");

    void OpenForecastLink(string? url)
    {
        if (string.IsNullOrEmpty(url) || !(url.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
            url.StartsWith("http://", StringComparison.OrdinalIgnoreCase))) return;
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(url) { UseShellExecute = true }); }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException or FileNotFoundException) { }
    }

    void AddForecastPromises(JsonElement promises)
    {
        if (promises.ValueKind != JsonValueKind.Array || promises.GetArrayLength() == 0) return;
        var rows = promises.EnumerateArray().Where(row => row.ValueKind == JsonValueKind.Object).Take(10).ToArray();
        if (rows.Length == 0) return;
        AddHeading("站内已挂承诺", "第三方站点公告 · 没给时间时不做倒计时");
        foreach (var item in rows)
        {
            bool clocked = GetValue(item, "has_clock").ValueKind == JsonValueKind.True &&
                (GetNumber(item, "close_at").HasValue || GetNumber(item, "target_at").HasValue);
            string quote = GetString(item, "quote", "");
            string url = GetString(item, "url", "");
            var card = ForecastCard(string.IsNullOrEmpty(quote) ? 86 : 110);
            string source = GetString(item, "name", "第三方");
            string floor = GetNumber(item, "floor_percent") is double floorPercent ? $" · 该站据此给 {floorPercent:0.#}%" : "";
            ForecastLabel(card, source + floor, 12, 10, true, Primary);
            var at = GetNumber(item, "at");
            if (at.HasValue) ForecastLabel(card, ForecastLocalTime((long)at.Value) + " · 本地时间", 36, 8.5F);
            string label = GetString(item, "label", "");
            string promiseText = label switch
            {
                "Explicit future reset, no clock" => "已承诺未来会重置 · 未给时间",
                "Explicit future reset with a clock" => "已承诺未来会重置 · 给了时间",
                _ => string.IsNullOrEmpty(label) ? "已承诺未来会重置" : label
            };
            ForecastLabel(card, (clocked ? "已承诺并给了时间 · " : "") + promiseText, 58, 8.5F,
                color: clocked ? Accent : Muted);
            if (!string.IsNullOrEmpty(quote))
            {
                var quoteLabel = new Label
                {
                    Text = "“" + quote + "”", AutoSize = false, AutoEllipsis = true, Height = S(18),
                    Font = new Font(Font.FontFamily, 8F), ForeColor = Muted, BackColor = Color.Transparent,
                    Location = P(16, 84)
                };
                card.Resize += (_, _) => quoteLabel.Width = Math.Max(S(0), card.ClientSize.Width - S(32));
                if (!string.IsNullOrEmpty(url))
                {
                    quoteLabel.Cursor = Cursors.Hand; quoteLabel.ForeColor = Accent;
                    quoteLabel.Click += (_, _) => OpenForecastLink(url);
                }
                card.Controls.Add(quoteLabel);
            }
        }
    }

    static string NewsKindLabel(string kind) => kind switch
    {
        "reset" => "重置", "banked" => "重置卡", "policy" => "限额调整",
        "" => "事件", _ => kind
    };
    static string? NewsScopeLabel(string scope) => scope switch
    {
        "all" => "全员", "paid plans" => "付费套餐", "affected users" => "受影响用户",
        "" => null, _ => scope
    };
    static string NewsProviderLabel(string id) => id switch
    {
        "claude" => "Claude", "codex" => "Codex", "" => "其他",
        _ => char.ToUpperInvariant(id[0]) + id[1..]
    };

    void AddForecastNews(JsonElement forecast)
    {
        var news = GetValue(forecast, "news");
        if (news.ValueKind != JsonValueKind.Object) return;
        var events = GetValue(news, "events");
        var providers = GetValue(news, "providers");
        var feeds = GetValue(news, "feeds");
        AddHeading("其他厂商重置新闻", "第三方公开公告 · 不是官方发布 · 不触发通知");
        var reserves = GetValue(forecast, "reserves");
        if (reserves.ValueKind == JsonValueKind.Array && reserves.GetArrayLength() > 0)
        {
            var rows = reserves.EnumerateArray().Where(row => row.ValueKind == JsonValueKind.Object).Take(5).ToArray();
            var reserveCard = ForecastCard(34 + rows.Length * 22);
            ForecastLabel(reserveCard, "你手里的重置卡", 10, 9, true, Muted);
            int top = 32;
            foreach (var row in rows)
            {
                string label = GetString(row, "label", GetString(row, "provider", "账户"));
                long count = (long)(GetNumber(row, "count") ?? 0);
                string line = label + "：" + count + " 张";
                if (GetNumber(row, "next_expiry") is double expiry)
                    line += " · 最早 " + ForecastFullTime((long)expiry) + " 到期";
                ForecastLabel(reserveCard, line, top, 9, true, Primary);
                top += 22;
            }
        }
        if (providers.ValueKind == JsonValueKind.Object)
        {
            foreach (var entry in providers.EnumerateObject())
            {
                if (entry.Value.ValueKind != JsonValueKind.Object) continue;
                var row = entry.Value;
                var parts = new List<string>();
                if (GetNumber(row, "last_reset_at") is double lastReset) parts.Add("上次全员重置 " + ForecastFullTime((long)lastReset));
                else if ((GetNumber(row, "resets") ?? 0) == 0) parts.Add("暂无全员重置记录");
                if (GetNumber(row, "last_banked_at") is double lastBanked) parts.Add("上次发放重置卡 " + ForecastFullTime((long)lastBanked));
                var providerCard = ForecastCard(62);
                ForecastLabel(providerCard, NewsProviderLabel(entry.Name), 10, 10, true, Primary);
                if (parts.Count > 0) ForecastLabel(providerCard, string.Join(" · ", parts), 34, 8.5F);
            }
        }
        var eventRows = events.ValueKind == JsonValueKind.Array
            ? events.EnumerateArray().Where(row => row.ValueKind == JsonValueKind.Object).ToArray() : [];
        if (eventRows.Length == 0)
        {
            var empty = ForecastCard(78);
            ForecastLabel(empty, "新闻源还没有记录", 13, 10.5F, true, Primary);
            ForecastLabel(empty, "第三方整理的公开公告，不是官方发布", 44, 8.5F);
        }
        else
        {
            foreach (var item in eventRows.Take(allForecastNews ? 12 : 4))
            {
                string summary = GetString(item, "summary", "");
                string scope = NewsScopeLabel(GetString(item, "scope", "")) ?? "";
                string url = GetString(item, "url", "");
                var card = ForecastCard(118);
                string provider = NewsProviderLabel(GetString(item, "provider", ""));
                string kind = NewsKindLabel(GetString(item, "kind", ""));
                ForecastLabel(card, provider + " · " + kind + (scope.Length > 0 ? " · " + scope : ""), 10, 10, true, Primary);
                if (GetNumber(item, "announced_at") is double announced)
                    ForecastLabel(card, "公告 " + ForecastFullTime((long)announced), 33, 8.5F);
                var summaryLabel = new Label
                {
                    Text = summary.Length > 0 ? summary : kind, AutoSize = false, AutoEllipsis = true, Height = S(38),
                    Font = new Font(Font.FontFamily, 8.5F), ForeColor = Muted, BackColor = Color.Transparent,
                    Location = P(16, 56)
                };
                card.Resize += (_, _) => summaryLabel.Width = Math.Max(S(0), card.ClientSize.Width - S(32));
                if (!string.IsNullOrEmpty(url))
                {
                    summaryLabel.Cursor = Cursors.Hand;
                    summaryLabel.Click += (_, _) => OpenForecastLink(url);
                }
                card.Controls.Add(summaryLabel);
                string footer = "";
                if (GetNumber(item, "usable_until") is double until)
                {
                    long nowEpoch = ForecastNow.ToUnixTimeSeconds();
                    footer = until > nowEpoch ? "可用至 " + ForecastFullTime((long)until) : "已过期";
                }
                string verification = GetString(item, "verification", "");
                if (verification.Length > 0) footer += (footer.Length > 0 ? " · " : "") + "来源标注 " + verification;
                if (footer.Length > 0) ForecastLabel(card, footer, 96, 8F);
            }
            if (eventRows.Length > 4)
            {
                var toggle = new RoundedActionButton(theme)
                {
                    Name = "forecast-news-toggle",
                    Text = allForecastNews ? "收起新闻" : $"展开全部 {Math.Min(eventRows.Length, 12)} 条新闻",
                    Height = S(34), AccentText = true, Margin = Pad(0, 0, 0, 12)
                };
                toggle.FlatAppearance.BorderColor = theme.Border;
                toggle.Click += (_, _) => { allForecastNews = !allForecastNews; ReRenderCurrentPage(); };
                content.Controls.Add(toggle);
            }
        }
        if (feeds.ValueKind == JsonValueKind.Array && feeds.GetArrayLength() > 0)
        {
            var rows = feeds.EnumerateArray().Where(row => row.ValueKind == JsonValueKind.Object).ToArray();
            var feedCard = ForecastCard(36 + rows.Length * 24);
            ForecastLabel(feedCard, "新闻源状态", 10, 9, true, Muted);
            int top = 32;
            foreach (var feed in rows)
            {
                string source = GetString(feed, "source", "feed");
                string status = GetString(feed, "status", "error");
                string detail = status switch
                {
                    "available" when GetNumber(feed, "observed_at") is double observed => "可用 · 更新 " + ForecastLocalTime((long)observed),
                    "stale" => "旧数据" + (GetString(feed, "reason", "").Length > 0 ? " · " + GetString(feed, "reason", "") : ""),
                    _ => "读取失败" + (GetString(feed, "reason", "").Length > 0 ? " · " + GetString(feed, "reason", "") : "")
                };
                ForecastLabel(feedCard, source + " · " + detail, top, 8.5F, color: status == "available" ? Primary : Muted);
                top += 24;
            }
        }
        AddCreditWrappedCard("新闻来源说明", "第三方整理的公开公告，不是官方发布；只读公开页面，不上传任何本机数据。摘要为来源原文。", "forecast-news-note");
    }

    async Task LoadForecastLandingsAsync()
    {
        if (forecastLandingLoading) return;
        forecastLandingLoading = true;
        if (demo)
        {
            forecastLandingsJson = """{"n_records":12,"window_hits":7,"n_with_window":10,"deviation_seconds":{"median":1800},"announcement_to_landing_seconds":{"median":7200}}""";
            forecastLandingLoading = false;
            if (view == View.Forecast && lastSnapshot is not null) ReRenderCurrentPage();
            return;
        }
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(20));
            var client = await EnsureBackendAsync(timeout.Token);
            forecastLandingsJson = await client.GetAsync("/v1/forecast/landings", timeout.Token, 15);
            forecastLandingMessage = null;
        }
        catch (Exception ex) when (!shutdown.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or JsonException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException or System.ComponentModel.Win32Exception)
        { forecastLandingMessage = "落地校验读取失败，请稍后重试。"; }
        finally
        {
            forecastLandingLoading = false;
            if (!IsDisposed && !Disposing && view == View.Forecast && lastSnapshot is not null) ReRenderCurrentPage();
        }
    }

    async Task SubmitForecastAnnouncementAsync(DateTime announced, string note)
    {
        if (demo) { forecastLandingMessage = "演示模式不写入本机公告。"; ReRenderCurrentPage(); return; }
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(15));
            var client = await EnsureBackendAsync(timeout.Token);
            var body = new JsonObject
            {
                ["announced_at"] = new DateTimeOffset(announced).ToUnixTimeSeconds(),
                ["note"] = note.Trim().Length > 0 ? note.Trim() : null
            };
            await client.PostJsonAsync("/v1/forecast/announcement", body.ToJsonString(), timeout.Token, 10);
            forecastLandingMessage = "已记录：手动公告只补时间事实，进入历史时标 origin=manual。";
            await LoadForecastLandingsAsync();
        }
        catch (Exception ex) when (!shutdown.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or JsonException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            forecastLandingMessage = ex is BackendException backend && backend.StatusCode == 400
                ? "记录失败：公告时间格式不正确。" : "记录失败：本机后端暂不可用。";
            ReRenderCurrentPage();
        }
    }

    void AddForecastLanding()
    {
        AddHeading("落地校验与手动公告", "只记录本机事实 · 不生成概率 · 不触发通知");
        if (!forecastLandingOpen)
        {
            var expand = new RoundedActionButton(theme)
            {
                Name = "forecast-landing-toggle", Text = "展开落地校验与手动公告", Height = S(38),
                Margin = Pad(0, 0, 0, 12), ForeColor = Primary
            };
            expand.FlatAppearance.BorderColor = theme.Border;
            expand.Click += (_, _) => { forecastLandingOpen = true; ReRenderCurrentPage(); _ = LoadForecastLandingsAsync(); };
            content.Controls.Add(expand);
            return;
        }
        var card = ForecastCard(118);
        if (forecastLandingLoading && forecastLandingsJson is null)
            ForecastLabel(card, "落地校验读取中…", 14, 10, true, Muted);
        else if (forecastLandingsJson is not null)
        {
            try
            {
                using var document = JsonDocument.Parse(forecastLandingsJson);
                var root = document.RootElement;
                double n = GetNumber(root, "n_records") ?? 0;
                if (n <= 0)
                {
                    ForecastLabel(card, "还没有落地观测", 14, 10, true, Primary);
                    ForecastLabel(card, "重置真正发生后，会自动与当时的预测对照记录。", 40, 8.5F);
                }
                else
                {
                    double hits = GetNumber(root, "window_hits") ?? 0, withWindow = GetNumber(root, "n_with_window") ?? 0;
                    double? medianToLanding = GetNumber(GetValue(root, "announcement_to_landing_seconds"), "median");
                    double? medianDeviation = GetNumber(GetValue(root, "deviation_seconds"), "median");
                    ForecastLabel(card, "落地记录 " + n.ToString("0", System.Globalization.CultureInfo.InvariantCulture) + " 条", 12, 10, true, Primary);
                    ForecastLabel(card, withWindow > 0 ? $"官方窗口命中 {hits:0}/{withWindow:0}" : "暂无官方窗口可对照", 38, 8.5F);
                    ForecastLabel(card, "公告到落地中位 " + (medianToLanding.HasValue ? (medianToLanding.Value / 3600).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture) + " 小时" : "—") +
                        " · 偏差中位 " + (medianDeviation.HasValue ? (medianDeviation.Value / 3600).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture) + " 小时" : "—"), 62, 8.5F);
                    ForecastLabel(card, "偏差基于站点给出的时间窗口与观测落地时间", 88, 8F);
                }
            }
            catch (JsonException) { ForecastLabel(card, "落地校验数据无法解析", 14, 10, true, Muted); }
        }
        else ForecastLabel(card, "尚未读到落地校验数据", 14, 10, true, Muted);

        var inputCard = ForecastCard(150);
        ForecastLabel(inputCard, "手动录入公告时间（只记事实，不生成概率）", 12, 9, true, Primary);
        var picker = new DateTimePicker
        {
            Name = "forecast-announcement-time", Format = DateTimePickerFormat.Custom, CustomFormat = "yyyy-MM-dd HH:mm",
            Value = DateTime.Now, Location = P(16, 42), Size = Sz(170, 26), Width = S(170)
        };
        var noteBox = new TextBox
        {
            Name = "forecast-announcement-note", PlaceholderText = "备注（可选）", Location = P(196, 42), Size = Sz(200, 26)
        };
        var submit = new RoundedActionButton(theme)
        {
            Name = "forecast-announcement-submit", Text = "记录公告", Size = Sz(86, 30), AccentText = true
        };
        submit.Click += async (_, _) =>
        {
            submit.Enabled = false;
            await SubmitForecastAnnouncementAsync(picker.Value, noteBox.Text ?? "");
        };
        inputCard.Resize += (_, _) =>
        {
            int right = Math.Max(S(290), inputCard.ClientSize.Width - S(110));
            submit.Location = P(right, S(40));
            noteBox.Width = Math.Max(S(80), inputCard.Width > 0 ? right - noteBox.Left - S(8) : S(200));
        };
        var messageLabel = new Label
        {
            Name = "forecast-announcement-message", Text = forecastLandingMessage ?? "",
            AutoSize = false, AutoEllipsis = true, Height = S(20), Font = new Font(Font.FontFamily, 8F),
            ForeColor = Muted, BackColor = Color.Transparent, Location = P(16, 78)
        };
        inputCard.Resize += (_, _) => messageLabel.Width = Math.Max(S(0), inputCard.ClientSize.Width - S(32));
        inputCard.Controls.AddRange([picker, noteBox, submit, messageLabel]);
        var collapse = new RoundedActionButton(theme)
        {
            Name = "forecast-landing-collapse", Text = "收起落地校验与手动公告", Height = S(36),
            Margin = Pad(0, 0, 0, 12), ForeColor = Primary
        };
        collapse.FlatAppearance.BorderColor = theme.Border;
        collapse.Click += (_, _) => { forecastLandingOpen = false; ReRenderCurrentPage(); };
        content.Controls.Add(collapse);
    }

    static JsonNode ForecastDemo()
    {
        var result = JsonNode.Parse("""{"status":"partial","cache_state":"fresh","sources":[{"name":"WillReset","status":"available","24h":35,"24h_basis":"published_answer","48h":55,"48h_basis":"cadence_model_fallback"},{"name":"Tibo Radar","status":"available","24h":28,"24h_basis":"published_answer","48h":49,"48h_basis":"published_answer"},{"name":"Reset Monitor","status":"unavailable"}],"ensemble":{"24h":{"weighted_median":35,"min":28,"max":35,"n":2,"has_model":false},"48h":{"weighted_median":55,"min":49,"max":55,"n":2,"has_model":true}}}""")!;
        long now = ForecastDemoNow.ToUnixTimeSeconds();
        result["sources"]![0]!["updated_at"] = now - 1800;
        result["sources"]![1]!["updated_at"] = now - 3600;
        result["targets"] = new JsonArray(new JsonObject { ["kind"] = "typical_window", ["open_at"] = now + 5400,
            ["close_at"] = now + 9000, ["sources"] = new JsonArray("WillReset", "Tibo Radar") });
        var history = new JsonArray();
        for (int i = 0; i < 7; i++) history.Add(new JsonObject { ["kind"] = i % 3 == 1 ? "preview" : "reset", ["announced_at"] = now - (i + 1) * 86400 * 3,
            ["effective_at"] = i % 3 == 1 ? null : now - (i + 1) * 86400 * 3 + 3600, ["confirmed"] = i % 3 != 1, ["sources"] = new JsonArray("WillReset", "Tibo Radar") });
        result["history"] = history;
        result["promises"] = new JsonArray(new JsonObject
        {
            ["source"] = "willreset", ["name"] = "WillReset", ["label"] = "Explicit future reset, no clock",
            ["quote"] = "站点表示会再安排一次全员重置，但暂未给出具体时间。",
            ["url"] = "https://willreset.com/", ["at"] = now - 3600, ["has_clock"] = false
        });
        result["reserves"] = new JsonArray(new JsonObject
        {
            ["provider"] = "claude", ["label"] = "Claude Code", ["count"] = 2, ["next_expiry"] = now + 5 * 86400
        });
        result["news"] = new JsonObject
        {
            ["events"] = new JsonArray(new JsonObject
            {
                ["provider"] = "claude", ["kind"] = "banked", ["scope"] = "all", ["announced_at"] = now - 7200,
                ["usable_until"] = now + 30 * 86400, ["summary"] = "Anthropic 发放一批可留存的重置卡，适用于所有付费套餐。",
                ["url"] = "https://claude-resets.com/", ["verification"] = "verified"
            }),
            ["providers"] = new JsonObject
            {
                ["claude"] = new JsonObject
                {
                    ["name"] = "Claude", ["resets"] = 1, ["banked"] = 2,
                    ["last_reset_at"] = now - 3 * 86400, ["last_banked_at"] = now - 7200
                }
            },
            ["feeds"] = new JsonArray(new JsonObject
            {
                ["source"] = "claude_resets", ["name"] = "Claude Resets", ["status"] = "available",
                ["observed_at"] = now - 1200, ["site"] = "https://claude-resets.com/"
            })
        };
        return result;
    }
}
