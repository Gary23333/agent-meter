import SwiftUI

struct CreditTokensView: View {
    @Environment(UsageStore.self) private var store
    @Environment(\.panelTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    private enum PeriodKey: String, CaseIterable, Identifiable {
        case today, week = "7d", month = "30d", all
        var id: String { rawValue }
        var label: String {
            switch self {
            case .today: return "今日"
            case .week: return "近7天"
            case .month: return "近30天"
            case .all: return "全部"
            }
        }
    }

    private enum ModelFilter: String, CaseIterable, Identifiable {
        case all, paid, other
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "全部"
            case .paid: return "付费"
            case .other: return "免费/其他"
            }
        }
    }

    static var previewInitialExpanded: Set<String> = []

    @State private var period: PeriodKey = .all
    @State private var filter: ModelFilter = .all
    @State private var query = ""
    @State private var expandedSKUs: Set<String> = CreditTokensView.previewInitialExpanded
    @State private var showNotes = false

    private var inkPrimary: Color { theme.textColor(.primary, scheme: scheme) }
    private var inkSecondary: Color { theme.textColor(.secondary, scheme: scheme) }
    private var inkTertiary: Color { theme.textColor(.tertiary, scheme: scheme) }

    private var accentCyan: Color { scheme == .dark ? Color(red: 0.24, green: 0.88, blue: 0.98) : Color(red: 0.04, green: 0.48, blue: 0.66) }
    private var accentMint: Color { scheme == .dark ? Color(red: 0.32, green: 0.90, blue: 0.64) : Color(red: 0.05, green: 0.56, blue: 0.36) }
    private var accentAmber: Color { scheme == .dark ? Color(red: 1.0, green: 0.79, blue: 0.34) : Color(red: 0.78, green: 0.46, blue: 0.02) }
    private var accentViolet: Color { scheme == .dark ? Color(red: 0.73, green: 0.60, blue: 1.0) : Color(red: 0.46, green: 0.30, blue: 0.84) }
    private var accentPink: Color { scheme == .dark ? Color(red: 1.0, green: 0.58, blue: 0.80) : Color(red: 0.80, green: 0.22, blue: 0.48) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            topBar
            periodPicker
            contentBody
        }
        .task { await store.loadCreditTokens() }
    }

    // MARK: 顶部与周期

    private var topBar: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle().fill(accentCyan.opacity(0.15))
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(accentCyan)
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("原生积分 ↔ Token 等效关系").font(theme.font(12.5, weight: .semibold)).foregroundStyle(inkPrimary)
                Text("积分/百万 Token 口径 · 只读本地账单 · 不做金额换算").font(theme.font(9.5)).foregroundStyle(inkSecondary)
            }
            Spacer(minLength: 4)
            IconButton(symbol: "arrow.clockwise", help: "重新读取并计算本地积分账单（不触发全量采集）", spinning: store.isCreditTokensLoading) {
                Task { await store.loadCreditTokens(force: true) }
            }
        }
    }

    private var periodPicker: some View {
        HStack(spacing: 5) {
            ForEach(PeriodKey.allCases) { p in
                let on = period == p
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { period = p }
                } label: {
                    Text(p.label)
                        .font(theme.font(11, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? accentCyan : inkSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(on ? accentCyan.opacity(0.15) : Color.primary.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(on ? accentCyan.opacity(0.4) : Color.clear, lineWidth: 0.8))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var contentBody: some View {
        if let error = store.creditTokensError {
            Card(tint: .orange) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("读取积分对应失败").font(theme.font(12, weight: .semibold)).foregroundStyle(inkPrimary)
                        Text(error).font(theme.font(10.5)).foregroundStyle(inkSecondary).textSelection(.enabled)
                    }
                }
            }
        }

        if let raw = store.creditTokens {
            let report = CreditTokensReport(json: raw)
            if report.workbuddyStatus != "available" {
                statusCard(report)
            } else if let periodData = report.periods[period.rawValue] {
                periodContent(periodData, notes: report.notes)
            } else {
                Card {
                    Text("该周期暂无投影数据，点右上角刷新重试。").font(theme.font(11)).foregroundStyle(inkSecondary)
                }
            }
            bottomSections(report)
        } else if store.isCreditTokensLoading {
            HStack {
                Spacer()
                ProgressView().controlSize(.small)
                Text("正在分析本地积分账单…").font(theme.font(11)).foregroundStyle(inkSecondary)
                Spacer()
            }
            .padding(.vertical, 40)
        } else if store.creditTokensError == nil {
            Card {
                HStack {
                    Text("尚未加载积分对应数据。").font(theme.font(11)).foregroundStyle(inkSecondary)
                    Spacer()
                    Button("加载") { Task { await store.loadCreditTokens(force: true) } }.font(theme.font(11))
                }
            }
        }
    }

    @ViewBuilder private func statusCard(_ report: CreditTokensReport) -> some View {
        Card(tint: accentAmber) {
            VStack(alignment: .leading, spacing: 7) {
                Text(statusTitle(report.workbuddyStatus)).font(theme.font(12.5, weight: .semibold)).foregroundStyle(inkPrimary)
                Text(statusDetail(report)).font(theme.font(11)).foregroundStyle(inkSecondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("重新检查") { Task { await store.loadCreditTokens(force: true) } }
                        .font(theme.font(11, weight: .medium))
                    Button("来源与省资源设置…") { DataStatusWindow.show() }
                        .font(theme.font(11))
                }
                .buttonStyle(.link)
            }
        }
    }

    private func statusTitle(_ status: String) -> String {
        switch status {
        case "disabled": return "WorkBuddy 来源已关闭"
        case "skipped_low_resource": return "省资源模式已跳过本地账本"
        case "not_found": return "未找到本机 WorkBuddy 日志"
        default: return "积分账本暂不可用（\(status)）"
        }
    }

    private func statusDetail(_ report: CreditTokensReport) -> String {
        switch report.workbuddyStatus {
        case "disabled":
            return "WorkBuddy 已被来源开关关闭，积分对应不会读取它的本地文件。在「来源开关」或「数据状态」中重新开启后即可计算。"
        case "skipped_low_resource":
            return "开启省资源模式后，本地积分账本分析会暂停以节省 CPU 与磁盘读取。关闭省资源模式后点「重新检查」即可查看。"
        case "not_found":
            return "未在本机找到 ~/.workbuddy/projects 目录（或其中还没有会话记录）。如果你用过 WorkBuddy，请确认日志路径未被迁移。"
        default:
            return report.workbuddyReason.isEmpty ? "本地日志暂时无法解析，请稍后重试。" : report.workbuddyReason
        }
    }

    // MARK: 周期汇总与模型列表

    @ViewBuilder private func periodContent(_ p: CreditPeriodData, notes: [String]) -> some View {
        summaryGrid(p.summary, models: p.models)

        if p.models.isEmpty && p.aux.requests == 0 {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text(period == .all ? "本地还没有 WorkBuddy 积分记录" : "该时段没有 WorkBuddy 用量记录")
                        .font(theme.font(12, weight: .semibold)).foregroundStyle(inkPrimary)
                    Text("只统计本地日志里的逐响应原始记录（rawUsage.credit 与 Token 字段），不做跨平台估算。")
                        .font(theme.font(10.5)).foregroundStyle(inkSecondary)
                    if period != .all {
                        Button("查看全部时间") { period = .all }.font(theme.font(11, weight: .medium)).buttonStyle(.link)
                    }
                }
            }
        } else {
            filterAndSearch(models: p.models)
            let list = filteredModels(p.models)
            if list.isEmpty {
                Text("没有匹配当前筛选的模型 SKU。").font(theme.font(11)).foregroundStyle(inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 10)
            } else {
                ForEach(list) { item in
                    modelCard(item)
                }
            }
        }

        if p.aux.requests > 0 {
            auxCard(p.aux, auxNote: notes.first(where: { $0.contains("credit-usage") }))
        }
    }

    private func summaryGrid(_ s: CreditPeriodSummary, models: [CreditModelItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                statTile(label: "实扣积分（原生）", value: CreditTokensFormat.credits(s.paidCredits),
                         sub: "付费 \(s.paidRequests) 次 · \(s.paidSkuCount) 个 SKU", color: accentAmber)
                statTile(label: "付费 Token（百万 Token）", value: CreditTokensFormat.millionTokens(s.paidTokens),
                         sub: "免费另计 \(CreditTokensFormat.millionTokens(s.freeTokens)) 百万 Token", color: accentCyan)
                statTile(label: "积分/百万 Token · 实扣",
                         value: CreditTokensFormat.overallPrice(s.paidCreditPer1MOverall),
                         sub: s.paidTokensPerCredit != nil ? "约 \(CreditTokensFormat.tokensPerCredit(s.paidTokensPerCredit)) Token/积分" : "本期无实扣积分，均价无定义",
                         color: accentMint, highlight: true)
                statTile(label: "积分/百万 Token · 摊薄",
                         value: CreditTokensFormat.overallPrice(s.blendedCreditPer1MOverall),
                         sub: blendedSub(s), color: accentViolet, highlight: false)
            }

            FlowNoteLine(parts: summaryChips(s))
        }
    }

    private func blendedSub(_ s: CreditPeriodSummary) -> String {
        if let save = CreditTokensFormat.freeSavingsRatio(paid: s.paidCreditPer1MOverall, blended: s.blendedCreditPer1MOverall) {
            return "免费摊薄省积分 " + CreditTokensFormat.percent(save) + "（不含自带 Key）"
        }
        return s.blendedCreditPer1MOverall != nil ? "无免费摊薄加成，与付费均价一致" : "实扣为 0，不计算摊薄"
    }

    private func summaryChips(_ s: CreditPeriodSummary) -> [String] {
        var parts: [String] = []
        if s.freeRequests > 0 { parts.append("0 积分免费 \(s.freeRequests) 次") }
        if s.unknownCreditRequests > 0 { parts.append("未走积分 \(s.unknownCreditRequests) 次") }
        if s.linearSkuCount > 0 { parts.append("稳定线性 \(s.linearSkuCount) 个") }
        if s.segmentedSkuCount > 0 { parts.append("分段变价 \(s.segmentedSkuCount) 个") }
        return parts
    }

    private func statTile(label: String, value: String, sub: String, color: Color, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(theme.font(10)).foregroundStyle(inkSecondary).lineLimit(1)
            Text(value)
                .font(theme.number(highlight ? 18 : 16))
                .foregroundStyle(highlight ? color : inkPrimary)
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(sub).font(theme.font(9)).foregroundStyle(inkTertiary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(highlight ? color.opacity(0.10) : Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .strokeBorder(highlight ? color.opacity(0.3) : Color.primary.opacity(0.06), lineWidth: 0.8))
    }

    private func filterAndSearch(models: [CreditModelItem]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                ForEach(ModelFilter.allCases) { f in
                    let count = countForFilter(f, in: models)
                    let on = filter == f
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { filter = f }
                    } label: {
                        Text("\(f.label) \(count)")
                            .font(theme.font(10.5, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? accentCyan : inkSecondary)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill(on ? accentCyan.opacity(0.14) : Color.primary.opacity(0.05)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(inkTertiary)
                TextField("筛选模型名或 SKU…", text: $query)
                    .textFieldStyle(.plain).font(theme.font(11)).foregroundStyle(inkPrimary)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(inkTertiary)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.6))
        }
    }

    private func countForFilter(_ f: ModelFilter, in models: [CreditModelItem]) -> Int {
        switch f {
        case .all: return models.count
        case .paid: return models.filter { $0.kind == "paid" }.count
        case .other: return models.filter { $0.kind != "paid" }.count
        }
    }

    private func filteredModels(_ models: [CreditModelItem]) -> [CreditModelItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return models.filter { m in
            if filter == .paid && m.kind != "paid" { return false }
            if filter == .other && m.kind == "paid" { return false }
            if q.isEmpty { return true }
            let hay = (m.sku + " " + m.displayName + " " + m.model + " " + m.upstreamModels.joined(separator: " ")).lowercased()
            return hay.contains(q)
        }
    }

    // MARK: 单个模型卡片

    @ViewBuilder private func modelCard(_ m: CreditModelItem) -> some View {
        let expanded = expandedSKUs.contains(m.sku)
        let fColor = formulaTint(m.formula.kind)
        Card(tint: m.kind == "paid" ? fColor : (m.kind == "free" ? accentPink : inkTertiary)) {
            // 头部（点击展开/收起）
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expanded { expandedSKUs.remove(m.sku) } else { expandedSKUs.insert(m.sku) }
                }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(m.displayName).font(theme.font(13, weight: .semibold)).foregroundStyle(inkPrimary)
                                .lineLimit(1)
                            pill(m.formula.kind == "not_applicable" ? CreditTokensFormat.kindBadge(m.kind) : CreditTokensFormat.formulaBadge(m.formula.kind),
                                 color: m.formula.kind == "not_applicable" ? (m.kind == "free" ? accentPink : inkSecondary) : fColor)
                        }
                        HStack(spacing: 6) {
                            Text("SKU \(m.sku)").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(inkTertiary).lineLimit(1)
                            if m.free.requests > 0 && m.kind == "paid" {
                                Text("含免费 \(m.free.requests) 次").font(theme.font(9)).foregroundStyle(accentViolet)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(inkTertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .padding(.top, 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            mainBody(m)
            if expanded {
                expandedDetail(m)
            }
        }
    }

    @ViewBuilder private func mainBody(_ m: CreditModelItem) -> some View {
        if m.kind == "paid" && (m.paid.creditsNum > 0 || m.paid.tokensPerCredit != nil) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("实扣 \(CreditTokensFormat.credits(m.paid.credits)) 积分")
                        .font(theme.font(12, weight: .semibold)).foregroundStyle(inkPrimary).lineLimit(1).minimumScaleFactor(0.85)
                    Text("· \(m.paid.requests) 次").font(theme.font(9)).foregroundStyle(inkTertiary).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("均价 \(CreditTokensFormat.overallPrice(m.paid.creditPer1MOverall))")
                        .font(theme.number(13)).foregroundStyle(accentCyan).lineLimit(1).minimumScaleFactor(0.85)
                    Text("积分/百万 Token").font(theme.font(9, weight: .medium)).foregroundStyle(inkSecondary).lineLimit(1)
                }
                if let b = m.blendedCreditPer1MOverall,
                   let save = CreditTokensFormat.freeSavingsRatio(paid: m.paid.creditPer1MOverall, blended: b) {
                    Text("含本 SKU 免费摊薄后 \(CreditTokensFormat.overallPrice(b)) 积分/百万 Token（每百万省积分 \(CreditTokensFormat.percent(save))）")
                        .font(theme.font(9.5, weight: .medium)).foregroundStyle(accentViolet)
                        .fixedSize(horizontal: false, vertical: true)
                }
                formulaSummary(m)
            }
        } else if m.kind == "free" || (m.free.requests > 0 && m.paid.creditsNum == 0 && m.kind != "unknown_credit") {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text("0 积分免费产出").font(theme.font(17, weight: .bold)).foregroundStyle(accentPink)
                    Spacer()
                    Text("\(m.free.requests) 次 · \(CreditTokensFormat.millionTokens(m.free.tokens)) 百万 Token")
                        .font(theme.font(10)).foregroundStyle(inkSecondary)
                }
                Text("实扣 0 积分，积分/百万 Token 与每积分 Token 均无定义（不是 0）。")
                    .font(theme.font(10)).foregroundStyle(inkSecondary).fixedSize(horizontal: false, vertical: true)
                Text("新输入 \(CreditTokensFormat.millionTokens(m.free.freshInput)) · 缓存读 \(CreditTokensFormat.millionTokens(m.free.cacheRead)) · 输出 \(CreditTokensFormat.millionTokens(m.free.output))（百万 Token）")
                    .font(theme.font(9.5)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
                if let orig = m.free.originalCreditSum, m.free.originalCreditRows > 0 {
                    Text("部分记录（\(m.free.originalCreditRows) 条）带豁免前原价参考，合计 \(CreditTokensFormat.credits(String(orig))) 积分，仅作参考。")
                        .font(theme.font(9.5)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                Text("未走平台积分（credit 未记录）").font(theme.font(14, weight: .semibold)).foregroundStyle(accentCyan)
                Text("\(m.unknown.requests > 0 ? m.unknown.requests : m.requests) 次请求 · \(CreditTokensFormat.millionTokens(m.unknown.tokens > 0 ? m.unknown.tokens : m.tokens)) 百万 Token。credit=null 不当作 0 积分，也不混入摊薄。")
                    .font(theme.font(10)).foregroundStyle(inkSecondary).fixedSize(horizontal: false, vertical: true)
                if m.upstreamModels.count > 0 || (m.model != m.sku && !m.model.isEmpty) {
                    Text("上游模型记录为 \(m.upstreamModels.isEmpty ? m.model : m.upstreamModels.joined(separator: "、"))，按请求 SKU 单独归类。")
                        .font(theme.font(9.5)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func formulaSummary(_ m: CreditModelItem) -> some View {
        let f = m.formula
        if let active = f.active {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("分项单价（积分 / 百万 Token）").font(theme.font(10, weight: .semibold)).foregroundStyle(inkSecondary)
                    Spacer(minLength: 4)
                    Text("精确命中 \(CreditTokensFormat.percent(active.exactMatchRate))").font(theme.font(9.5, weight: .medium)).foregroundStyle(accentMint)
                }
                HStack(spacing: 6) {
                    priceCell("新输入", price: active.creditPer1M.fresh, pureTokens: active.tokensPerCredit.fresh, color: accentCyan)
                    priceCell("缓存读", price: active.creditPer1M.cache, pureTokens: active.tokensPerCredit.cache, color: accentMint)
                    priceCell("输出", price: active.creditPer1M.output, pureTokens: active.tokensPerCredit.output, color: accentAmber)
                }
                Text(linearFootnote(m))
                    .font(theme.font(9)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
                if f.kind == "segmented", active.intervalOnly {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "clock.badge.exclamationmark").font(.system(size: 10)).foregroundStyle(accentAmber)
                        Text("区间单价（\(active.label ?? "最近吻合区间")，覆盖付费样本 \(CreditTokensFormat.percent(active.shareOfPaid))），非全时段统一价。展开对比各时段与逐月均价。")
                            .font(theme.font(10)).foregroundStyle(accentAmber).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(7)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accentAmber.opacity(0.10)))
                }
            }
        } else if m.costSpread.hasAny || f.kind == "approximate" || m.paid.creditPer1MOverall != nil {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(CreditTokensFormat.overallPrice(m.paid.creditPer1MOverall))
                        .font(theme.number(21)).foregroundStyle(accentAmber).lineLimit(1)
                    Text("积分 / 百万 Token（实测综合均价）").font(theme.font(10, weight: .medium)).foregroundStyle(inkSecondary)
                    Spacer(minLength: 4)
                }
                if m.costSpread.hasAny {
                    costSpreadBar(m.costSpread)
                }
                Text(f.kind == "insufficient"
                     ? "付费样本不足，暂不拟合分项单价；上方为付费实测综合均价，下方为三类 Token 消耗。"
                     : "积分按整次响应扣费并随时段/峰谷档位波动，没有单一稳定单价，不硬拆假分项单价；仅给实测综合均价与波动区间。")
                    .font(theme.font(9.5)).foregroundStyle(inkSecondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("付费 Token 消耗（单位：百万 Token）").font(theme.font(9)).foregroundStyle(inkTertiary)
                    HStack(spacing: 5) {
                        mixVolumeCell("新输入", tokens: m.paid.freshInput, total: m.paid.tokens, color: accentCyan)
                        mixVolumeCell("缓存读", tokens: m.paid.cacheRead, total: m.paid.tokens, color: accentMint)
                        mixVolumeCell("输出", tokens: m.paid.output, total: m.paid.tokens, color: accentAmber)
                    }
                }
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accentAmber.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(accentAmber.opacity(0.18), lineWidth: 0.7))
        } else {
            Text("付费样本不足，暂无法计算积分/百万 Token。")
                .font(theme.font(10)).foregroundStyle(inkTertiary)
        }
    }

    private func linearFootnote(_ m: CreditModelItem) -> String {
        let cacheShare = m.paid.tokens > 0 ? Double(m.paid.cacheRead) / Double(m.paid.tokens) : 0
        if cacheShare >= 0.3 {
            return "综合均价 \(CreditTokensFormat.overallPrice(m.paid.creditPer1MOverall)) 远低于新输入单价，是因为缓存读占付费 Token \(CreditTokensFormat.percent(cacheShare))（缓存单价低）；格内小字为纯买 Token/积分。"
        }
        return "实测综合均价 \(CreditTokensFormat.overallPrice(m.paid.creditPer1MOverall)) 积分/百万 Token 按三类 Token 实际占比加权；格内小字为纯买 Token/积分。"
    }

    private func priceCell(_ label: String, price: Double?, pureTokens: Double?, color: Color) -> some View {
        VStack(spacing: 3) {
            Text(label).font(theme.font(9.5, weight: .medium)).foregroundStyle(inkSecondary).lineLimit(1)
            Text(CreditTokensFormat.unitPrice(price))
                .font(theme.number(16)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
            Text(pureTokens != nil ? "纯买 \(CreditTokensFormat.tokensPerCredit(pureTokens))" : "积分/百万")
                .font(theme.font(8)).foregroundStyle(inkTertiary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.vertical, 7).padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(color.opacity(0.18), lineWidth: 0.6))
    }

    private func mixVolumeCell(_ label: String, tokens: Int, total: Int, color: Color) -> some View {
        let share = total > 0 ? Double(tokens) / Double(total) : nil
        return VStack(alignment: .leading, spacing: 2) {
            Text(label).font(theme.font(9, weight: .medium)).foregroundStyle(inkSecondary).lineLimit(1)
            Text(CreditTokensFormat.millionTokens(tokens)).font(theme.number(12)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
            Text(CreditTokensFormat.percent(share) + " 占比").font(theme.font(8)).foregroundStyle(inkTertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.opacity(0.08)))
    }

    private func costSpreadBar(_ s: CreditSpread) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("逐请求积分/百万 Token 区间（P25–P75，越低越省积分）").font(theme.font(8.5)).foregroundStyle(inkTertiary)
            Capsule().fill(LinearGradient(colors: [accentMint.opacity(0.75), accentCyan.opacity(0.75), accentAmber.opacity(0.85)], startPoint: .leading, endPoint: .trailing))
                .frame(height: 6)
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("P25").font(theme.font(8.5)).foregroundStyle(inkTertiary)
                    Text(CreditTokensFormat.overallPrice(s.p25)).font(theme.number(11)).foregroundStyle(inkPrimary)
                }
                Spacer()
                VStack(alignment: .center, spacing: 1) {
                    Text("中位 P50").font(theme.font(8.5)).foregroundStyle(accentCyan)
                    Text(CreditTokensFormat.overallPrice(s.p50)).font(theme.number(11)).foregroundStyle(accentCyan)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("P75").font(theme.font(8.5)).foregroundStyle(inkTertiary)
                    Text(CreditTokensFormat.overallPrice(s.p75)).font(theme.number(11)).foregroundStyle(inkPrimary)
                }
            }
        }
    }

    // MARK: 展开详情

    @ViewBuilder private func expandedDetail(_ m: CreditModelItem) -> some View {
        Divider().overlay(Color.primary.opacity(0.1))

        // 付费 Token 构成四色条
        if m.paid.tokens > 0 {
            tokenMixBar(m.paid)
        }

        // 分段列表（积分 / 百万 Token 三列对齐对比）
        if m.formula.segments.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("时间分段单价（按连续变点切分）").font(theme.font(10.5, weight: .semibold)).foregroundStyle(inkSecondary)
                    Spacer()
                    Text("单位：积分/百万 Token").font(theme.font(9)).foregroundStyle(inkTertiary)
                }
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        Text("时段").font(theme.font(8.5, weight: .medium)).foregroundStyle(inkTertiary)
                            .frame(width: 106, alignment: .leading)
                        Text("新输入").font(theme.font(8.5, weight: .medium)).foregroundStyle(inkTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("缓存读").font(theme.font(8.5, weight: .medium)).foregroundStyle(inkTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("输出").font(theme.font(8.5, weight: .medium)).foregroundStyle(inkTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 8).padding(.top, 4)
                    ForEach(m.formula.segments) { seg in
                        HStack(spacing: 4) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(seg.label).font(theme.font(10, weight: .semibold)).foregroundStyle(inkPrimary).lineLimit(1)
                                Text("占 \(CreditTokensFormat.percent(seg.shareOfPaid)) · 命中 \(CreditTokensFormat.percent(seg.fit?.exactMatchRate))")
                                    .font(theme.font(8)).foregroundStyle(inkTertiary).lineLimit(1)
                            }
                            .frame(width: 106, alignment: .leading)
                            Text(CreditTokensFormat.unitPrice(seg.fit?.creditPer1M.fresh))
                                .font(theme.number(12)).foregroundStyle(accentCyan).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(CreditTokensFormat.unitPrice(seg.fit?.creditPer1M.cache))
                                .font(theme.number(12)).foregroundStyle(accentMint).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(CreditTokensFormat.unitPrice(seg.fit?.creditPer1M.output))
                                .font(theme.number(12)).foregroundStyle(accentAmber).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
                    }
                }
                Text("「占」为该时段占付费样本比例，「命中」为按 0.01 积分四舍五入后的账单精确命中率。")
                    .font(theme.font(8.5)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }

        // 逐月等效变化
        if !m.monthly.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("逐月实测（积分 / 百万 Token）").font(theme.font(10.5, weight: .semibold)).foregroundStyle(inkSecondary)
                        Text("均价越低越省积分；分项单价仅在当月拟合可靠时列出").font(theme.font(8.5)).foregroundStyle(inkTertiary)
                    }
                    Spacer(minLength: 4)
                    if let badge = CreditTokensFormat.monthlyCostBadge(m.monthly) {
                        let rising = (CreditTokensFormat.monthlyCostChange(m.monthly) ?? 0) >= 0
                        let bc = rising ? accentAmber : accentMint
                        Text(badge).font(theme.font(9, weight: .semibold)).foregroundStyle(bc)
                            .lineLimit(1).minimumScaleFactor(0.85)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(bc.opacity(0.13)))
                    }
                }
                ForEach(m.monthly) { p in
                    monthlyRow(p)
                }
            }
        }

        if m.thinkingTokensInOutput > 0 || m.quotaFlaggedRequests > 0 {
            VStack(alignment: .leading, spacing: 2) {
                if m.thinkingTokensInOutput > 0 {
                    Text("其中思考（reasoning）Token \(CreditTokensFormat.tokenCount(m.thinkingTokensInOutput)) 已包含在输出 Token 内，未重复相加。")
                }
                if m.quotaFlaggedRequests > 0 {
                    Text("\(m.quotaFlaggedRequests) 次响应带有模型专属额度池标记（quota 字段，非积分单价倍率）。")
                }
            }
            .font(theme.font(9.5)).foregroundStyle(inkTertiary)
        }
        if m.adjustmentCredits != 0 {
            Text("存在积分调整项 \(CreditTokensFormat.credits(String(m.adjustmentCredits))) 积分（已从扣费口径单独记录）。")
                .font(theme.font(9.5)).foregroundStyle(inkTertiary)
        }
    }

    private func tokenMixBar(_ p: CreditPaidStats) -> some View {
        let total = Double(max(1, p.freshInput + p.cacheRead + p.cacheWrite + p.output))
        let f1 = Double(p.freshInput) / total
        let f2 = Double(p.cacheRead) / total
        let f3 = Double(p.cacheWrite) / total
        let f4 = Double(p.output) / total
        return VStack(alignment: .leading, spacing: 5) {
            Text("付费 Token 构成（合计 \(CreditTokensFormat.millionTokens(p.tokens)) 百万 Token）").font(theme.font(10)).foregroundStyle(inkSecondary)
            GeometryReader { geo in
                HStack(spacing: 1.5) {
                    Rectangle().fill(accentCyan).frame(width: max(0, geo.size.width * CGFloat(f1)))
                    Rectangle().fill(accentMint).frame(width: max(0, geo.size.width * CGFloat(f2)))
                    Rectangle().fill(accentViolet).frame(width: max(0, geo.size.width * CGFloat(f3)))
                    Rectangle().fill(accentAmber).frame(width: max(0, geo.size.width * CGFloat(f4)))
                }
            }
            .frame(height: 7)
            .clipShape(Capsule())
            Text("新输入 \(CreditTokensFormat.millionTokens(p.freshInput))（\(CreditTokensFormat.percent(f1))） · 缓存读 \(CreditTokensFormat.millionTokens(p.cacheRead))（\(CreditTokensFormat.percent(f2))） · 输出 \(CreditTokensFormat.millionTokens(p.output))（\(CreditTokensFormat.percent(f4))）")
                .font(theme.font(9)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
            if p.cacheWrite > 0 {
                Text("另有缓存写 \(CreditTokensFormat.millionTokens(p.cacheWrite)) 百万 Token（\(CreditTokensFormat.percent(f3))）已计入合计，未包含在三类拟合列中。")
                    .font(theme.font(9)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func monthlyRow(_ p: CreditMonthlyPoint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(monthLabel(p.month)).font(theme.font(11, weight: .semibold)).foregroundStyle(inkPrimary)
                pill(CreditTokensFormat.pricingTag(p.pricingTag),
                     color: p.pricingTag == "paid_only" ? accentMint : (p.pricingTag == "free_only" ? accentPink : (p.pricingTag == "mixed_free_paid" ? accentViolet : inkTertiary)))
                if let share = p.freeShare, share > 0, share < 1 {
                    Text("免费占 \(CreditTokensFormat.percent(share))").font(theme.font(9)).foregroundStyle(accentViolet)
                }
                Spacer(minLength: 4)
                Text("实扣 \(CreditTokensFormat.credits(p.paidCredits)) 积分").font(theme.font(9.5)).foregroundStyle(inkTertiary).lineLimit(1)
            }
            if p.creditPer1MOverall != nil {
                HStack(spacing: 5) {
                    Text("均价 \(CreditTokensFormat.overallPrice(p.creditPer1MOverall)) 积分/百万 Token")
                        .font(theme.font(10.5, weight: .semibold)).foregroundStyle(inkPrimary)
                    if let b = p.blendedCreditPer1MOverall, let paid = p.creditPer1MOverall, b < paid * 0.99 {
                        Text("· 当月免费摊薄后 \(CreditTokensFormat.overallPrice(b))").font(theme.font(9.5, weight: .medium)).foregroundStyle(accentViolet)
                    }
                    Spacer(minLength: 0)
                }
                .fixedSize(horizontal: false, vertical: true)
                if p.fitReliable && p.fitCreditPer1M.hasAny {
                    HStack {
                        Text("分项 新输入 \(CreditTokensFormat.unitPrice(p.fitCreditPer1M.fresh)) · 缓存读 \(CreditTokensFormat.unitPrice(p.fitCreditPer1M.cache)) · 输出 \(CreditTokensFormat.unitPrice(p.fitCreditPer1M.output))")
                            .font(theme.font(9.5, weight: .medium)).foregroundStyle(accentCyan)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                } else if p.paidRequests >= 12 {
                    Text("当月单价波动或档位混合，不硬列分项单价（约 \(CreditTokensFormat.tokensPerCredit(p.paidTokensPerCredit)) Token/积分）")
                        .font(theme.font(9)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("付费样本 \(p.paidRequests) 次，约 \(CreditTokensFormat.tokensPerCredit(p.paidTokensPerCredit)) Token/积分")
                        .font(theme.font(9)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
                }
            } else if p.freeRequests > 0 && p.unknownCreditRequests == 0 {
                Text("0 积分免费产出（\(CreditTokensFormat.millionTokens(p.freeTokens)) 百万 Token）").font(theme.font(10)).foregroundStyle(accentPink)
            } else if p.unknownCreditRequests > 0 && p.freeRequests == 0 {
                Text("未走平台积分（credit 未记录）").font(theme.font(10)).foregroundStyle(inkTertiary)
            } else {
                Text("无积分扣费记录").font(theme.font(10)).foregroundStyle(inkTertiary)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))
    }

    private func monthLabel(_ raw: String) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 2, let m = Int(parts[1]) else { return raw }
        return "\(m) 月"
    }

    private func formulaTint(_ kind: String) -> Color {
        switch kind {
        case "linear": return accentMint
        case "segmented": return accentAmber
        case "approximate": return accentAmber
        default: return accentCyan
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text).font(theme.font(9, weight: .medium)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.13)))
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }

    // MARK: 底部区块

    private func auxCard(_ aux: CreditAuxInfo, auxNote: String?) -> some View {
        Card(tint: accentAmber) {
            HStack {
                Text("未关联本地 Token 的积分扣费").font(theme.font(12, weight: .semibold)).foregroundStyle(inkPrimary)
                Spacer()
                pill("不计入模型比值", color: accentAmber)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(CreditTokensFormat.credits(aux.credits)).font(theme.number(20)).foregroundStyle(accentAmber)
                Text("积分").font(theme.font(11)).foregroundStyle(inkSecondary)
                Spacer()
                Text("共 \(aux.requests) 笔扣费").font(theme.font(10)).foregroundStyle(inkSecondary)
            }
            ForEach(aux.bySource) { item in
                HStack {
                    Text(CreditTokensFormat.auxSourceLabel(item.source)).font(theme.font(10.5)).foregroundStyle(inkSecondary)
                    Spacer()
                    Text("\(CreditTokensFormat.credits(item.credits)) 积分 · \(item.requests) 笔").font(theme.font(10)).foregroundStyle(inkPrimary)
                }
            }
            Text(auxNote ?? "这些扣费只有积分消耗、没有本地逐响应 Token，单独列示，不分摊到任何模型头上。")
                .font(theme.font(9.5)).foregroundStyle(inkTertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func bottomSections(_ report: CreditTokensReport) -> some View {
        if !report.otherTools.isEmpty {
            Card(tint: inkTertiary) {
                Text("其他积分工具为什么暂不换算").font(theme.font(12, weight: .semibold)).foregroundStyle(inkPrimary)
                ForEach(report.otherTools) { tool in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(tool.name).font(theme.font(11, weight: .medium)).foregroundStyle(inkPrimary)
                            Spacer()
                            pill(tool.convertible ? "可换算" : "不可直接换算", color: tool.convertible ? accentMint : inkSecondary)
                        }
                        Text(tool.reason).font(theme.font(10)).foregroundStyle(inkSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if tool.id != report.otherTools.last?.id {
                        Divider().overlay(Color.primary.opacity(0.08))
                    }
                }
            }
        }

        if !report.notes.isEmpty {
            Card {
                DisclosureGroup(isExpanded: $showNotes) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(report.notes.enumerated()), id: \.offset) { idx, text in
                            HStack(alignment: .top, spacing: 6) {
                                Text("\(idx + 1).").font(theme.font(10, weight: .semibold)).foregroundStyle(accentCyan)
                                Text(text).font(theme.font(10)).foregroundStyle(inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("口径与边界说明（\(report.notes.count) 条）").font(theme.font(11, weight: .semibold)).foregroundStyle(inkSecondary)
                }
                .tint(accentCyan)
            }
        }
    }
}

/// 轻量单行流式摘要（避免引入复杂布局容器）：把若干小短语用「·」连成自适应换行的文本。
private struct FlowNoteLine: View {
    let parts: [String]
    @Environment(\.panelTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(theme.font(9.5))
                .foregroundStyle(theme.textColor(.secondary, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
