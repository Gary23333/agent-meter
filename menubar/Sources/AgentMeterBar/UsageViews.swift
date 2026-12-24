import Charts
import SwiftUI

enum Period: String, CaseIterable, Identifiable {
    case today, week = "7d", month = "30d", all
    var id: String { rawValue }
    var label: String {
        switch self {
        case .today: return "今日"
        case .week: return "7 天"
        case .month: return "30 天"
        case .all: return "全部"
        }
    }
}

/// Usage across this Mac and its synced devices, by app and model.
struct UsageView: View {
    let snapshot: Snapshot
    let now: Date
    /// Optional so previews and reports can render without a backend budget.
    var budget: BudgetStatus? = nil
    /// `GET /v1/sync/history`'s `usage` projection: other devices only.
    var remoteUsage: JSON? = nil
    /// This Mac's archived history that is absent from the live ledgers.
    var restoredUsage: JSON? = nil
    /// The space's other devices, and this Mac's own name, so the per-device
    /// card can label each machine.
    var syncDevices: [JSON] = []
    var localDeviceName: String = ""
    var syncConfigured = false
    var syncHistoryLoaded = false
    @AppStorage("usagePeriod") private var periodRaw = Period.today.rawValue
    @Environment(\.panelTheme) private var theme

    private var period: Period { Period(rawValue: periodRaw) ?? .today }
    private var matchingRemoteUsage: JSON? {
        LocalUsage.remoteForSnapshot(remoteUsage, snapshot: snapshot, period: period)
    }
    private var matchingRestoredUsage: JSON? {
        LocalUsage.remoteForSnapshot(restoredUsage, snapshot: snapshot, period: period)
    }
    private var restoredTokens: Double {
        matchingRestoredUsage?["periods"][period.rawValue]["totals"]["total_tokens"].double ?? 0
    }
    private var hasRestoredUsage: Bool {
        restoredTokens > 0 || (matchingRestoredUsage?["periods"][period.rawValue]["images"]["count"].double ?? 0) > 0
    }

    private var remoteDevices: Int { Int(matchingRemoteUsage?["periods"][period.rawValue]["device_count"].double ?? 0) }
    private var scopeDetail: String {
        let local = hasRestoredUsage ? "本机（含恢复历史）" : "本机"
        if remoteDevices > 0 { return "\(local) + \(remoteDevices) 台云设备" }
        if hasRestoredUsage { return local }
        if !syncConfigured { return "已接入 1 台本机" }
        if !syncHistoryLoaded || (remoteUsage?.isNull == false && matchingRemoteUsage == nil) {
            return "云设备用量待同步"
        }
        return "本时段暂无云设备用量"
    }

    /// This machine and each synced device, for the selected period. Only the
    /// other devices come from the sync projection; this machine's share is
    /// the same local-only sum the tab had before the merge.
    private var deviceTotals: [DeviceTotal] {
        if matchingRemoteUsage == nil && !hasRestoredUsage { return [] }
        let window = matchingRemoteUsage?["periods"][period.rawValue] ?? .null
        var rows: [DeviceTotal] = []
        let local = LocalUsage.mergedAll(snapshot: snapshot, remote: nil, restored: matchingRestoredUsage, period: period)
        let localImages = LocalUsage.imageUsage(snapshot: snapshot, remote: nil, restored: matchingRestoredUsage, period: period)?.images ?? 0
        if local != nil || localImages > 0 {
            rows.append(DeviceTotal(id: "local", name: localDeviceName.isEmpty ? "本机" : localDeviceName, isLocal: true,
                                    tokens: local?["totals"]["total_tokens"].double,
                                    costs: local?["local_cost"].object.compactMapValues { $0.double } ?? [:],
                                    images: localImages))
        }
        let unit = window["cost"]["unit"].string
        for entry in window["by_device"].array {
            guard let id = entry["device"].string, id != "local" else { continue }
            let tokens = entry["total_tokens"].double
            let images = entry["images"].double ?? 0
            guard tokens != nil || images > 0 else { continue }
            let name = syncDevices.first { $0["device"].string == id }?["name"].string ?? ""
            var costs: [String: Double] = [:]
            if let unit, let amount = entry["amount"].double { costs[unit] = amount }
            rows.append(DeviceTotal(id: id, name: SyncConfigurationStore.label(name: name, device: id),
                                    isLocal: false, tokens: tokens, costs: costs, images: images))
        }
        return rows.sorted {
            if $0.tokens != $1.tokens { return ($0.tokens ?? -1) > ($1.tokens ?? -1) }
            if $0.images != $1.images { return $0.images > $1.images }
            return $0.id < $1.id
        }
    }

    var body: some View {
        let remote = matchingRemoteUsage
        let restored = matchingRestoredUsage
        let usage = LocalUsage.mergedAll(snapshot: snapshot, remote: remote, restored: restored, period: period)
        let images = LocalUsage.imageUsage(snapshot: snapshot, remote: remote, restored: restored, period: period)
        VStack(alignment: .leading, spacing: 10) {
            if YearSummaryRules.isAvailable() { YearSummaryEntryCard() }
            toolbar

            if let budget, budget.showsProgress {
                BudgetProgressRow(budget: budget)
            }

            if usage != nil || (images?.images ?? 0) > 0 {
                PeriodSummary(data: usage ?? .null, history: snapshot.history, snapshot: snapshot, now: now,
                              devices: deviceTotals, images: images)
            } else {
                Card {
                    Label(Catalog.reason(snapshot.history?.reason ?? "database_not_found"), systemImage: "tray")
                        .font(.system(size: 12)).themeForeground(.secondary)
                }
            }

            PeriodCompareCard()
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        scopeTitle
                        scopeSubtitle
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        scopeTitle
                        scopeSubtitle
                    }
                }
                Spacer(minLength: 0)
                Button {
                    ReportWindow.show(period: period)
                } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(theme.font(11, weight: .semibold))
                        .themeForeground()
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .background(Color.primary.opacity(0.055), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("分享用量报告")
                .help("生成用量报告与分享图")
            }
            PillTabs(items: Period.allCases, title: { $0 == .all ? "全部时间" : $0.label },
                     selection: Binding(get: { period }, set: { periodRaw = $0.rawValue }), small: true)
        }
    }

    private var scopeTitle: some View {
        Label("全部设备", systemImage: "icloud")
            .font(theme.font(11, weight: .semibold)).themeForeground()
    }

    private var scopeSubtitle: some View {
        Text(scopeDetail).font(theme.font(10)).themeForeground(.secondary)
    }
}

private struct Segment: Identifiable {
    let id: String
    let label: String
    let value: Double
    let color: Color
}

/// One machine's share of a period: this one, or a device it is synced with.
private struct DeviceTotal: Identifiable {
    let id: String
    let name: String
    let isLocal: Bool
    let tokens: Double?
    let costs: [String: Double]
    let images: Double
}

/// Measure wrapped card content at the actual column width, then give both
/// cards the taller height so their backgrounds and borders align.
private struct UsageHeadlineRow: Layout {
    private let spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let gap = spacing * CGFloat(subviews.count - 1)
        let columnCount = CGFloat(subviews.count)
        let width = if let proposed = proposal.width, proposed.isFinite {
            max(gap, proposed)
        } else {
            (subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0) * columnCount + gap
        }
        let column = ProposedViewSize(width: (width - gap) / columnCount, height: nil)
        let height = subviews.map { $0.sizeThatFits(column).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let gap = spacing * CGFloat(subviews.count - 1)
        let width = max(0, (bounds.width - gap) / CGFloat(subviews.count))
        for (index, view) in subviews.enumerated() {
            let x = bounds.minX + CGFloat(index) * (width + spacing)
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

private struct PeriodSummary: View {
    let data: JSON
    let history: Source?
    let snapshot: Snapshot
    let now: Date
    var devices: [DeviceTotal] = []
    var images: LocalUsage.ImageUsage? = nil
    @Environment(\.panelTheme) private var theme

    private var totals: JSON { data["totals"] }
    private var segments: [Segment] {
        [Segment(id: "in", label: "新输入", value: totals["fresh_input"].double ?? 0, color: theme.series(Color(red: 0.30, green: 0.56, blue: 0.98), index: 0)),
         Segment(id: "out", label: "输出（含推理）", value: (totals["output"].double ?? 0) + (totals["reasoning"].double ?? 0), color: theme.series(Color(red: 0.58, green: 0.40, blue: 0.97), index: 1)),
         Segment(id: "cr", label: "缓存读取", value: totals["cache_read"].double ?? 0, color: theme.series(Color(red: 0.22, green: 0.76, blue: 0.70), index: 2)),
         Segment(id: "cw", label: "缓存写入", value: totals["cache_write"].double ?? 0, color: theme.series(Color(red: 0.98, green: 0.64, blue: 0.24), index: 3)),
         Segment(id: "unknown", label: "未拆分", value: totals["unclassified"].double ?? 0, color: .gray)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !data.isNull { hero }
            imageCard
            if !data.isNull {
                composition
                byApp
            }
            byDevice
            if !data.isNull {
                topModels
                footnote
            }
        }
    }

    private var hero: some View {
        let total = totals["total_tokens"].double ?? 0
        let cost = headlineCost
        return UsageHeadlineRow {
            Card(tint: Color(red: 0.36, green: 0.52, blue: 1)) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TOKEN 总量").font(theme.font(11, weight: .semibold)).themeForeground(.secondary).kerning(0.35)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(Fmt.tokens(total)).font(theme.number(27)).monospacedDigit()
                            .themeForeground()
                            .lineLimit(1).minimumScaleFactor(0.55)
                            .contentTransition(.numericText())
                        if data["total_is_lower_bound"].bool == true {
                            Text("起").font(theme.font(11, weight: .semibold)).foregroundStyle(.orange)
                                .fixedSize()
                                .help("部分日志无法读取或窗口边界只有日汇总，显示已确认的用量")
                        }
                    }
                    Text("\(Fmt.grouped(totals["requests"].double ?? 0)) 次请求")
                        .font(theme.font(11, weight: .medium)).themeForeground(.tertiary)
                }
                .frame(minHeight: 78, maxHeight: .infinity, alignment: .leading)
            }
            Card(tint: Color(red: 0.15, green: 0.82, blue: 0.62)) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("估算费用").font(theme.font(11, weight: .semibold)).themeForeground(.secondary).kerning(0.35)
                    Text(cost.map { Fmt.amount($0.amount, unit: $0.unit) } ?? "—")
                        .font(theme.number(27)).monospacedDigit()
                        .themeForeground()
                        .lineLimit(1).minimumScaleFactor(0.55)
                        .contentTransition(.numericText())
                    Text(costComposition).font(theme.font(11, weight: .medium)).themeForeground(.tertiary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let note = unpricedNote {
                        Text(note).font(theme.font(11, weight: .medium)).foregroundStyle(.orange)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            .help("这些模型在本地价格表里没有匹配条目，未计入估算；可在「API 价格表（本机估算）…」里补充")
                    }
                }
                .frame(minHeight: 78, maxHeight: .infinity, alignment: .leading)
            }
            .help("按 API 价格估算，不是订阅账单")
        }
    }

    /// Codex built-in image_gen in the current period, on every device. Its
    /// API-equivalent estimate is deliberately separate from the token cost
    /// card above.
    @ViewBuilder private var imageCard: some View {
        if let use = images, use.images > 0 {
            let tint = theme.tint(Catalog.brand("codex").tint)
            let points = use.localDailyBuckets.compactMap { bucket -> (day: Date, images: Double)? in
                guard let day = Fmt.parseDay(bucket["date"].string), let count = bucket["images"].double, count > 0 else { return nil }
                return (day, count)
            }.sorted { $0.day < $1.day }.suffix(30)
            Card(tint: Catalog.brand("codex").tint) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text("生图").font(theme.font(11, weight: .semibold)).themeForeground(.secondary).kerning(0.35)
                        Spacer(minLength: 4)
                        Text("Codex 内置 image_gen").font(theme.font(10)).themeForeground(.tertiary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Fmt.grouped(use.images) + " 张").font(theme.number(27)).monospacedDigit()
                            .themeForeground()
                            .contentTransition(.numericText())
                        if !use.costs.isEmpty {
                            Text("约 " + Fmt.moneyLabel(use.costs))
                                .font(theme.font(11, weight: .semibold)).foregroundStyle(tint).monospacedDigit()
                        }
                    }
                    Text("Codex 内置 image_gen · " + use.estimateBasis
                         + (use.remoteImages > 0 ? " · 含其他设备 \(Fmt.grouped(use.remoteImages)) 张" : "")
                         + " · 不计入上方 Token 费用")
                        .font(theme.font(11)).themeForeground(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    if use.localStatus == "partial" {
                        Text(Catalog.reason(use.localReason))
                            .font(.system(size: 10)).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if points.count >= 2 {
                        Chart {
                            ForEach(points, id: \.day) { p in
                                BarMark(x: .value("日期", p.day), y: .value("张数", p.images), width: .fixed(8))
                                    .foregroundStyle(tint.gradient)
                                    .cornerRadius(2)
                            }
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis(.hidden)
                        .frame(height: 40)
                        .themeGlow(tint.opacity(0.4), radius: 3, theme: theme)
                    }
                }
            }
        }
    }

    /// Convert each source to CNY before adding. Unknown prices stay unknown.
    private var headlineCost: (amount: Double, unit: String)? {
        let amounts = data["local_cost"].object.compactMapValues { $0.double }
        let total = Fmt.moneyTotal(amounts)
        return total > 0 ? (total, "CNY") : nil
    }

    /// Where the estimate comes from, per source and per currency. Zero
    /// parts stay off the line ("价格表 $0" reads like a bug, not a total).
    private var costComposition: String {
        var parts: [String] = []
        for (unit, value) in data["local_cost"].object.sorted(by: { $0.key < $1.key }) {
            let amount = value.double ?? 0
            if amount > 0 { parts.append("价格表 " + Fmt.amount(amount, unit: unit)) }
        }
        return (parts.isEmpty ? "API 等价估算" : parts.joined(separator: " · ")) + " · " + Fmt.currencyNote
    }

    /// Models the price table could not cost, so the number is a lower bound.
    private var unpricedNote: String? {
        let names = data["unpriced_models"].array.compactMap { $0.string }
        guard !names.isEmpty else { return nil }
        return "未计价模型：" + names.prefix(4).joined(separator: "、")
            + (names.count > 4 ? " 等 \(names.count) 个" : "")
    }

    /// Donut of input / output / cache, cache hit rate in the middle.
    private var composition: some View {
        let parts = segments.filter { $0.value > 0 }
        return Card {
            SectionTitle(text: "构成", trailing: "输入 / 输出 / 缓存")
            HStack(spacing: 18) {
                ZStack {
                    Chart(parts) { s in
                        SectorMark(angle: .value("Token", s.value), innerRadius: .ratio(0.70), angularInset: 1.2)
                            .cornerRadius(2.5)
                            .foregroundStyle(s.color.gradient)
                    }
                    .frame(width: 100, height: 100)
                    .themeGlow(segments[2].color.opacity(0.24), radius: 5, theme: theme)
                    VStack(spacing: 1) {
                        Text(totals["cache_hit_rate"].double.map { Fmt.percent(($0 * 1000).rounded() / 10) } ?? "—")
                            .font(theme.number(17)).monospacedDigit().themeForeground()
                        Text("缓存命中").font(theme.font(9, weight: .medium)).themeForeground(.tertiary)
                    }
                }
                .frame(width: 104, height: 104)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(segments) { s in
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 2).fill(s.color.gradient).frame(width: 8, height: 8)
                            Text(s.label).font(theme.font(11, weight: .medium)).themeForeground(.secondary)
                            Spacer(minLength: 8)
                            Text(Fmt.tokens(s.value))
                                .font(.system(size: 12, weight: .semibold, design: theme.numberDesign))
                                .monospacedDigit().themeForeground()
                                .lineLimit(1).minimumScaleFactor(0.75).frame(width: 64, alignment: .trailing)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private struct AppTotal: Identifiable {
        let id: String
        var tokens: Double
        var requests: Double
        var costs: [String: Double]
    }

    private var appTotals: [AppTotal] {
        var map: [String: AppTotal] = [:]
        for g in data["groups"].array {
            let app = Catalog.applicationID(g["app"].string ?? "其他")
            var t = map[app] ?? AppTotal(id: app, tokens: 0, requests: 0, costs: [:])
            t.tokens += g["total_tokens"].double ?? 0
            t.requests += g["requests"].double ?? 0
            for (unit, amount) in groupCost(g) { t.costs[unit, default: 0] += amount }
            map[app] = t
        }
        return map.values.sorted { $0.tokens > $1.tokens }
    }

    @ViewBuilder private var byApp: some View {
        let apps = appTotals
        if !apps.isEmpty {
            let top = apps.first?.tokens ?? 1
            Card {
                SectionTitle(text: "按应用", trailing: "\(apps.count) 个来源")
                ForEach(apps) { a in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            let provider = a.id
                            if let icon = AppLauncher.icon(for: provider, in: snapshot) {
                                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                            } else {
                                Circle().fill(theme.tint(Catalog.appTint(a.id))).frame(width: 7, height: 7)
                            }
                            Text(Catalog.appLabel(a.id)).font(theme.font(12, weight: .medium)).themeForeground().lineLimit(1)
                            OpenAppButton(sourceID: provider, snapshot: snapshot, compact: true)
                            Spacer(minLength: 4)
                            Text(Fmt.tokens(a.tokens))
                                .font(.system(size: 12, weight: .semibold, design: theme.numberDesign))
                                .monospacedDigit().themeForeground().lineLimit(1).minimumScaleFactor(0.75).frame(width: 64, alignment: .trailing)
                            Text(costLabel(a.costs)).font(theme.font(11, weight: .medium)).themeForeground(.secondary).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.75).frame(width: 56, alignment: .trailing)
                        }
                        Meter(fraction: a.tokens / max(top, 1), tint: theme.tint(Catalog.appTint(a.id)), height: 5)
                    }
                }
            }
        }
    }

    /// What each machine spent in this period. Only shown once another device
    /// actually shares the period with this one.
    @ViewBuilder private var byDevice: some View {
        if devices.count > 1 {
            let top = devices.first?.tokens ?? 1
            let local = Color(red: 0.36, green: 0.52, blue: 1)
            let other = Color(red: 0.15, green: 0.82, blue: 0.62)
            Card {
                SectionTitle(text: "按设备", trailing: "\(devices.count) 台")
                ForEach(devices) { d in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "display")
                                .font(.system(size: 11, weight: .medium))
                                .themeForeground(.secondary)
                            Text(d.name).font(theme.font(12, weight: .medium)).themeForeground().lineLimit(1)
                            if d.isLocal {
                                Text("本机")
                                    .font(theme.font(9, weight: .semibold))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                            }
                            Spacer(minLength: 4)
                            if let tokens = d.tokens {
                                Text(costLabel(d.costs)).font(theme.font(11, weight: .medium)).themeForeground(.secondary).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.75).frame(width: 56, alignment: .trailing)
                                Text(Fmt.tokens(tokens))
                                    .font(.system(size: 12, weight: .semibold, design: theme.numberDesign))
                                    .monospacedDigit().themeForeground().lineLimit(1).minimumScaleFactor(0.75).frame(width: 64, alignment: .trailing)
                            }
                        }
                        if d.images > 0 {
                            Text("生图 \(Fmt.grouped(d.images)) 张")
                                .font(theme.font(10)).themeForeground(.secondary)
                        }
                        if let tokens = d.tokens {
                            Meter(fraction: tokens / max(top, 1), tint: theme.tint(d.isLocal ? local : other), height: 5)
                        }
                    }
                }
            }
        }
    }

    private struct ModelRow: Identifiable {
        let id: String
        var label: String
        var app: String
        var tokens: Double
        var costs: [String: Double]
    }

    /// Model ranking inside one app: the same model spelled differently
    /// ("glm-5.3-flash" vs "glm-5-3-flash") is one row.
    private var modelRows: [ModelRow] {
        var map: [String: ModelRow] = [:]
        for g in data["groups"].array {
            let raw = g["model"].string ?? "未知模型"
            let app = Catalog.applicationID(g["app"].string ?? "")
            let key = app + "\u{1}" + Catalog.modelKey(raw)
            var row = map[key] ?? ModelRow(id: key, label: Catalog.modelLabel(raw), app: app, tokens: 0, costs: [:])
            row.tokens += g["total_tokens"].double ?? 0
            for (unit, amount) in groupCost(g) { row.costs[unit, default: 0] += amount }
            map[key] = row
        }
        return map.values.sorted { $0.tokens > $1.tokens }
    }

    /// What one token group costs: the price table's per-model estimate.
    private func groupCost(_ g: JSON) -> [String: Double] {
        LocalUsage.groupCost(g, data: data)
    }

    private func costLabel(_ costs: [String: Double]) -> String {
        guard !costs.isEmpty else { return "—" }
        return Fmt.moneyLabel(costs)
    }

    @ViewBuilder private var topModels: some View {
        let groups = Array(modelRows.prefix(5))
        if !groups.isEmpty {
            Card {
                SectionTitle(text: "模型排行", trailing: "Top \(groups.count)")
                ForEach(groups) { g in
                    HStack(spacing: 6) {
                        Text(g.label).font(theme.font(12, weight: .medium)).themeForeground()
                            .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        Text(Catalog.appLabel(g.app))
                            .font(theme.font(9, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .foregroundStyle(theme.tint(Catalog.appTint(g.app)))
                            .background(Capsule().fill(theme.tint(Catalog.appTint(g.app)).opacity(theme == .minimal ? 0.07 : 0.12)))
                        Spacer(minLength: 4)
                        Text(costLabel(g.costs)).font(theme.font(11, weight: .medium)).themeForeground(.secondary)
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(width: 56, alignment: .trailing)
                        Text(Fmt.tokens(g.tokens))
                            .font(.system(size: 12, weight: .semibold, design: theme.numberDesign))
                            .monospacedDigit().themeForeground().lineLimit(1).minimumScaleFactor(0.75).frame(width: 62, alignment: .trailing)
                    }
                    .frame(minHeight: 21)
                }
            }
        }
    }

    /// Which local ledgers were summed in, for the footnote.
    private var sourceNote: String {
        if (data["remote_devices"].double ?? 0) > 0 {
            return "数据来自本机记录与其他设备同步"
        }
        let names = data["includes_local"].array.compactMap { $0.string }.map { Catalog.brand($0).name }
        guard !names.isEmpty else { return "数据来自本机记录" }
        return "数据来自 " + names.joined(separator: "、") + " 本机记录"
    }

    private var footnote: some View {
        var parts = [sourceNote]
        if let n = data["remote_devices"].double, n > 0 {
            parts.append("含 \(Int(n)) 台其他设备，费用按价格表谷时基价估算")
        }
        if let imported = history?.lastImport { parts.append("最近导入 " + Fmt.ago(imported, now: now)) }
        if data["period_status"].string == "partial" { parts.append("滚动窗口起始日仅有日汇总，该日历史未计入") }
        if let n = totals["unclassified"].double, n > 0 { parts.append(Fmt.tokens(n) + " Token 缺少分项，已计入总量，费用待定") }
        let partial = data["partial_sources"].array.compactMap(\.string)
        if !partial.isEmpty { parts.append("部分采集 " + partial.joined(separator: "、")) }
        return Text(parts.joined(separator: " · "))
            .font(.system(size: 10)).themeForeground(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 2)
    }
}


/// Keeps one snapshot's four period projections. Account cards, the usage tab
/// and reports share these values; the 20-second countdown clock must not
/// recompute every local ledger group. A new snapshot replaces the whole cache
/// so old aggregate trees are released instead of accumulating between polls.
final class LocalUsageMergedCache {
    private let lock = NSLock()
    private var identity: UUID?
    private var values: [Period: JSON?] = [:]
    private(set) var computations = 0

    func value(for snapshot: Snapshot, period: Period, compute: () -> JSON?) -> JSON? {
        lock.lock()
        if identity == snapshot.identity, let cached = values[period] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let computed = compute()

        lock.lock()
        if identity != snapshot.identity {
            identity = snapshot.identity
            values.removeAll()
        }
        values[period] = computed
        computations += 1
        lock.unlock()
        return computed
    }
}

/// One local-usage view summing every local token ledger: the imported history
/// plus the direct readers (Kimi Code, ZCode, OpenCode, WorkBuddy, and the
/// Codex / Claude Code / Gemini / MiniMax Code session logs). Each ledger
/// records its own clients, so the sum has no double counting.
enum LocalUsage {
    static func restoredLegacyWindow(snapshot: Snapshot, period: Period) -> Bool {
        snapshot.raw["restored_from_disk"].bool == true && snapshot.raw["usage_period_basis"].string != "calendar_days"
            && (period == .week || period == .month)
    }

    static func remoteForSnapshot(_ remote: JSON?, snapshot: Snapshot, period: Period) -> JSON? {
        if period == .all { return remote }
        guard !restoredLegacyWindow(snapshot: snapshot, period: period) else { return nil }
        return remoteProjectionMatchesSnapshotDay(remote, snapshot: snapshot) ? remote : nil
    }

    static func remoteProjectionMatchesSnapshotDay(_ remote: JSON?, snapshot: Snapshot) -> Bool {
        if let through = Fmt.parseDay(remote?["through_day"].string), let collected = snapshot.collectedAt,
           !Fmt.calendar.isDate(collected, inSameDayAs: through) {
            return false
        }
        return true
    }

    private static let mergedCache = LocalUsageMergedCache()

    struct ImageUsage {
        let images: Double
        let remoteImages: Double
        let restoredImages: Double
        let calls: Double?
        let costs: [String: Double]
        let localQuality: String
        let localStatus: String?
        let localReason: String?
        let localDailyBuckets: [JSON]

        var partial: Bool { localStatus.map { $0 != "available" } ?? false }
        var estimateBasis: String {
            if restoredImages > 0 { return "含恢复历史；按各设备的可用记录估算" }
            return remoteImages > 0 ? "按各设备的可用记录估算" : "\(localQuality) 档估算"
        }
    }

    static func imageUsage(snapshot: Snapshot, remote: JSON?, restored: JSON? = nil, period: Period) -> ImageUsage? {
        let metric = snapshot.sources.first { $0.id == "codex" }?.metric("image_generation")
        let value = metric?.value ?? .null
        let localImages = value["periods"][period.rawValue]
        let syncedImages = remote?["periods"][period.rawValue]["images"] ?? .null
        let restoredImages = restored?["periods"][period.rawValue]["images"] ?? .null
        let localCount = localImages["images"].double ?? 0
        let remoteCount = syncedImages["count"].double ?? 0
        let restoredCount = restoredImages["count"].double ?? 0
        guard !localImages.isNull || remoteCount > 0 || restoredCount > 0 else { return nil }

        var costs: [String: Double] = [:]
        if localCount > 0 || (remoteCount == 0 && restoredCount == 0),
           let unit = value["currency"].string, let amount = localImages["estimated_cost"].double {
            costs[unit] = amount
        }
        for projection in [syncedImages, restoredImages] {
            let cost = projection["cost"]
            if let unit = cost["unit"].string, let amount = cost["amount"].double {
                costs[unit, default: 0] += amount
            }
        }
        // Synced daily groups carry image counts and estimates, but no call counts.
        let calls = remoteCount == 0 && restoredCount == 0 && value["call_counts_available"].bool == true ? localImages["calls"].double : nil
        return ImageUsage(images: localCount + remoteCount + restoredCount,
                          remoteImages: remoteCount, restoredImages: restoredCount, calls: calls, costs: costs,
                          localQuality: value["quality_assumption"].string ?? "high", localStatus: metric?.status,
                          localReason: metric?.reason, localDailyBuckets: localCount > 0 ? value["daily_buckets"].array : [])
    }

    /// Per-app totals from the same merged chain the usage tab renders, so an
    /// account card's token rows can never disagree with the tab. Keys are the
    /// group app names; callers map provider ids ("minimax_code" → "mcode").
    static func appTotals(_ snapshot: Snapshot, restored: JSON? = nil, period: Period) -> [String: (tokens: Double, requests: Double)] {
        if !snapshot.applicationUsage.isNull {
            var map: [String: (tokens: Double, requests: Double)] = snapshot.applicationUsage.object.compactMapValues { periods in
                let row = periods[period.rawValue]
                guard let tokens = row["total_tokens"].double, let requests = row["requests"].double else { return nil }
                return (tokens, requests)
            }
            guard restored != nil else { return map }
            let aligned = LocalUsage.remoteForSnapshot(restored, snapshot: snapshot, period: period)
            let extra = mergedAll(snapshot: Snapshot(.object([String: JSON]())), remote: nil, restored: aligned, period: period)
            for g in extra?["groups"].array ?? [] {
                let app = Catalog.applicationID(g["app"].string ?? "其他")
                map[app, default: (0, 0)].tokens += g["total_tokens"].double ?? 0
                map[app, default: (0, 0)].requests += g["requests"].double ?? 0
            }
            return map
        }
        let aligned = LocalUsage.remoteForSnapshot(restored, snapshot: snapshot, period: period)
        guard let data = mergedAll(snapshot: snapshot, remote: nil, restored: aligned, period: period) else { return [:] }
        var map: [String: (tokens: Double, requests: Double)] = [:]
        for g in data["groups"].array {
            let app = Catalog.applicationID(g["app"].string ?? "其他")
            map[app, default: (0, 0)].tokens += g["total_tokens"].double ?? 0
            map[app, default: (0, 0)].requests += g["requests"].double ?? 0
        }
        return map
    }

    static func groupCost(_ group: JSON, data: JSON) -> [String: Double] {
        let entry = data["cost_index"][group["source"].string ?? ""]
        let model = group["model"].string ?? ""
        let app = group["app"].string ?? ""
        // Older snapshots only priced per source/model. If several apps
        // share a model, that legacy amount cannot be assigned to one app.
        guard let unit = entry["unit"].string else { return [:] }
        if let amount = entry["app_models"][app][model].double { return [unit: amount] }
        guard entry["app_models"].isNull,
              let amount = entry["models"][model].double,
              data["groups"].array.filter({ $0["source"].string == group["source"].string && $0["model"].string == model }).count == 1
        else { return [:] }
        return [unit: amount]
    }

    /// DeepSeek-only peak / off-peak split (tokens and price-table amounts)
    /// from the merged chain: other models do not follow DeepSeek's pricing.
    struct DeepSeekPeak {
        let totalTokens: Double
        let peakTokens: Double
        let offpeakTokens: Double
        let peakCosts: [String: Double]
        let offpeakCosts: [String: Double]
        let unsplitSources: [String]
        let window: JSON
    }

    static func deepseekPeak(snapshot: Snapshot, period: Period) -> DeepSeekPeak? {
        guard let data = merged(snapshot: snapshot, period: period) else { return nil }
        return deepseekPeak(data: data)
    }

    static func deepseekPeak(data: JSON) -> DeepSeekPeak {
        var totalTokens = 0.0
        var peakTokens = 0.0
        var offpeakTokens = 0.0
        var unsplitSources: [String] = []
        for g in data["groups"].array {
            guard Catalog.modelKey(g["model"].string ?? "").contains("deepseek") else { continue }
            totalTokens += g["total_tokens"].double ?? 0
            if !g["peak"].isNull, !g["offpeak"].isNull {
                peakTokens += g["peak"]["total_tokens"].double ?? 0
                offpeakTokens += g["offpeak"]["total_tokens"].double ?? 0
            }
            if g["peak"].isNull || (g["unsplit"]["total_tokens"].double ?? 0) > 0 {
                // Ledgers without request timestamps are priced at the off-peak rate.
                let name = Catalog.brand(g["source"].string ?? "").name
                if !unsplitSources.contains(name) { unsplitSources.append(name) }
            }
        }
        func dsCosts(_ key: String) -> [String: Double] {
            var costs: [String: Double] = [:]
            for (unit, models) in data[key].object {
                for (model, amount) in models.object where Catalog.modelKey(model).contains("deepseek") {
                    costs[unit, default: 0] += amount.double ?? 0
                }
            }
            return costs
        }
        return DeepSeekPeak(totalTokens: totalTokens,
                            peakTokens: peakTokens, offpeakTokens: offpeakTokens,
                            peakCosts: dsCosts("local_peak_cost_models"),
                            offpeakCosts: dsCosts("local_offpeak_cost_models"),
                            unsplitSources: unsplitSources,
                            window: data["peak_window"])
    }

    static func merged(snapshot: Snapshot, period: Period) -> JSON? {
        mergedCache.value(for: snapshot, period: period) {
            computeMerged(snapshot: snapshot, period: period)
        }
    }

    static func mergedAll(snapshot: Snapshot, remote: JSON?, period: Period) -> JSON? {
        mergedAll(snapshot: snapshot, remote: remote, restored: nil, period: period)
    }

    /// Live local rows plus the archive delta and other devices. Each
    /// projection is additive by construction, so no row is counted twice.
    static func mergedAll(snapshot: Snapshot, remote: JSON?, restored: JSON?, period: Period) -> JSON? {
        var out = addingProjection(merged(snapshot: snapshot, period: period),
                                   window: restored?["periods"][period.rawValue] ?? .null,
                                   source: "restored", remote: false)
        out = addingProjection(out, window: remote?["periods"][period.rawValue] ?? .null,
                               source: "sync", remote: true)
        return out
    }

    private static func addingProjection(_ local: JSON?, window: JSON, source: String, remote: Bool) -> JSON? {
        let tokens = window["totals"]["total_tokens"].double ?? 0
        let requests = window["totals"]["requests"].double ?? 0
        guard tokens > 0 || requests > 0 else { return local }

        var out = local?.object ?? [:]
        var totals = out["totals"]?.object ?? [:]
        for key in ["requests", "reasoning", "unclassified", "fresh_input", "output",
                    "cache_read", "cache_write", "total_tokens", "peak_tokens", "offpeak_tokens"] {
            totals[key] = .number((totals[key]?.double ?? 0) + (window["totals"][key].double ?? 0))
        }
        let freshInput: Double = totals["fresh_input"]?.double ?? 0
        let cacheRead: Double = totals["cache_read"]?.double ?? 0
        let cacheWrite: Double = totals["cache_write"]?.double ?? 0
        let denominator: Double = freshInput + cacheRead + cacheWrite
        totals["cache_hit_rate"] = denominator > 0 ? JSON.number(cacheRead / denominator) : JSON.null
        out["totals"] = .object(totals)

        var groups = out["groups"]?.array ?? []
        for group in window["groups"].array {
            var value = group.object
            value["source"] = .string(source)
            groups.append(.object(value))
        }
        out["groups"] = .array(groups)

        let cost = window["cost"]
        if !cost.isNull, let unit = cost["unit"].string,
           let amount = cost["amount"].double, amount > 0 {
            var localCost = out["local_cost"]?.object ?? [:]
            localCost[unit] = .number((localCost[unit]?.double ?? 0) + amount)
            out["local_cost"] = .object(localCost)
            var index = out["cost_index"]?.object ?? [:]
            index[source] = .object(["unit": .string(unit),
                                     "models": cost["models"],
                                     "app_models": cost["app_models"]])
            out["cost_index"] = .object(index)

            var offpeakCosts = out["local_offpeak_cost_models"]?.object ?? [:]
            var models = offpeakCosts[unit]?.object ?? [:]
            for (model, value) in cost["models"].object {
                guard let amount = value.double else { continue }
                models[model] = .number((models[model]?.double ?? 0) + amount)
            }
            offpeakCosts[unit] = .object(models)
            out["local_offpeak_cost_models"] = .object(offpeakCosts)
        }

        var unpriced = out["unpriced_models"]?.array.compactMap(\.string) ?? []
        let unmatched = window["unmatched_models"].isNull ? cost["unmatched_models"] : window["unmatched_models"]
        for model in unmatched.array.compactMap(\.string) {
            if !unpriced.contains(model) { unpriced.append(model) }
        }
        out["unpriced_models"] = .array(unpriced.prefix(8).map { .string($0) })
        if remote {
            out["remote_devices"] = .number(window["device_count"].double ?? 0)
            out["remote_tokens"] = .number(tokens)
            out["remote_requests"] = .number(requests)
        } else {
            out["restored_tokens"] = .number(tokens)
            out["restored_requests"] = .number(requests)
        }
        return .object(out)
    }

    private static func computeMerged(snapshot: Snapshot, period: Period) -> JSON? {
        var totals: [String: JSON] = ["requests": .number(0), "reasoning": .number(0), "unclassified": .number(0), "fresh_input": .number(0), "output": .number(0),
                                      "cache_read": .number(0), "cache_write": .number(0), "total_tokens": .number(0)]
        var groups: [JSON] = []
        var included: [String] = []
        var periodStatus: JSON = .null
        var partialSources: [String] = []
        for source in snapshot.sources {
            guard let value = source.metric("tokens")?.value["periods"][period.rawValue], !value.isNull else { continue }
            if source.id.hasPrefix("codexbar:") { continue }
            if source.metrics["tokens"]?.status == "partial" { partialSources.append(source.displayName) }
            if value["period_status"].string == "partial" {
                periodStatus = value["period_status"]
            }
            let t = value["totals"]
            for key in totals.keys {
                totals[key] = .number((totals[key]?.double ?? 0) + (t[key].double ?? 0))
            }
            // Each group keeps the source it came from, so the price table can
            // price it per model.
            for g in value["groups"].array {
                var o = g.object
                o["source"] = .string(source.id)
                groups.append(.object(o))
            }
            included.append(source.baseID)
        }
        guard !included.isEmpty else { return nil }
        var localCosts: [String: Double] = [:]
        var localPeakModels: [String: [String: Double]] = [:]
        var localOffpeakModels: [String: [String: Double]] = [:]
        var costIndex: [String: JSON] = [:]
        for source in snapshot.sources {
            guard let cost = source.metric("cost")?.value, cost["basis"].string == "local_price_table" else { continue }
            let window = cost["periods"][period.rawValue]
            if let unit = cost["unit"].string, let amount = window["amount"].double {
                localCosts[unit, default: 0] += amount
            }
            if let unit = cost["unit"].string {
                for (model, amount) in window["peak_models"].object {
                    guard let value = amount.double else { continue }
                    localPeakModels[unit, default: [:]][model, default: 0] += value
                }
                for (model, amount) in window["offpeak_models"].object {
                    guard let value = amount.double else { continue }
                    localOffpeakModels[unit, default: [:]][model, default: 0] += value
                }
            }
            let models = window["models"].object
            if !models.isEmpty {
                costIndex[source.id] = .object(["unit": cost["unit"], "models": .object(models), "app_models": window["app_models"]])
            }

        }
        // Name the unpriced models by how much they actually consumed.
        var unpriced: [String: Double] = [:]
        for g in groups {
            guard let source = g["source"].string, let model = g["model"].string,
                  costIndex[source]?["models"][model].double == nil, (g["total_tokens"].double ?? 0) > 0 else { continue }
            unpriced[Catalog.modelLabel(model), default: 0] += g["total_tokens"].double ?? 0
        }
        // Peak / off-peak split. Tokens come from the merged groups (each
        // ledger's own peak objects); a ledger with per-model groups but no
        // request-time split was estimated entirely at the off-peak price.
        var peakTokens = 0.0
        var offpeakTokens = 0.0
        for g in groups {
            peakTokens += g["peak"]["total_tokens"].double ?? 0
            offpeakTokens += g["offpeak"]["total_tokens"].double ?? 0
        }
        var peakUnsplit: [String] = []
        var peakWindow: JSON = .null
        for source in snapshot.sources {
            guard let value = source.metric("tokens")?.value["periods"][period.rawValue], !value.isNull else { continue }
            let sourceGroups = value["groups"].array
            if !sourceGroups.isEmpty, sourceGroups.contains(where: { $0["peak"].isNull || ($0["unsplit"]["total_tokens"].double ?? 0) > 0 }),
               source.metric("cost")?.value["basis"].string == "local_price_table",
               !peakUnsplit.contains(source.id) {
                peakUnsplit.append(source.id)
            }
            if peakWindow.isNull, let w = source.metric("cost")?.value["peak_window"], !w.isNull {
                peakWindow = w
            }
        }
        let fresh = totals["fresh_input"]?.double ?? 0
        let read = totals["cache_read"]?.double ?? 0
        let write = totals["cache_write"]?.double ?? 0
        totals["cache_hit_rate"] = fresh + read + write > 0 ? .number(read / (fresh + read + write)) : .null
        totals["peak_tokens"] = .number(peakTokens)
        totals["offpeak_tokens"] = .number(offpeakTokens)
        var out: [String: JSON] = ["totals": .object(totals), "groups": .array(groups),
                                   "includes_local": .array(included.map { .string($0) })]
        out["total_is_lower_bound"] = .bool(!partialSources.isEmpty || periodStatus.string == "partial")
        out["partial_sources"] = .array(partialSources.map(JSON.string))
        out["local_cost"] = .object(localCosts.mapValues { .number($0) })
        out["local_peak_cost_models"] = .object(localPeakModels.mapValues { models in .object(models.mapValues { .number($0) }) })
        out["local_offpeak_cost_models"] = .object(localOffpeakModels.mapValues { models in .object(models.mapValues { .number($0) }) })
        out["peak_unsplit"] = .array(peakUnsplit.map { .string($0) })
        out["peak_window"] = peakWindow.isNull
            ? .object(["timezone": .string("Asia/Shanghai"),
                       "weekdays": .array([1, 2, 3, 4, 5].map { .number(Double($0)) }),
                       "intervals": .array([["09:00", "12:00"], ["14:00", "18:00"]].map { pair in
                           .array(pair.map { .string($0) })
                       }),
                       "weekend_offpeak": .bool(true),
                       "note": .string("工作日 09:00–12:00、14:00–18:00 峰时；其余与周末全天谷时")])
            : peakWindow
        out["cost_index"] = .object(costIndex)
        out["unpriced_models"] = .array(unpriced.sorted { $0.value > $1.value }.prefix(8).map { .string($0.key) })
        if !periodStatus.isNull {
            out["period_status"] = periodStatus
        }
        return .object(out)
    }
}
