import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 用量报告窗口：左侧分享卡实时预览，右侧明细，底部复制 / 保存 PNG。
struct ReportView: View {
    @Environment(UsageStore.self) private var store
    /// 窗口皮肤跟随面板主题；这里直接读 store，避免环境值在自身 modifier 之外解析不到。
    private var theme: PanelTheme { store.theme }
    /// 与「消耗」页共用同一个时间段筛选。
    @AppStorage("usagePeriod") private var periodRaw = Period.today.rawValue

    @AppStorage("reportStyle") private var style: PanelTheme = .aurora
    @State private var toast: String?
    @State private var options = ShareOptions.restored()
    @State private var data: ReportData?
    /// 分享卡自然高度（未缩放），由预览自身量出；不建宿主视图，避免布局期重入。
    @State private var cardHeight: CGFloat = 0
    /// 桌宠照片（裁边后），options.pet 打开时抓一次进预览；导出时再抓新的。
    @State private var petPhoto: NSImage?

    private var period: Period { Period(rawValue: periodRaw) ?? .today }
    private var remoteUsage: JSON? { store.syncHistory?["usage"] }
    private var restoredUsage: JSON? { store.syncHistory?["restored_usage"] }
    private var syncHistoryPending: Bool { store.isSyncConfigured && store.syncHistory == nil }
    /// Raw history has dated rows of its own and does not depend on the selected window's cutoff.
    private var historyExportIssue: ReportData.CoverageIssue? {
        if store.snapshot == nil { return .awaitingLocal }
        return syncHistoryPending ? .awaitingHistory : nil
    }
    private var reportIssue: ReportData.CoverageIssue? { historyExportIssue ?? data?.coverageIssue }

    /// 桌宠开着（悬浮窗或面板舞台）才有照片可拍。
    private var petAvailable: Bool {
        (PetPrefs.shared.enabled && PetController.shared.isActive) || PetStageHost.shared.ready
    }

    private func capturePet(_ completion: @escaping (NSImage?) -> Void) {
        let finish: (NSImage?) -> Void = { image in completion(image.flatMap { PetThumbnails.trimmed($0) ?? $0 }) }
        if PetController.shared.isActive { PetController.shared.capturePhoto(finish, effects: false) }
        else if PetStageHost.shared.ready { PetStageHost.shared.capture(finish, effects: false) }
        else { completion(nil) }
    }

    private func refreshPetPhoto() {
        guard options.pet, petAvailable else { petPhoto = nil; return }
        capturePet { image in petPhoto = image }
    }

    private func rebuildReport() {
        let snapshot = store.snapshot ?? ((remoteUsage?.isNull == false || restoredUsage?.isNull == false) ? Snapshot(.object([:])) : nil)
        data = snapshot.flatMap {
            ReportData.build(snapshot: $0, remote: remoteUsage, restored: restoredUsage, period: period,
                             localPending: store.snapshot == nil, syncHistoryPending: syncHistoryPending, now: Date())
        }
    }

    private func loadComparisons(force: Bool = false) {
        Task {
            async let week: Void = store.loadReport(kind: "week", scope: .allDevices, force: force)
            async let month: Void = store.loadReport(kind: "month", scope: .allDevices, force: force)
            _ = await (week, month)
        }
    }

    private static let fileDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = Fmt.zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    var body: some View {
        // 一次 body 只聚合一次：明细与预览共用同一份 ReportData。
        let report = data
        VStack(spacing: 12) {
            header
            if store.snapshot == nil && report == nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(store.phase == .starting ? "正在启动本机后端…" : "正在读取用量…")
                        .font(.system(size: 12)).themeForeground(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    previewPane(report)
                    detailPane(report)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                actionBar(report)
            }
        }
        .padding(16)
        .frame(minWidth: 820, minHeight: 640)
        .themedRoot(store.theme)
        .onChange(of: store.snapshot?.identity, initial: true) {
            rebuildReport()
            if store.snapshot != nil || data != nil { loadComparisons(force: true) }
        }
        .onChange(of: periodRaw) {
            rebuildReport()
        }
        .onChange(of: remoteUsage) {
            rebuildReport()
            loadComparisons(force: true)
        }
        .onChange(of: syncHistoryPending) { rebuildReport() }
        .onChange(of: options) { options.save() }
        .onChange(of: options.pet, initial: true) { refreshPetPhoto() }
        .onChange(of: petAvailable) { refreshPetPhoto() }
        .onChange(of: PetPrefs.shared.packID) { refreshPetPhoto() }
    }

    // MARK: 顶部控制

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("用量报告与分享").font(.system(size: 16, weight: .semibold))
                Text((data?.scopeLabel ?? "用量汇总") + " · 金额统一人民币")
                    .font(.system(size: 11)).themeForeground(.tertiary)
                Spacer()
                PillTabs(items: Period.allCases, title: { $0.label },
                         selection: Binding(get: { period }, set: { periodRaw = $0.rawValue }), small: true)
                    .frame(width: 260)
            }
            HStack(spacing: 14) {
                PillTabs(items: ShareMode.allCases, title: { $0.label },
                         selection: Binding(get: { options.mode }, set: {
                             let qr = options.qrCode
                             options = $0 == .compact ? .compact : .review
                             options.qrCode = qr
                         }), small: true).frame(width: 240)
                Text("切换模式会恢复推荐内容，可继续自定义")
                    .font(.system(size: 10)).themeForeground(.tertiary)
                Spacer()
            }
            HStack(spacing: 12) {
                Toggle("费用", isOn: $options.costs)
                Toggle("缓存与构成", isOn: $options.efficiency)
                Toggle("应用", isOn: $options.apps)
                Toggle("模型", isOn: $options.models)
                Toggle("DeepSeek 峰谷", isOn: $options.peak)
                Toggle("Codex 生图", isOn: $options.images)
                Toggle("项目二维码", isOn: $options.qrCode)
                Toggle("带上桌宠", isOn: $options.pet)
                    .disabled(!petAvailable)
                    .help(petAvailable ? "把当前桌宠形象拍进分享卡页脚" : "先在桌面上显示桌宠，或打开面板的「桌宠」页")
            }.toggleStyle(.checkbox).font(.system(size: 11))
            HStack(alignment: .bottom, spacing: 14) {
                control("分享卡风格") {
                    // 用应用自己的分段控件（纯 SwiftUI 手势），避免窗口里
                    // AppKit 桥接的 SegmentedControl 点击失效。
                    PillTabs(items: PanelTheme.allCases, title: { $0.label },
                             selection: $style, small: true)
                        .frame(width: 300)
                }
                Spacer()
                Text("竖版 · PNG 2× 输出")
                    .font(.system(size: 10)).themeForeground(.tertiary)
            }
        }
    }

    private func control<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10)).themeForeground(.tertiary)
            content()
        }
    }

    // MARK: 预览

    private func previewPane(_ data: ReportData?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("分享卡预览").font(.system(size: 11, weight: .semibold)).themeForeground(.secondary)
                Spacer()
                if data != nil {
                    Text(cardHeight > 0 ? "竖版 · \(Int(ShareCard.width * 2))×\(Int(cardHeight * 2))"
                                        : "竖版 · PNG 2×")
                        .font(.system(size: 10, design: theme.numberDesign)).themeForeground(.tertiary)
                }
            }
            GeometryReader { geo in
                if let data {
                    let availableW = max(1, geo.size.width - 28)
                    let availableH = max(1, geo.size.height - 28)
                    let height = cardHeight > 0 ? cardHeight : ShareCard.width * 11 / 10
                    let scale = max(0.1, min(availableW / ShareCard.width, availableH / height))
                    ShareCard(data: data, theme: style, options: options, petImage: petPhoto)
                        .background(GeometryReader { inner in
                            Color.clear.preference(key: CardHeightKey.self, value: inner.size.height)
                        })
                        .scaleEffect(scale, anchor: .topLeading)
                        .frame(width: ShareCard.width * scale, height: height * scale, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Card {
                        Text("当前时间段没有可分享的消耗记录。")
                            .font(.system(size: 12)).themeForeground(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .onPreferenceChange(CardHeightKey.self) { height in
            if height > 0, abs(height - cardHeight) > 0.5 { cardHeight = height }
        }
    }

    // MARK: 明细

    private func detailPane(_ data: ReportData?) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                if let data {
                    if data.hasTokenUsage {
                    overviewCard(data)
                    costCard(data)
                    calendarComparisonCard()
                    appsCard(data)
                    modelsCard(data)
                    } else {
                        Card { Text("当前时间段仅有生图记录，Token 用量未知。") }
                    }
                    sourceCard(data)
                } else {
                    Card {
                        Text("暂无可统计的数据。").font(.system(size: 12)).themeForeground(.secondary)
                    }
                }
            }
            .padding(.bottom, 4)
        }
        .scrollIndicators(.never)
        .frame(width: 348)
    }

    private func overviewCard(_ data: ReportData) -> some View {
        Card(tint: Color(red: 0.36, green: 0.52, blue: 1)) {
            Text("总览").font(.system(size: 12, weight: .semibold))
            InfoRow(symbol: "calendar", title: "时间范围", value: data.period.label,
                    detail: Fmt.moment(data.generatedAt, now: data.generatedAt) + " 生成")
            InfoRow(symbol: "number", title: "Token 总量", value: Fmt.tokens(data.totalTokens),
                    detail: data.totalIsLowerBound ? "部分日期为日汇总，总量为下界" : nil)
            InfoRow(symbol: "bolt.horizontal", title: "请求数", value: Fmt.grouped(data.requests))
            InfoRow(symbol: "arrow.down.left", title: "新输入", value: Fmt.tokens(data.freshInput))
            InfoRow(symbol: "arrow.up.right", title: "输出含推理", value: Fmt.tokens(data.output))
            InfoRow(symbol: "arrow.triangle.2.circlepath", title: "缓存读 / 写",
                    value: "\(Fmt.tokens(data.cacheRead)) / \(Fmt.tokens(data.cacheWrite))")
            InfoRow(symbol: "target", title: "缓存命中率", value: data.cacheHitText,
                    detail: "命中 / (新输入 + 缓存读 + 缓存写)")
            InfoRow(symbol: "square.grid.2x2", title: "活跃应用", value: "\(data.appCount) 个")
        }
    }

    /// 自然周/月对照：与 Windows「用量报告」同口径，只比已结束自然日。
    @ViewBuilder
    private func calendarComparisonCard() -> some View {
        let week = store.periodReport(kind: "week", scope: .allDevices)
        let month = store.periodReport(kind: "month", scope: .allDevices)
        if week != nil || month != nil {
            Card(tint: Color(red: 0.36, green: 0.52, blue: 1)) {
                Text("自然周期对照 · 全部设备").font(.system(size: 12, weight: .semibold))
                Text("只比较已经结束的自然日；今天尚未结束，不计入。")
                    .font(.system(size: 11)).themeForeground(.secondary)
                comparisonRow("本周", week)
                comparisonRow("本月", month)
            }
        }
    }

    @ViewBuilder
    private func comparisonRow(_ title: String, _ report: PeriodReport?) -> some View {
        if let report, report.comparableDays > 0 {
            InfoRow(symbol: "calendar.badge.clock",
                    title: "\(title)前 \(report.comparableDays) 个自然日",
                    value: Fmt.tokens(Double(report.comparableCurrent)),
                    detail: "上期同期 \(Fmt.tokens(Double(report.comparablePrevious))) · \(report.comparableChange)")
        } else if let report {
            InfoRow(symbol: "calendar.badge.clock", title: "\(title)自然日对照",
                    value: report.comparableChange, valueTint: .secondary)
        }
    }

    private func costCard(_ data: ReportData) -> some View {
        Card(tint: Color(red: 0.15, green: 0.82, blue: 0.62)) {
            Text("费用构成").font(.system(size: 12, weight: .semibold))
            InfoRow(symbol: "creditcard", title: "估算费用", value: data.costText,
                    detail: "API 等价估算，不是订阅账单 · " + Fmt.currencyNote)
            ForEach(data.costParts) { part in
                InfoRow(symbol: "chart.bar", title: part.label, value: part.text, valueTint: .secondary, nested: true)
            }
            if data.costParts.isEmpty {
                Text("没有可用的价格条目，费用显示为 —。")
                    .font(.system(size: 11)).themeForeground(.tertiary)
            }
            if !data.unpricedModels.isEmpty {
                Text("未计价模型：" + data.unpricedModels.joined(separator: "、"))
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func appsCard(_ data: ReportData) -> some View {
        Card {
            SectionTitle(text: "Top 应用", trailing: "\(data.apps.count) 个")
            ForEach(data.apps) { app in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Circle().fill(theme.tint(app.tint)).frame(width: 6, height: 6)
                        Text(app.name).font(theme.font(12, weight: .medium)).themeForeground().lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Fmt.tokens(app.tokens))
                            .font(.system(size: 12, weight: .semibold, design: theme.numberDesign))
                            .monospacedDigit().themeForeground().lineLimit(1).minimumScaleFactor(0.75).frame(width: 62, alignment: .trailing)
                        Text(app.cost).font(theme.font(11, weight: .medium)).themeForeground(.secondary).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75).frame(width: 52, alignment: .trailing)
                    }
                    Meter(fraction: app.fraction, tint: theme.tint(app.tint), height: 4)
                }
            }
            if data.apps.isEmpty {
                Text("当前时间段没有应用记录。").font(.system(size: 11)).themeForeground(.secondary)
            }
        }
    }

    private func modelsCard(_ data: ReportData) -> some View {
        Card {
            SectionTitle(text: "Top 模型", trailing: "\(data.models.count) 个")
            ForEach(data.models) { model in
                HStack(spacing: 6) {
                    Text(model.name).font(theme.font(12, weight: .medium)).themeForeground()
                        .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    Text(model.appLabel)
                        .font(theme.font(9, weight: .semibold))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .foregroundStyle(theme.tint(model.tint))
                        .background(Capsule().fill(theme.tint(model.tint).opacity(theme == .minimal ? 0.07 : 0.12)))
                    Spacer(minLength: 4)
                    Text(model.cost).font(theme.font(11, weight: .medium)).themeForeground(.secondary)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(width: 54, alignment: .trailing)
                    Text(Fmt.tokens(model.tokens))
                        .font(.system(size: 12, weight: .semibold, design: theme.numberDesign))
                        .monospacedDigit().themeForeground().lineLimit(1).minimumScaleFactor(0.75).frame(width: 60, alignment: .trailing)
                }
                .frame(minHeight: 21)
            }
            if data.models.isEmpty {
                Text("当前时间段没有模型记录。").font(.system(size: 11)).themeForeground(.secondary)
            }
        }
    }

    private func sourceCard(_ data: ReportData) -> some View {
        Card {
            Text("数据来源").font(.system(size: 12, weight: .semibold))
            Text(data.sourceNote).font(.system(size: 11)).themeForeground(.secondary)
            Text("费用为 API 等价估算。")
                .font(.system(size: 11)).themeForeground(.tertiary)
            if data.periodStatus == "partial" {
                Text("部分日期仅有日汇总，总量与费用可能偏小。")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
    }

    // MARK: 底部操作

    private func actionBar(_ data: ReportData?) -> some View {
        let issue = reportIssue
        let shareEnabled = data != nil && issue == nil
        return HStack(spacing: 10) {
            if let toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11)).foregroundStyle(.green)
            } else if let issue {
                Label(issue.message, systemImage: "clock")
                    .font(.system(size: 11)).themeForeground(.secondary)
            } else if let data {
                Text(data.sourceNote).font(.system(size: 10)).themeForeground(.tertiary).lineLimit(1)
            }
            Spacer()
            historyExportMenu
            Button("保存 PNG…") { save() }
                .disabled(!shareEnabled)
                .help(issue?.message ?? "保存用量报告 PNG")
            Button("复制图片") { copy() }
                .buttonStyle(.borderedProminent)
                .disabled(!shareEnabled)
                .help(issue?.message ?? "复制用量报告图片")
        }
    }

    @ViewBuilder private var historyExportMenu: some View {
        if let issue = historyExportIssue {
            Menu("导出历史…") { historyExportOptions }
                .help(issue.message)
        } else {
            Menu {
                historyExportOptions
            } label: {
                Text("导出历史…")
            } primaryAction: {
                exportHistory(scope: .allDevices)
            }
        }
    }

    private var historyExportOptions: some View {
        Group {
            Button("全部设备历史（CSV / JSON）") { exportHistory(scope: .allDevices) }
                .disabled(historyExportIssue != nil)
            Button("仅本机历史（CSV / JSON）") { exportHistory(scope: .local) }
        }
    }

    /// 原始量导出（CSV/JSON），由缓存的本机历史和所选设备范围生成。
    private func exportHistory(scope: UsageScope) {
        guard scope == .local || historyExportIssue == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json, .commaSeparatedText]
        panel.canCreateDirectories = true
        panel.title = "导出\(scope.label)历史（原始量）"
        let stem = scope == .local ? "历史" : "全部设备历史"
        panel.nameFieldStringValue = "AgentMeter-\(stem)-\(Self.fileDay.string(from: Date())).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let csv = url.pathExtension.lowercased() == "csv"
        Task { @MainActor in
            guard let client = store.backendClient else { show("后端未连接"); return }
            do {
                let data = try await client.exportHistory(format: csv ? "csv" : "json", scope: scope)
                try data.write(to: url)
                show("已导出 \(url.lastPathComponent)")
            } catch {
                show("导出失败：\(error.localizedDescription)")
            }
        }
    }

    /// 导出时现拍一张（状态可能已经变了）；没开桌宠就什么都没有。
    private func exportPhoto(_ body: @escaping (NSImage?) -> Void) {
        guard options.pet, petAvailable else { body(nil); return }
        capturePet(body)
    }

    private func copy() {
        guard let data, reportIssue == nil else { return }
        exportPhoto { photo in
            guard let rendered = ShareCardRenderer.render(data: data, theme: style, options: options, petImage: photo, scale: 2) else {
                show("生成图片失败")
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setData(rendered.png, forType: .png)
            show("已复制 \(Int(rendered.pixels.width))×\(Int(rendered.pixels.height)) PNG")
        }
    }

    private func save() {
        guard let data, reportIssue == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.title = "保存用量报告 PNG"
        panel.nameFieldStringValue = "AgentMeter-用量报告-\(data.period.label)-\(Self.fileDay.string(from: data.generatedAt)).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportPhoto { photo in
            guard let rendered = ShareCardRenderer.render(data: data, theme: style, options: options, petImage: photo, scale: 2) else {
                show("生成图片失败")
                return
            }
            do {
                try rendered.png.write(to: url)
                show("已保存 \(url.lastPathComponent)")
            } catch {
                show("保存失败：\(error.localizedDescription)")
            }
        }
    }

    private func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if toast == message { toast = nil }
        }
    }
}

/// 分享卡未缩放高度：预览按它算缩放比，避免在 body 里量宿主视图。
private struct CardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
