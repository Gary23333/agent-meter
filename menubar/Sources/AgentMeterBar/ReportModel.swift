import SwiftUI

enum UsageScope: String, CaseIterable, Identifiable {
    case local, allDevices

    var id: String { rawValue }
    var label: String { self == .local ? "本机" : "全部设备" }
    var routePrefix: String { self == .local ? "" : "all-devices/" }
}

/// 报告与分享卡共用消耗页的多设备汇总。
struct ReportData {
    enum CoverageIssue: Equatable {
        case awaitingLocal, awaitingHistory, unalignedWindow

        var message: String {
            switch self {
            case .awaitingLocal: return "本机用量待读取"
            case .awaitingHistory: return "等待读取云端设备记录"
            case .unalignedWindow: return "等待云端统计周期对齐"
            }
        }
    }

    struct CostPart: Identifiable {
        let id: String
        let label: String
        let text: String
    }

    struct AppRow: Identifiable {
        let id: String
        let name: String
        let tint: Color
        let tokens: Double
        let requests: Double
        let cost: String
        /// 占 Token 总量的比例。
        let fraction: Double
    }

    struct ModelRow: Identifiable {
        let id: String
        let name: String
        let app: String
        let appLabel: String
        let tint: Color
        let tokens: Double
        let cost: String
    }

    let imageUsage: LocalUsage.ImageUsage?
    let hasTokenUsage: Bool
    let deepseek: LocalUsage.DeepSeekPeak
    let period: Period
    let scope: UsageScope
    let generatedAt: Date
    let usageThrough: Date
    let restoredFromDisk: Bool
    let restoredLegacyWindow: Bool
    let totalTokens: Double
    let requests: Double
    let freshInput: Double
    let output: Double
    let cacheRead: Double
    let cacheWrite: Double
    let cacheHitRate: Double?
    /// 人民币估算费用；未知价时为 nil（显示「—」，不是 0）。
    let costAmount: Double?
    let costUnit: String?
    let costText: String
    let costParts: [CostPart]
    let unpricedModels: [String]
    let totalIsLowerBound: Bool
    let apps: [AppRow]
    let models: [ModelRow]
    let hasSyncedUsage: Bool
    let coverageIssue: CoverageIssue?
    let sourceNote: String
    let appCount: Int
    let periodStatus: String?

    var scopeLabel: String {
        if scope == .local { return "本机消耗" }
        if coverageIssue == .awaitingLocal { return "云端 · 本机待汇总" }
        return coverageIssue != nil ? "本机 · 云端待汇总" : scope.label
    }

    var shareSourceLabel: String {
        if let coverageIssue { return coverageIssue.message }
        return hasSyncedUsage ? "含已同步设备记录" : "数据来自本机账本"
    }

    var dateRange: String {
        let formatter = DateFormatter()
        formatter.timeZone = Fmt.zone
        formatter.dateFormat = "yyyy.MM.dd"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Fmt.zone
        let days: Int
        switch period {
        case .today: days = 0
        case .week: days = restoredLegacyWindow ? 7 : 6
        case .month: days = restoredLegacyWindow ? 30 : 29
        case .all: return "全部历史 · 截至 " + formatter.string(from: usageThrough)
        }
        let end = formatter.string(from: usageThrough)
        let start = formatter.string(from: calendar.date(byAdding: .day, value: -days, to: usageThrough) ?? usageThrough)
        return days == 0 ? end : start + " — " + end
    }

    var cacheHitText: String {
        guard let rate = cacheHitRate else { return "—" }
        return Fmt.percent((rate * 1000).rounded() / 10)
    }

    var costNote: String {
        guard !unpricedModels.isEmpty else { return "API 等价估算" }
        let names = unpricedModels.prefix(2).joined(separator: "、")
        let more = unpricedModels.count > 2 ? " 等 \(unpricedModels.count) 个" : ""
        return "未计价：" + names + more + "，费用为下界"
    }

    static func build(snapshot: Snapshot, remote: JSON? = nil, restored: JSON? = nil, period: Period, scope: UsageScope = .allDevices,
                      localPending: Bool = false, syncHistoryPending: Bool = false, now: Date) -> ReportData? {
        let selectedRemote = scope == .allDevices ? remote : nil
        let selectedRestored = scope == .allDevices ? restored : nil
        let remote = LocalUsage.remoteForSnapshot(selectedRemote, snapshot: snapshot, period: period)
        let restoredWindow = LocalUsage.remoteForSnapshot(selectedRestored, snapshot: snapshot, period: period)
        let coverageIssue: CoverageIssue? = if localPending {
            .awaitingLocal
        } else if scope == .allDevices && syncHistoryPending {
            .awaitingHistory
        } else if (selectedRemote?.isNull == false && remote == nil) || (selectedRestored?.isNull == false && restoredWindow == nil) {
            .unalignedWindow
        } else {
            nil
        }
        let imageUsage = LocalUsage.imageUsage(snapshot: snapshot, remote: remote, restored: restoredWindow, period: period)
        let merged = LocalUsage.mergedAll(snapshot: snapshot, remote: remote, restored: restoredWindow, period: period)
        guard merged != nil || imageUsage != nil else { return nil }
        let data = merged ?? .object([:])
        let totals = data["totals"]
        func groupCost(_ g: JSON) -> [String: Double] { LocalUsage.groupCost(g, data: data) }

        func costLabel(_ costs: [String: Double]) -> String {
            guard !costs.isEmpty else { return "—" }
            return Fmt.moneyLabel(costs)
        }

        let total = totals["total_tokens"].double ?? 0

        // 按应用聚合
        var appMap: [String: (tokens: Double, requests: Double, costs: [String: Double])] = [:]
        for g in data["groups"].array {
            let app = Catalog.applicationID(g["app"].string ?? "其他")
            var row = appMap[app] ?? (0, 0, [:])
            row.tokens += g["total_tokens"].double ?? 0
            row.requests += g["requests"].double ?? 0
            for (unit, amount) in groupCost(g) { row.costs[unit, default: 0] += amount }
            appMap[app] = row
        }
        let apps = appMap.sorted { $0.value.tokens > $1.value.tokens }.prefix(5).map { key, value in
            AppRow(id: key, name: Catalog.appLabel(key), tint: Catalog.appTint(key),
                   tokens: value.tokens, requests: value.requests, cost: costLabel(value.costs),
                   fraction: total > 0 ? value.tokens / total : 0)
        }

        // 按模型聚合：同应用内同一模型的不同写法合并，与「消耗」页一致。
        struct Bucket {
            var name: String
            var app: String
            var tokens: Double
            var costs: [String: Double]
        }
        var modelMap: [String: Bucket] = [:]
        for g in data["groups"].array {
            let raw = g["model"].string ?? "未知模型"
            let app = Catalog.applicationID(g["app"].string ?? "")
            let key = app + "\u{1}" + Catalog.modelKey(raw)
            var bucket = modelMap[key] ?? Bucket(name: Catalog.modelLabel(raw), app: app, tokens: 0, costs: [:])
            bucket.tokens += g["total_tokens"].double ?? 0
            for (unit, amount) in groupCost(g) { bucket.costs[unit, default: 0] += amount }
            modelMap[key] = bucket
        }
        let models = modelMap.sorted { $0.value.tokens > $1.value.tokens }.prefix(5).map { key, value in
            ModelRow(id: key, name: value.name, app: value.app, appLabel: Catalog.appLabel(value.app),
                     tint: Catalog.appTint(value.app), tokens: value.tokens, cost: costLabel(value.costs))
        }

        // Convert each component to the single display currency before adding.
        let local = data["local_cost"].object
        let totalCost = Fmt.moneyTotal(local.compactMapValues { $0.double })
        let costAmount: Double? = totalCost > 0 ? totalCost : nil
        let costUnit: String? = costAmount == nil ? nil : "CNY"
        let costText = costAmount.map { Fmt.amount($0, unit: "CNY") } ?? "—"

        var costParts: [CostPart] = []
        for (unit, value) in local.sorted(by: { $0.key < $1.key }) {
            guard let amount = value.double, amount > 0 else { continue }
            costParts.append(CostPart(id: "local-\(unit)", label: "价格表", text: Fmt.amount(amount, unit: unit)))
        }

        let hasSyncedTokens = (data["remote_tokens"].double ?? 0) > 0
        let hasSyncedUsage = hasSyncedTokens || (data["remote_requests"].double ?? 0) > 0
            || (imageUsage?.remoteImages ?? 0) > 0
        var sourceNames = data["includes_local"].array.compactMap(\.string).map { Catalog.brand($0).name }
        if let imageUsage, imageUsage.localStatus != nil, imageUsage.remoteImages == 0 || imageUsage.images > imageUsage.remoteImages {
            sourceNames.append("Codex 生图")
        }
        var sourceNote = "数据来自本机记录"
        if hasSyncedUsage {
            sourceNote = sourceNames.isEmpty ? "数据来自其他设备的同步记录" : "数据来自本机与已同步设备"
        } else if !sourceNames.isEmpty {
            sourceNote = "数据来自 " + sourceNames.joined(separator: "、") + " 本机记录"
        }
        if hasSyncedTokens { sourceNote += " · 同步 Token 费用按谷价估算" }
        let restored = snapshot.raw["restored_from_disk"].bool == true
        if restored { sourceNote += " · 使用上次采集记录" }
        if let coverageIssue { sourceNote += " · " + coverageIssue.message }
        if let n = totals["unclassified"].double, n > 0 { sourceNote += " · " + Fmt.tokens(n) + " Token 未拆分、未估价" }
        let reasoning = totals["reasoning"].double ?? 0
        let localThrough = snapshot.collectedAt ?? now
        let projectedThrough = remote?["periods"][period.rawValue]["through_day"].string ?? remote?["through_day"].string
        let remoteThrough = period == .all && hasSyncedUsage ? Fmt.parseDay(projectedThrough) : nil
        return ReportData(imageUsage: imageUsage, hasTokenUsage: merged != nil,
                          deepseek: LocalUsage.deepseekPeak(data: data),
                          period: period, scope: scope, generatedAt: now,
                          usageThrough: max(localThrough, remoteThrough ?? localThrough), restoredFromDisk: restored,
                          restoredLegacyWindow: LocalUsage.restoredLegacyWindow(snapshot: snapshot, period: period),
                          totalTokens: total,
                          requests: totals["requests"].double ?? 0,
                          freshInput: totals["fresh_input"].double ?? 0,
                          output: (totals["output"].double ?? 0) + reasoning,
                          cacheRead: totals["cache_read"].double ?? 0,
                          cacheWrite: totals["cache_write"].double ?? 0,
                          cacheHitRate: totals["cache_hit_rate"].double,
                          costAmount: costAmount, costUnit: costUnit, costText: costText,
                          costParts: costParts,
                          unpricedModels: data["unpriced_models"].array.compactMap { $0.string },
                          totalIsLowerBound: data["total_is_lower_bound"].bool == true,
                          apps: apps, models: models,
                          hasSyncedUsage: hasSyncedUsage, coverageIssue: coverageIssue, sourceNote: sourceNote,
                          appCount: appMap.count,
                          periodStatus: data["period_status"].string)
    }
}
