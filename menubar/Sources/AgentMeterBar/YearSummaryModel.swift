import Foundation

/// 2026 年终总结的展示规则：可用期、文案与导出文件名。
enum YearSummaryRules {
    static let year = 2026
    static var title: String { "\(year) 年终总结" }
    static var menuTitle: String { title + "…" }
    /// 副标题里的统计区间（不含数据截至日）。
    static var dateRange: String { "\(year).01.01 – 12.31" }

    /// 北京时间 2026-01-01 00:00 起可用，2027-02-01 00:00 起自动隐藏。
    static func isAvailable(at date: Date = Date(), calendar: Calendar = Fmt.calendar) -> Bool {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 2, day: 1)) else { return false }
        return date >= start && date < end
    }

    static func exportFilename(year: Int = year) -> String { "AgentMeter-\(year)年终总结.html" }
    static func shareCardFilename(year: Int = year) -> String { "AgentMeter-\(year)年度分享卡.png" }
    static func shareCardSaveTitle(year: Int = year) -> String { "保存 \(year) 年度分享卡" }

    /// 页内入口卡片的文案。
    static var entrySubtitle: String { "全年用量 · 费用 · 奖章卡牌" }
    static var entryAction: String { "查看年度报告" }
}

enum YearSummaryError: LocalizedError, Equatable {
    case backendUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .backendUnavailable(let message): return message
        }
    }
}

/// `/v1/year-summary` 返回 JSON 里窗口需要的少量字段。
struct YearSummaryPayload {
    let json: JSON

    init(_ json: JSON) { self.json = json }

    var year: Int {
        guard let value = json["year"].double, value >= 2000 else { return YearSummaryRules.year }
        return Int(value)
    }

    var throughDay: String? { json["through_day"].string }

    /// 后端还没有可总结的数据：totals 缺失，或 tokens / requests / images / active_days 全为 0。
    var isEmpty: Bool {
        guard !json["totals"].isNull else { return true }
        let totals = json["totals"]
        let tokens = totals["tokens"].double ?? 0
        let requests = totals["requests"].double ?? 0
        let images = totals["images"].double ?? 0
        let activeDays = totals["active_days"].double ?? 0
        return tokens <= 0 && requests <= 0 && images <= 0 && activeDays <= 0
    }

    var subtitle: String {
        guard let throughDay, !throughDay.isEmpty else { return YearSummaryRules.dateRange }
        return "\(YearSummaryRules.dateRange) · 数据截至 \(throughDay)"
    }

    var exportFilename: String { YearSummaryRules.exportFilename(year: year) }
}

/// 年终总结模板与资源目录：打包后的 `YearSummary/`，其次 `AGENT_METER_HOME/year-summary`，
/// 最后从可执行文件向上最多 8 层找源码目录里的 `year-summary/`。
enum YearSummaryResources {
    static let bundledFolder = "YearSummary"
    static let sourceFolder = "year-summary"

    static func root(environment: [String: String] = ProcessInfo.processInfo.environment,
                     bundle: Bundle = .main,
                     fileManager: FileManager = .default) -> URL? {
        locate(bundleResources: bundle.resourceURL, executable: bundle.executableURL,
               environment: environment, fileManager: fileManager)
    }

    /// 可注入的定位逻辑，便于测试打包目录、开发目录与缺失场景。
    static func locate(bundleResources: URL?, executable: URL?, environment: [String: String],
                       fileManager: FileManager = .default) -> URL? {
        func has(_ dir: URL) -> Bool {
            fileManager.fileExists(atPath: dir.appendingPathComponent("index.html").path)
        }
        if let bundleResources {
            let dir = bundleResources.appendingPathComponent(bundledFolder, isDirectory: true)
            if has(dir) { return dir }
        }
        if let home = environment["AGENT_METER_HOME"] {
            let dir = URL(fileURLWithPath: home).appendingPathComponent(sourceFolder, isDirectory: true)
            if has(dir) { return dir }
        }
        var dir = executable?.deletingLastPathComponent()
        for _ in 0..<8 {
            guard let d = dir else { break }
            let candidate = d.appendingPathComponent(sourceFolder, isDirectory: true)
            if has(candidate) { return candidate }
            dir = d.deletingLastPathComponent()
        }
        return nil
    }
}
