import AppKit
import SwiftUI

/// Model catalogue, local price overrides and preview-model price bindings.
/// Every result remains an API-equivalent estimate, never a subscription bill.
@MainActor
enum PricesWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 650),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "模型与计费"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: PricesView().environment(UsageStore.shared))
            w.center()
            window = w
        }
        StatusBarController.shared.closePanel()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
    }
}

struct PriceRow: Identifiable {
    let id = UUID()
    var pattern: String
    var input: String
    var cacheRead: String
    var cacheWrite: String
    var output: String
    /// Peak-hour multiplier: the price above is the off-peak base.
    var peakMultiplier: String
    var converted: Bool
    var synced: Bool

    init(pattern: String, raw: JSON = .null, converted: Bool = false, synced: Bool = false) {
        self.pattern = pattern
        let emptyPrice = raw.isNull ? "" : "0"
        input = Self.editableNumber(raw["input"], fallback: emptyPrice)
        cacheRead = Self.editableNumber(raw["cache_read"], fallback: emptyPrice)
        cacheWrite = Self.editableNumber(raw["cache_write"], fallback: emptyPrice)
        output = Self.editableNumber(raw["output"], fallback: emptyPrice)
        peakMultiplier = Self.editableNumber(raw["peak_multiplier"], fallback: "1")
        self.converted = converted
        self.synced = synced
    }

    private static func editableNumber(_ value: JSON, fallback: String) -> String {
        guard let number = value.double, number.isFinite else { return fallback }
        let text = value.string ?? String(number)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}

struct ModelBindingRow: Identifiable {
    let id = UUID()
    var alias: String
    var target: String
}

struct PricesView: View {
    @Environment(UsageStore.self) private var store
    @State private var currency = "USD"
    @State private var rows: [PriceRow] = []
    @State private var bindings: [ModelBindingRow] = []
    @State private var message: String?
    @State private var syncMessage: String?
    @State private var loading = true
    @State private var syncing = false
    @State private var section = 0
    @State private var originals: [String: [PriceRow]] = [:]
    @State private var userPatterns: [String: Set<String>] = [:]
    @State private var drafts: [String: [PriceRow]] = [:]

    private var pricedTargets: [String] { Set(rows.map(\.pattern).filter { !$0.isEmpty }).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Picker("", selection: $section) {
                Text("模型价格").tag(0)
                Text("体验期绑定 \(bindings.isEmpty ? "" : "· \(bindings.count)")").tag(1)
            }
            .pickerStyle(.segmented)
            if loading {
                Spacer(); HStack { Spacer(); ProgressView(); Spacer() }; Spacer()
            } else if section == 0 {
                prices
            } else {
                bindingEditor
            }
            footer
        }
        .padding(16)
        .frame(minWidth: 800, minHeight: 560)
        .task { await load() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("模型目录与 API 等价估算")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                Text("自动更新公开模型名称和刊例价；个人修改与绑定独立保存。体验期模型没有价格时保持未计价，不按免费处理。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                Task { await sync() }
            } label: {
                Label(syncing ? "同步中…" : "立即同步", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(syncing)
        }
    }

    private var prices: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("单价币种", selection: Binding(get: { currency }, set: { selected in
                    Task { await load(currency: selected) }
                })) {
                    Text("美元 USD").tag("USD"); Text("人民币 CNY").tag("CNY")
                }
                .pickerStyle(.segmented).frame(width: 210)

                Spacer()
                Button("添加自定义价格") {
                    rows.insert(PriceRow(pattern: ""), at: 0)
                }
                Button("保存修改") { Task { await save() } }.buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
            Text(Fmt.currencyNote + "；下方按所选单价币种编辑，保存后生效。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            tableHeader
            Text("谷时=基准价，峰时=基准×倍率；峰时为北京时间工作日 09:00–12:00、14:00–18:00，周末全天谷时；无请求时刻的账本按谷价估算")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($rows) { $row in
                    HStack(spacing: 7) {
                        VStack(alignment: .leading, spacing: 2) {
                            TextField("模型 ID 或匹配片段", text: $row.pattern).textFieldStyle(.roundedBorder)
                            HStack(spacing: 4) {
                                if row.synced { Label("目录", systemImage: "icloud") }
                                if row.converted { Text("折算") }
                            }
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                        .frame(width: 205, alignment: .leading)
                        numField("输入", $row.input)
                        numField("缓存读", $row.cacheRead)
                        numField("缓存写", $row.cacheWrite)
                        numField("输出", $row.output)
                        numField("倍率", $row.peakMultiplier, width: 64)
                        Button {
                            let removed = row.id
                            rows.removeAll { $0.id == removed }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.red)
                            .help("从个人价格表移除；内置或目录条目会在下次同步后恢复")
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var bindingEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Label("把超前体验期或内部代号绑定到现有模型，沿用其四项 token 单价。绑定关系会标记在估算结果中，方便之后替换为正式价格。", systemImage: "link")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("从当前统计补未定价模型") { addMissingFromSnapshot() }
                Button("添加绑定") { bindings.append(ModelBindingRow(alias: "", target: "")) }
            }
            .controlSize(.small)
            HStack {
                Text("未定价模型 / 内部代号").frame(maxWidth: .infinity, alignment: .leading)
                Text("按此模型计费").frame(width: 260, alignment: .leading)
                Color.clear.frame(width: 20)
            }
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            List {
                if bindings.isEmpty {
                    ContentUnavailableView("没有绑定", systemImage: "link.circle",
                                           description: Text("可从当前统计一键补入未定价模型。"))
                }
                ForEach($bindings) { $binding in
                    HStack(spacing: 12) {
                        TextField("例如 kimi-k3.1-pro-preview", text: $binding.alias)
                            .textFieldStyle(.roundedBorder)
                        Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                        Picker("计费模型", selection: $binding.target) {
                            Text("请选择").tag("")
                            ForEach(pricedTargets, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden().frame(width: 260)
                        Button {
                            let removed = binding.id
                            bindings.removeAll { $0.id == removed }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).foregroundStyle(.red)
                    }
                }
            }
            .listStyle(.plain)
            Button("保存绑定") { Task { await save() } }.buttonStyle(.borderedProminent)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let syncMessage { Text(syncMessage).foregroundStyle(.secondary) }
            if let message { Text(message).foregroundStyle(.blue) }
            Spacer()
            Text("每百万 tokens · 不是订阅账单").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .font(.system(size: 11))
        .frame(minHeight: 18)
    }

    private var tableHeader: some View {
        HStack(spacing: 7) {
            Text("模型 ID / 匹配片段").frame(width: 205, alignment: .leading)
            Text("输入").frame(width: 72, alignment: .leading)
            Text("缓存读").frame(width: 72, alignment: .leading)
            Text("缓存写").frame(width: 72, alignment: .leading)
            Text("输出").frame(width: 72, alignment: .leading)
            Text("峰时倍率").frame(width: 64, alignment: .leading)
            Color.clear.frame(width: 20)
        }
        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    private func numField(_ hint: String, _ binding: Binding<String>, width: CGFloat = 72) -> some View {
        TextField(hint, text: binding).textFieldStyle(.roundedBorder).frame(width: width)
    }

    private func load(currency requested: String? = nil) async {
        if let requested {
            drafts[currency] = rows
            if let draft = drafts[requested] {
                currency = requested
                rows = draft
                return
            }
        }
        loading = true
        defer { loading = false }
        guard let client = store.backendClient else { message = "后端未连接"; return }
        do {
            let json = try await client.getPrices(currency: requested)
            currency = json["currency"].string ?? "USD"
            let converted = Set(json["converted_patterns"].array.compactMap(\.string))
            let catalog = json["catalog"].object
            rows = json["models"].object.keys.sorted().map { pattern in
                return PriceRow(pattern: pattern, raw: json["models"][pattern],
                                converted: converted.contains(pattern), synced: catalog[pattern] != nil)
            }
            originals[currency] = rows
            userPatterns[currency] = Set(json["user_patterns"].array.compactMap(\.string))
            if requested == nil {
                bindings = json["aliases"].object.map { ModelBindingRow(alias: $0.key, target: $0.value.string ?? "") }
                    .sorted { $0.alias < $1.alias }
            }
            let sync = json["sync"]
            syncMessage = sync["synced_at"].double.map { "目录 \(Fmt.moment(Date(timeIntervalSince1970: $0), now: Date())) · \(Int(sync["model_count"].double ?? 0)) 个模型" }
                ?? "目录尚未同步"
            message = nil
        } catch { message = "读取失败：\(error.localizedDescription)" }
    }

    private func sync() async {
        guard let client = store.backendClient else { return }
        syncing = true
        defer { syncing = false }
        do {
            let result = try await client.syncPrices()
            syncMessage = "已同步：新增 \(Int(result["added"].double ?? 0)) · 更新 \(Int(result["updated"].double ?? 0))"
            await load()
            await store.fetch(force: true)
        } catch { syncMessage = "同步失败，保留上次目录：\(error.localizedDescription)" }
    }

    private func addMissingFromSnapshot() {
        guard let snapshot = store.snapshot else { return }
        let countBefore = bindings.count
        var names = Set(bindings.map { Catalog.modelKey($0.alias) })
        for source in snapshot.sources {
            guard let value = source.metric("tokens")?.value else { continue }
            for group in value["periods"]["all"]["groups"].array {
                guard let full = group["model"].string else { continue }
                let short = Catalog.modelLabel(full)
                let key = Catalog.modelKey(short)
                guard !short.isEmpty, short != "unknown", !names.contains(key) else { continue }
                let priced = rows.contains { !Catalog.modelKey($0.pattern).isEmpty && key.contains(Catalog.modelKey($0.pattern)) }
                if !priced {
                    bindings.append(ModelBindingRow(alias: short, target: ""))
                    names.insert(key)
                }
            }
        }
        message = bindings.count == countBefore ? "没有发现新的未定价模型" : "已补入，请选择计费模型后保存"
    }

    private func save() async {
        guard let client = store.backendClient else { message = "后端未连接"; return }
        let baseline = Dictionary((originals[currency] ?? []).map { ($0.pattern, $0) }, uniquingKeysWith: { _, last in last })
        var models: [String: [String: Double]] = [:]
        func num(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        for row in rows {
            let old = baseline[row.pattern]
            let changed = old == nil || old?.input != row.input || old?.cacheRead != row.cacheRead
                || old?.cacheWrite != row.cacheWrite || old?.output != row.output
            guard changed || userPatterns[currency, default: []].contains(row.pattern) else { continue }
            let pattern = row.pattern.trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty else { continue }
            guard [row.input, row.cacheRead, row.cacheWrite, row.output].allSatisfy({
                guard let n = Double($0.replacingOccurrences(of: ",", with: ".")) else { return false }
                return n.isFinite && n >= 0
            }) else { message = "价格必须是有效的非负数字：" + pattern; return }
            models[pattern] = ["input": num(row.input), "cache_read": num(row.cacheRead),
                               "cache_write": num(row.cacheWrite), "output": num(row.output)]
        }
        // Only edited/user prices override the catalogue; unchanged defaults
        // keep following future catalogue updates.
        var peakMultipliers: [String: Double] = [:]
        for row in rows {
            let pattern = row.pattern.trimmingCharacters(in: .whitespaces)
            guard !pattern.isEmpty else { continue }
            let multiplier = num(row.peakMultiplier)
            peakMultipliers[pattern] = multiplier > 0 ? multiplier : 1
        }
        var aliases: [String: String] = [:]
        for row in bindings {
            let id = row.alias.trimmingCharacters(in: .whitespaces)
            let target = row.target.trimmingCharacters(in: .whitespaces)
            if !id.isEmpty, !target.isEmpty { aliases[Catalog.modelKey(id)] = target }
        }
        do {
            _ = try await client.putPrices(currency: currency, models: models, aliases: aliases,
                                           peakMultipliers: peakMultipliers)
            drafts.removeAll()
            originals.removeAll()
            userPatterns.removeAll()
            message = "已保存，正在重新估算"
            await store.fetch(force: true)
            await load()
        } catch { message = "保存失败：\(error.localizedDescription)" }
    }
}
