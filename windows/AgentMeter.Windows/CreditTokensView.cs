using System.Drawing;
using System.Text.Json;

using static AgentMeter.Windows.UiScale;

namespace AgentMeter.Windows;

/// <summary>积分对应：原生积分 ↔ Token 等效关系（只读本地账单，不做金额换算）。</summary>
internal sealed partial class MeterWindow
{
    string? creditTokensJson;
    string? creditTokensError;
    bool creditTokensLoading;
    string creditPeriod = "all";
    string creditFilter = "all";
    bool creditShowNotes;
    DateTime creditTokensLoadedAt = DateTime.MinValue;
    readonly HashSet<string> creditExpanded = new(StringComparer.Ordinal);

    static readonly string CreditDemoJson = BuildCreditDemo();

    static string BuildCreditDemo()
    {
        string period = """
        {"summary":{"requests":36,"tokens":14000000,"paid_requests":30,"paid_credits":"85.71","paid_credits_num":85.71,"paid_tokens":12000000,"free_requests":6,"free_tokens":2000000,"unknown_credit_requests":0,"unknown_credit_tokens":0,"byok_requests":0,"paid_tokens_per_credit":140000.0,"blended_tokens_per_credit":163380.0,"paid_credit_per_1m_overall":7.1425,"blended_credit_per_1m_overall":6.1221,"sku_count":2,"paid_sku_count":1,"free_only_sku_count":1,"linear_sku_count":1,"segmented_sku_count":0},
         "models":[
          {"sku":"hy4std","display_name":"混元 4 标准版","model":"hy4std","kind":"paid","requests":32,"tokens":12000000,
           "paid":{"requests":30,"credits":"85.71","credits_num":85.71,"fresh_input":2000000,"cache_read":9500000,"cache_write":0,"output":500000,"tokens":12000000,"tokens_per_credit":140000.0,"credit_per_1m_overall":7.1425},
           "blended_tokens_per_credit":140000.0,"blended_credit_per_1m_overall":7.1425,
           "free":{"requests":2,"tokens":1000000,"fresh_input":200000,"cache_read":780000,"output":20000,"original_credit_sum":null,"original_credit_rows":0},
           "unknown_credit":{"requests":0,"tokens":0,"byok_requests":0},
           "formula":{"kind":"linear","active":{"sample_requests":30,"credit_per_1m":{"fresh_input":142.86,"cache_read":8.57,"output":285.72},"tokens_per_credit":{"fresh_input":7000.0,"cache_read":116667.0,"output":3500.0},"exact_match_rate":1.0},"overall":null,"segments":[]},
           "monthly":[
            {"month":"2026-11","requests":10,"paid_requests":10,"free_requests":0,"unknown_credit_requests":0,"free_share_of_explicit":0,"paid_credits":"25.00","paid_tokens":3500000,"free_tokens":0,"paid_tokens_per_credit":140000.0,"blended_tokens_per_credit":140000.0,"pricing_tag":"paid_only","exact_match_rate":1.0,"credit_per_1m_overall":7.1429,"blended_credit_per_1m_overall":7.1429,"fit_reliable":true,"fit_credit_per_1m":{"fresh_input":142.86,"cache_read":8.57,"output":285.72}},
            {"month":"2026-12","requests":20,"paid_requests":20,"free_requests":0,"unknown_credit_requests":0,"free_share_of_explicit":0,"paid_credits":"60.71","paid_tokens":8500000,"free_tokens":0,"paid_tokens_per_credit":140000.0,"blended_tokens_per_credit":140000.0,"pricing_tag":"paid_only","exact_match_rate":1.0,"credit_per_1m_overall":7.1424,"blended_credit_per_1m_overall":7.1424,"fit_reliable":true,"fit_credit_per_1m":{"fresh_input":142.86,"cache_read":8.57,"output":285.72}}]},
          {"sku":"hy4-preview","display_name":"混元 4 预览版","model":"hy4-preview","kind":"free","requests":4,"tokens":2000000,
           "paid":{"requests":0,"credits":"0","credits_num":0,"fresh_input":0,"cache_read":0,"cache_write":0,"output":0,"tokens":0,"tokens_per_credit":null,"credit_per_1m_overall":null},
           "blended_tokens_per_credit":null,"blended_credit_per_1m_overall":null,
           "free":{"requests":4,"tokens":2000000,"fresh_input":500000,"cache_read":1400000,"output":100000,"original_credit_sum":null,"original_credit_rows":0},
           "unknown_credit":{"requests":0,"tokens":0,"byok_requests":0},"formula":{"kind":"not_applicable"},"monthly":[]}],
         "aux":{"requests":1,"credits":"0.20","credits_num":0.2,"by_source":[{"source":"team_member","requests":1,"credits":"0.20","credits_num":0.2}]}}
        """;
        return $$$"""
        {"schema":1,"workbuddy":{"status":"available","periods":{"today":{{{period}}},"7d":{{{period}}},"30d":{{{period}}},"all":{{{period}}}}},"notes":{"paid_only":"主口径为积分 / 百万 Token：综合均价 = credit>0 的实扣积分 ÷ 同批付费总 Token × 100 万；分项单价只在拟合精确吻合账单时给出，绝不用总积分硬除某一类 Token。","no_fx":"全部系数与比值均使用原生积分单位，未使用人民币或美元汇率换算；费用价格表不参与本页。"}}
        """;
    }

    public async Task RefreshCreditTokensAsync(bool force = false)
    {
        if (demo)
        {
            creditTokensJson = CreditDemoJson; creditTokensError = null; creditTokensLoadedAt = DateTime.UtcNow;
            if (view == View.Credits && lastSnapshot is not null) ReRenderCurrentPage();
            return;
        }
        if (creditTokensLoading) return;
        if (!force && creditTokensJson is not null && DateTime.UtcNow - creditTokensLoadedAt < TimeSpan.FromSeconds(20)) return;
        creditTokensLoading = true; creditTokensError = null;
        if (view == View.Credits && lastSnapshot is not null) ReRenderCurrentPage();
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(shutdown.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(45));
            var client = await EnsureBackendAsync(timeout.Token);
            creditTokensJson = await client.GetAsync("/v1/credit-tokens", timeout.Token, 40);
            creditTokensLoadedAt = DateTime.UtcNow;
        }
        catch (Exception ex) when (!shutdown.IsCancellationRequested &&
            ex is IOException or InvalidOperationException or JsonException or BackendException or TimeoutException or
            System.Net.Http.HttpRequestException or OperationCanceledException or System.ComponentModel.Win32Exception)
        {
            creditTokensError = ex switch
            {
                BackendException backend => "本机后端返回错误（" + backend.StatusCode + "）",
                TimeoutException => "读取超时，请稍后重试",
                OperationCanceledException => "读取已取消",
                JsonException => "数据格式无法解析",
                _ => "读取失败，请稍后重试"
            };
        }
        finally
        {
            creditTokensLoading = false;
            if (!IsDisposed && !Disposing && view == View.Credits && lastSnapshot is not null) ReRenderCurrentPage();
        }
    }

    void ReRenderCurrentPage()
    {
        if (lastSnapshot is null) return;
        int top = -content.AutoScrollPosition.Y;
        try
        {
            using var document = JsonDocument.Parse(lastSnapshot);
            Render(document.RootElement);
            content.PerformLayout();
            content.AutoScrollPosition = new Point(0, top);
        }
        catch (JsonException) { }
    }

    void AddCreditPeriodSelector()
    {
        var strip = new NavigationStrip { Name = "credit-period-selector", Height = S(40), Margin = Pad(0, 0, 0, 12), BackColor = Card };
        var buttons = new List<NavigationTab>();
        foreach (var (id, label) in new[] { ("today", "今日"), ("7d", "近 7 天"), ("30d", "近 30 天"), ("all", "全部") })
        {
            var button = new NavigationTab { Name = "credit-period-" + id, Text = label, Font = tabRegular, AccessibleName = "积分对应：" + label };
            button.SetAppearance(theme, creditPeriod == id);
            button.Click += (_, _) =>
            {
                if (creditPeriod == id) return;
                creditPeriod = id; ReRenderCurrentPage();
            };
            buttons.Add(button); strip.Controls.Add(button);
        }
        strip.Resize += (_, _) =>
        {
            int width = Math.Max(1, (strip.ClientSize.Width - S(6)) / buttons.Count);
            for (int index = 0; index < buttons.Count; index++)
                buttons[index].Bounds = new Rectangle(S(3) + width * index, S(3), width, S(34));
        };
        content.Controls.Add(strip);
    }

    void AddCreditFilterBar(IReadOnlyList<CreditModelItem> models)
    {
        int paid = models.Count(m => m.Kind == "paid"), other = models.Count - paid;
        var strip = new NavigationStrip { Name = "credit-filter-selector", Height = S(38), Margin = Pad(0, 0, 0, 12), BackColor = Card };
        var buttons = new List<NavigationTab>();
        foreach (var (id, label) in new[] { ("all", "全部 " + models.Count), ("paid", "付费 " + paid), ("other", "免费/其他 " + other) })
        {
            var button = new NavigationTab { Name = "credit-filter-" + id, Text = label, Font = tabRegular };
            button.SetAppearance(theme, creditFilter == id);
            button.Click += (_, _) =>
            {
                if (creditFilter == id) return;
                creditFilter = id; ReRenderCurrentPage();
            };
            buttons.Add(button); strip.Controls.Add(button);
        }
        strip.Resize += (_, _) =>
        {
            int width = Math.Max(1, (strip.ClientSize.Width - S(6)) / buttons.Count);
            for (int index = 0; index < buttons.Count; index++)
                buttons[index].Bounds = new Rectangle(S(3) + width * index, S(3), width, S(32));
        };
        content.Controls.Add(strip);
    }

    static bool CreditFilterMatch(CreditModelItem model, string filter) =>
        filter == "all" || (filter == "paid" ? model.Kind == "paid" : model.Kind != "paid");

    void AddCreditWrappedCard(string title, string text, string name = "credit-note-card")
    {
        var box = new RoundedCard(theme) { Name = name, BackColor = Card, Margin = Pad(0, 0, 0, 12) };
        var titleLabel = new Label
        {
            Text = title, AutoSize = true, Font = new Font(Font.FontFamily, 9.5F, FontStyle.Bold),
            ForeColor = Primary, Location = P(16, 12)
        };
        var body = new Label
        {
            Text = text, AutoSize = false, ForeColor = Muted, Font = new Font(Font.FontFamily, 8.5F),
            Location = P(16, 36)
        };
        int width = Math.Max(S(220), contentViewport.ClientSize.Width - S(28) - S(32));
        Size measured = TextRenderer.MeasureText(text, body.Font, new Size(width, int.MaxValue), TextFormatFlags.WordBreak);
        body.Size = new Size(width, Math.Max(S(18), measured.Height));
        box.Height = body.Bottom + S(14);
        box.Controls.AddRange([titleLabel, body]);
        box.Resize += (_, _) => body.Width = Math.Max(S(120), box.ClientSize.Width - S(32));
        StyleCard(box);
        content.Controls.Add(box);
    }

    void AddCreditSummary(CreditPeriodSummary s)
    {
        var grid = new TableLayoutPanel
        {
            Name = "credit-summary", ColumnCount = 2, RowCount = 2, Height = S(190),
            Margin = Pad(0, 0, 0, 10), BackColor = Background
        };
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
        grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        void AddTile(string name, string label, string value, string sub, Color accent, bool highlight, int column, int row)
        {
            var box = new RoundedCard(theme, accent)
            {
                Name = name, Dock = DockStyle.Fill, Margin = Pad(column == 0 ? 0 : 5, row == 0 ? 0 : 5, column == 0 ? 5 : 0, row == 0 ? 5 : 0),
                BackColor = Card
            };
            var head = new Label
            {
                Text = label, AutoSize = false, AutoEllipsis = true, Height = S(18),
                Font = new Font(Font.FontFamily, 8.5F), ForeColor = Muted, Location = P(13, 10)
            };
            var val = new Label
            {
                Name = name + "-value", Text = value, AutoSize = false, AutoEllipsis = true, Height = S(30),
                Font = new Font(Font.FontFamily, highlight ? 16F : 14F, FontStyle.Bold),
                ForeColor = highlight ? accent : Primary, Location = P(12, 32)
            };
            var note = new Label
            {
                Text = sub, AutoSize = false, AutoEllipsis = true, Height = S(18),
                Font = new Font(Font.FontFamily, 8F), ForeColor = Muted, Location = P(13, 66)
            };
            box.Resize += (_, _) =>
            {
                head.Width = Math.Max(S(0), box.ClientSize.Width - S(26));
                val.Width = Math.Max(S(0), box.ClientSize.Width - S(24));
                note.Width = Math.Max(S(0), box.ClientSize.Width - S(26));
            };
            box.Controls.AddRange([head, val, note]);
            StyleCard(box);
            grid.Controls.Add(box, column, row);
        }
        string blendedSub = CreditTokensFormat.FreeSavingsRatio(s.PaidCreditPer1MOverall, s.BlendedCreditPer1MOverall) is double save
            ? "免费摊薄省积分 " + CreditTokensFormat.Percent(save) + "（不含自带 Key）"
            : s.BlendedCreditPer1MOverall is not null ? "无免费摊薄加成，与付费均价一致" : "实扣为 0，不计算摊薄";
        AddTile("credit-tile-credits", "实扣积分（原生）", CreditTokensFormat.Credits(s.PaidCredits),
            "付费 " + s.PaidRequests + " 次 · " + s.PaidSkuCount + " 个 SKU", theme.Accent, false, 0, 0);
        AddTile("credit-tile-tokens", "付费 Token（百万 Token）", CreditTokensFormat.MillionTokens(s.PaidTokens),
            "免费另计 " + CreditTokensFormat.MillionTokens(s.FreeTokens) + " 百万 Token", theme.Accent, false, 1, 0);
        AddTile("credit-tile-paid-price", "积分/百万 Token · 实扣",
            CreditTokensFormat.OverallPrice(s.PaidCreditPer1MOverall),
            s.PaidTokensPerCredit is not null ? "约 " + CreditTokensFormat.TokensPerCredit(s.PaidTokensPerCredit) + " Token/积分" : "本期无实扣积分，均价无定义",
            theme.Accent, true, 0, 1);
        AddTile("credit-tile-blended-price", "积分/百万 Token · 摊薄",
            CreditTokensFormat.OverallPrice(s.BlendedCreditPer1MOverall), blendedSub, theme.Accent, false, 1, 1);
        content.Controls.Add(grid);
        var chips = new List<string>();
        if (s.FreeRequests > 0) chips.Add("0 积分免费 " + s.FreeRequests + " 次");
        if (s.UnknownCreditRequests > 0) chips.Add("未走积分 " + s.UnknownCreditRequests + " 次");
        if (s.LinearSkuCount > 0) chips.Add("稳定线性 " + s.LinearSkuCount + " 个");
        if (s.SegmentedSkuCount > 0) chips.Add("分段变价 " + s.SegmentedSkuCount + " 个");
        if (chips.Count > 0) AddCreditWrappedCard("本期构成", string.Join(" · ", chips), "credit-summary-chips");
    }

    void AddCreditModelCard(CreditModelItem m)
    {
        bool expanded = creditExpanded.Contains(m.Sku);
        var box = new RoundedCard(theme) { Name = "credit-model-" + m.Sku, BackColor = Card, Margin = Pad(0, 0, 0, 12) };

        var title = new Label
        {
            Text = m.Title, AutoSize = true, Font = new Font(Font.FontFamily, 10F, FontStyle.Bold),
            ForeColor = Primary, Location = P(16, 12)
        };
        int titleWidth = TextRenderer.MeasureText(m.Title, title.Font, Size.Empty, TextFormatFlags.NoPadding).Width;
        var badge = new Label
        {
            Text = m.Formula.Kind == "not_applicable" ? CreditTokensFormat.KindBadge(m.Kind) : CreditTokensFormat.FormulaBadge(m.Formula.Kind),
            AutoSize = true, Font = new Font(Font.FontFamily, 8F), ForeColor = Accent,
            Location = P(Math.Min(250, 24 + titleWidth), 15)
        };
        var sku = new Label
        {
            Text = "SKU " + m.Sku + (m.Free.Requests > 0 && m.Kind == "paid" ? " · 含免费 " + m.Free.Requests + " 次" : ""),
            AutoSize = true, Font = new Font(Font.FontFamily, 8F), ForeColor = Muted, Location = P(16, 35)
        };
        var toggle = new RoundedActionButton(theme)
        {
            Name = "credit-expand-" + m.Sku, Text = expanded ? "收起 ▴" : "展开 ▾", Size = Sz(64, 26),
            AccentText = true, Font = new Font(Font.FontFamily, 8F)
        };
        toggle.Anchor = AnchorStyles.Top | AnchorStyles.Right;
        toggle.Click += (_, _) =>
        {
            if (!creditExpanded.Add(m.Sku)) creditExpanded.Remove(m.Sku);
            ReRenderCurrentPage();
        };
        box.Controls.AddRange([title, badge, sku, toggle]);
        box.Resize += (_, _) => toggle.Location = new Point(Math.Max(S(180), box.ClientSize.Width - S(76)), S(9));
        int top = 58;

        Label AddLine(string text, Font font, Color color, int height = 20)
        {
            var label = new Label
            {
                Text = text, AutoSize = false, AutoEllipsis = true, Height = S(height),
                Font = font, ForeColor = color, Location = P(16, top)
            };
            box.Resize += (_, _) => label.Width = Math.Max(S(0), box.ClientSize.Width - S(32));
            box.Controls.Add(label);
            top += height + S(2);
            return label;
        }
        if (m.Kind == "paid" && (m.Paid.CreditsNum > 0 || m.Paid.TokensPerCredit is not null))
        {
            var headline = new Label
            {
                Text = "实扣 " + CreditTokensFormat.Credits(m.Paid.Credits) + " 积分 · " + m.Paid.Requests + " 次",
                AutoSize = false, AutoEllipsis = true, Height = S(22), Font = new Font(Font.FontFamily, 9.5F, FontStyle.Bold),
                ForeColor = Primary, Location = P(16, top)
            };
            var price = new Label
            {
                Text = "均价 " + CreditTokensFormat.OverallPrice(m.Paid.CreditPer1MOverall) + " 积分/百万 Token",
                AutoSize = false, AutoEllipsis = true, Height = S(22), TextAlign = ContentAlignment.MiddleRight,
                Font = new Font(Font.FontFamily, 9F, FontStyle.Bold), ForeColor = Accent, Location = P(180, top)
            };
            box.Controls.AddRange([headline, price]);
            box.Resize += (_, _) =>
            {
                headline.Width = Math.Max(S(120), box.ClientSize.Width / 2 + S(30));
                price.Width = Math.Max(S(100), box.ClientSize.Width / 2 - S(20));
                price.Left = Math.Max(S(160), box.ClientSize.Width - price.Width - S(16));
            };
            top += 26;
            if (m.BlendedCreditPer1MOverall is double blended &&
                CreditTokensFormat.FreeSavingsRatio(m.Paid.CreditPer1MOverall, blended) is double saved)
                AddLine("含本 SKU 免费摊薄后 " + CreditTokensFormat.OverallPrice(blended) + " 积分/百万 Token（每百万省积分 " +
                    CreditTokensFormat.Percent(saved) + "）", new Font(Font.FontFamily, 8.5F), theme.Secondary, 20);
            if (m.Formula.Active is { } active)
            {
                AddLine("分项单价（积分 / 百万 Token） · 精确命中 " + CreditTokensFormat.Percent(active.ExactMatchRate),
                    new Font(Font.FontFamily, 8.5F, FontStyle.Bold), Muted, 20);
                string[] names = ["新输入", "缓存读", "输出"];
                double?[] prices = [active.CreditPer1M.Fresh, active.CreditPer1M.Cache, active.CreditPer1M.Output];
                double?[] pure = [active.TokensPerCredit.Fresh, active.TokensPerCredit.Cache, active.TokensPerCredit.Output];
                var cells = new List<Label[]>();
                int columnWidth = Math.Max(S(80), (contentViewport.ClientSize.Width - S(28) - S(32)) / 3);
                for (int i = 0; i < 3; i++)
                {
                    var nameLabel = new Label { Text = names[i], AutoSize = true, Font = new Font(Font.FontFamily, 8F), ForeColor = Muted, Location = P(16 + i * columnWidth, top) };
                    var priceLabel = new Label { Text = CreditTokensFormat.UnitPrice(prices[i]) + " 积分", AutoSize = false, AutoEllipsis = true, Height = S(18), Font = new Font(Font.FontFamily, 9F, FontStyle.Bold), ForeColor = Primary, Location = P(16 + i * columnWidth, top + 18) };
                    var pureLabel = new Label { Text = pure[i] is null ? "—" : CreditTokensFormat.TokensPerCredit(pure[i]) + " Token/积分", AutoSize = false, AutoEllipsis = true, Height = S(16), Font = new Font(Font.FontFamily, 7.5F), ForeColor = Muted, Location = P(16 + i * columnWidth, top + 37) };
                    priceLabel.Width = pureLabel.Width = columnWidth - S(8);
                    cells.Add([nameLabel, priceLabel, pureLabel]);
                    box.Controls.AddRange([nameLabel, priceLabel, pureLabel]);
                }
                top += 58;
                string footnote = m.Formula.Kind == "segmented" && active.IntervalOnly
                    ? "仅为最近吻合区间，价格可能已变化；完整分段见展开明细。"
                    : "线性拟合只表示与账单吻合，不代表永久单价；综合均价随 Token 构成（缓存占比）变化。";
                AddLine(footnote, new Font(Font.FontFamily, 8F), Muted, 18);
            }
            else
            {
                string kind = CreditTokensFormat.FormulaBadge(m.Formula.Kind);
                AddLine(kind + " · 不硬拆分项单价" + (m.Formula.Kind == "insufficient" ? "（样本不足）" : ""),
                    new Font(Font.FontFamily, 8.5F, FontStyle.Bold), Muted, 20);
                if (m.Tokens > 0)
                {
                    double million = m.Tokens / 1e6;
                    AddLine("实测构成（百万 Token）：新输入 " + (m.Paid.FreshInput / 1e6).ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) +
                        " · 缓存读 " + (m.Paid.CacheRead / 1e6).ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) +
                        " · 输出 " + (m.Paid.Output / 1e6).ToString("0.00", System.Globalization.CultureInfo.InvariantCulture),
                        new Font(Font.FontFamily, 8.5F), theme.Secondary, 20);
                }
            }
        }
        else if (m.Kind == "free" || (m.Free.Requests > 0 && m.Paid.CreditsNum == 0 && m.Kind != "unknown_credit"))
        {
            AddLine("0 积分免费产出", new Font(Font.FontFamily, 12F, FontStyle.Bold), Accent, 24);
            AddLine(m.Free.Requests + " 次 · " + CreditTokensFormat.MillionTokens(m.Free.Tokens) + " 百万 Token", new Font(Font.FontFamily, 8.5F), Muted, 20);
            AddLine("实扣 0 积分，积分/百万 Token 与每积分 Token 均无定义（不是 0）。", new Font(Font.FontFamily, 8.5F), theme.Secondary, 20);
            AddLine("新输入 " + CreditTokensFormat.MillionTokens(m.Free.FreshInput) + " · 缓存读 " + CreditTokensFormat.MillionTokens(m.Free.CacheRead) +
                " · 输出 " + CreditTokensFormat.MillionTokens(m.Free.Output) + "（百万 Token）", new Font(Font.FontFamily, 8F), Muted, 18);
        }
        else
        {
            AddLine("未走平台积分（credit 未记录）", new Font(Font.FontFamily, 10.5F, FontStyle.Bold), Accent, 24);
            long tokens = m.Unknown.Tokens > 0 ? m.Unknown.Tokens : m.Tokens;
            int requests = m.Unknown.Requests > 0 ? m.Unknown.Requests : m.Requests;
            AddLine(requests + " 次请求 · " + CreditTokensFormat.MillionTokens(tokens) + " 百万 Token。credit=null 不当作 0 积分，也不混入摊薄。",
                new Font(Font.FontFamily, 8.5F), theme.Secondary, 20);
            if (m.UpstreamModels.Count > 0 || (m.Model.Length > 0 && m.Model != m.Sku))
                AddLine("上游模型记录为 " + (m.UpstreamModels.Count == 0 ? m.Model : string.Join("、", m.UpstreamModels)) + "，按请求 SKU 单独归类。",
                    new Font(Font.FontFamily, 8F), Muted, 18);
        }

        if (expanded)
        {
            AddLine("逐月明细", new Font(Font.FontFamily, 8.5F, FontStyle.Bold), Primary, 20);
            if (m.Monthly.Count == 0) AddLine("暂无逐月记录", new Font(Font.FontFamily, 8F), Muted, 18);
            foreach (var point in m.Monthly)
            {
                string line = point.Month + " · 请求 " + point.Requests + " · 付费 " + point.PaidRequests + " 次 · 实扣 " +
                    CreditTokensFormat.Credits(point.PaidCredits) + " 积分 · 付费 " + CreditTokensFormat.MillionTokens(point.PaidTokens) +
                    " 百万 Token · 均价 " + CreditTokensFormat.OverallPrice(point.CreditPer1MOverall) + " 积分/百万 Token";
                string? change = CreditTokensFormat.MonthlyCostBadge([point]);
                if (change is not null) line += " · " + change;
                AddLine(line, new Font(Font.FontFamily, 8F), Muted, 18);
                if (point.FitReliable && point.FitCreditPer1M.HasAny)
                    AddLine("  分项：新输入 " + CreditTokensFormat.UnitPrice(point.FitCreditPer1M.Fresh) + " · 缓存读 " +
                        CreditTokensFormat.UnitPrice(point.FitCreditPer1M.Cache) + " · 输出 " + CreditTokensFormat.UnitPrice(point.FitCreditPer1M.Output) + " 积分/百万 Token",
                        new Font(Font.FontFamily, 7.5F), Muted, 16);
            }
            if (m.Formula.Segments.Count > 0)
            {
                AddLine("分段变价（积分 / 百万 Token）", new Font(Font.FontFamily, 8.5F, FontStyle.Bold), Primary, 20);
                foreach (var segment in m.Formula.Segments.Take(8))
                {
                    string line = segment.Label + " · " + segment.Requests + " 次";
                    if (segment.Fit is { } fit)
                        line += " · 新输入 " + CreditTokensFormat.UnitPrice(fit.CreditPer1M.Fresh) + " · 缓存读 " +
                            CreditTokensFormat.UnitPrice(fit.CreditPer1M.Cache) + " · 输出 " + CreditTokensFormat.UnitPrice(fit.CreditPer1M.Output);
                    AddLine(line, new Font(Font.FontFamily, 8F), Muted, 18);
                }
            }
            string adjustment = decimal.TryParse(m.AdjustmentCredits, System.Globalization.NumberStyles.Number, System.Globalization.CultureInfo.InvariantCulture, out decimal adj) && adj != 0
                ? "调整积分：" + CreditTokensFormat.Credits(m.AdjustmentCredits) : "调整积分：无";
            AddLine(adjustment + " · 请求共 " + m.Requests + " 次 · 全部 Token " + CreditTokensFormat.MillionTokens(m.Tokens) + " 百万",
                new Font(Font.FontFamily, 8F), Muted, 18);
        }
        box.Height = top + S(12);
        StyleCard(box);
        content.Controls.Add(box);
    }

    void AddCreditAuxCard(CreditAuxInfo aux, string? note)
    {
        string detail = aux.Requests + " 次 · " + CreditTokensFormat.Credits(aux.Credits) + " 积分（本地无对应模型 Token，单独列示不分摊）";
        var lines = aux.BySource.Select(source => CreditTokensFormat.AuxSourceLabel(source.Source) + "：" + source.Requests + " 次 / " + CreditTokensFormat.Credits(source.Credits) + " 积分").ToList();
        if (lines.Count == 0) lines.Add(detail);
        AddCreditWrappedCard("独立扣费记录（credit-usage）", string.Join("\n", lines), "credit-aux-card");
    }

    void AddCreditsPage()
    {
        AddHeading("积分对应", "原生积分 ↔ Token 等效关系 · 只读本地账单 · 不做金额换算");
        var reload = new RoundedActionButton(theme)
        {
            Name = "credit-reload", Text = creditTokensLoading ? "正在读取…" : "重新读取本地积分账单",
            Height = S(40), Margin = Pad(0, 0, 0, 12), ForeColor = Primary, Enabled = !creditTokensLoading
        };
        reload.FlatAppearance.BorderColor = theme.Border;
        reload.Click += (_, _) => _ = RefreshCreditTokensAsync(force: true);
        content.Controls.Add(reload);
        AddCreditPeriodSelector();
        if (creditTokensLoading && creditTokensJson is null)
        {
            AddCard("积分对应", "正在读取本地积分账单", "不触发全量采集，只读本地逐响应记录", null);
            return;
        }
        if (creditTokensError is not null)
        {
            AddCard("读取积分对应失败", "暂时无法读取", creditTokensError, null);
            if (creditTokensJson is null) return;
        }
        var report = CreditReport.Parse(creditTokensJson);
        if (report is null)
        {
            AddCard("积分对应", "暂无数据", "等待读取本地 WorkBuddy 积分账单", null);
            return;
        }
        if (report.WorkbuddyStatus != "available")
        {
            string title = report.WorkbuddyStatus switch
            {
                "disabled" => "WorkBuddy 来源已关闭",
                "skipped_low_resource" => "省资源模式已跳过",
                _ => "暂时无法读取本地积分账单"
            };
            string detail = report.WorkbuddyStatus switch
            {
                "disabled" => "可在托盘菜单重新开启 WorkBuddy 来源。",
                "skipped_low_resource" => "当前处于省资源模式，未读取 WorkBuddy 本地账单。",
                _ => string.IsNullOrEmpty(report.WorkbuddyReason) ? "本地日志暂时无法解析，请稍后重试。" : report.WorkbuddyReason
            };
            AddCard("WorkBuddy 积分 ↔ Token", title, detail, null);
            return;
        }
        if (!report.Periods.TryGetValue(creditPeriod, out var period))
        {
            AddCard("积分对应", "该周期暂无数据", "切换周期或稍后重试", null);
            return;
        }
        AddCreditSummary(period.Summary);
        if (period.Models.Count == 0 && period.Aux.Requests == 0)
        {
            AddCard(creditPeriod == "all" ? "本地还没有 WorkBuddy 积分记录" : "该时段没有 WorkBuddy 用量记录",
                "只统计本地日志里的逐响应原始记录", "不做跨平台估算，也不把未记录积分当作 0", null);
        }
        else
        {
            AddCreditFilterBar(period.Models);
            var filtered = period.Models.Where(model => CreditFilterMatch(model, creditFilter)).ToList();
            if (filtered.Count == 0) AddCard("模型 SKU", "没有匹配当前筛选的模型", "切换筛选查看其他模型", null);
            foreach (var model in filtered) AddCreditModelCard(model);
        }
        if (period.Aux.Requests > 0)
            AddCreditAuxCard(period.Aux, report.Notes.FirstOrDefault(note => note.Contains("credit-usage", StringComparison.Ordinal)));
        if (report.Notes.Count > 0)
        {
            var toggle = new RoundedActionButton(theme)
            {
                Name = "credit-notes-toggle", Text = creditShowNotes ? "收起到口径说明" : "查看口径说明",
                Height = S(38), Margin = Pad(0, 0, 0, 12), ForeColor = Primary
            };
            toggle.FlatAppearance.BorderColor = theme.Border;
            toggle.Click += (_, _) => { creditShowNotes = !creditShowNotes; ReRenderCurrentPage(); };
            content.Controls.Add(toggle);
            if (creditShowNotes)
                foreach (var note in report.Notes) AddCreditWrappedCard("口径说明", note, "credit-notes-card");
        }
    }
}
