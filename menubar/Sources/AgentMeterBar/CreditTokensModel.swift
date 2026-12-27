import Foundation

// MARK: - 基础格式化与文案（纯函数，全部只用原生积分与 Token，不做货币换算）

enum CreditTokensFormat {
    private static func grouped(_ v: Double) -> String {
        Fmt.grouped(v, fraction: 0)
    }

    /// 每积分对应的 Token 数：>=1亿 用「亿」，>=10万 用一位小数「万」，>=1万 用两位小数「万」，否则千分位整数。
    static func tokensPerCredit(_ v: Double?) -> String {
        guard let v, v.isFinite, v > 0 else { return "—" }
        if v >= 1e8 { return String(format: "%.2f 亿", v / 1e8) }
        if v >= 1e5 { return String(format: "%.1f 万", v / 1e4) }
        if v >= 1e4 { return String(format: "%.2f 万", v / 1e4) }
        return grouped(v)
    }

    /// Token 总量展示。
    static func tokenCount(_ v: Int) -> String {
        let d = Double(v)
        if d >= 1e8 { return String(format: "%.2f 亿", d / 1e8) }
        if d >= 1e6 { return grouped((d / 1e4).rounded()) + " 万" }
        if d >= 1e4 { return String(format: "%.1f 万", d / 1e4) }
        return grouped(d)
    }

    /// 原生积分固定两位小数（例 "6990.10" -> "6,990.10"）。
    static func credits(_ s: String?) -> String {
        guard let s, let dec = Decimal(string: s) else { return "—" }
        let num = NSDecimalNumber(decimal: dec).doubleValue
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        f.groupingSeparator = ","
        return f.string(from: NSNumber(value: num)) ?? String(format: "%.2f", num)
    }

    /// 积分 / 百万 Token 分项单价：小于 1 保留三位小数，其余两位。
    static func unitPrice(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        return abs(v) < 1 ? String(format: "%.3f", v) : String(format: "%.2f", v)
    }

    /// 积分 / 百万 Token 综合均价：小于 1 三位小数，小于 1000 两位，其余一位。
    static func overallPrice(_ v: Double?) -> String {
        guard let v, v.isFinite, v > 0 else { return "—" }
        if v < 1 { return String(format: "%.3f", v) }
        if v < 1000 { return String(format: "%.2f", v) }
        return String(format: "%.1f", v)
    }

    /// 以百万 Token 为单位的消耗量数字（不含单位后缀，>=1000 带千分位）。
    static func millionTokens(_ v: Int) -> String {
        let m = Double(max(0, v)) / 1e6
        let digits = m >= 1000 ? 1 : (m >= 1 ? 2 : 3)
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.decimalSeparator = "."
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: m)) ?? String(format: "%.\(digits)f", m)
    }

    /// 免费摊薄相对付费均价「每百万 Token 省下的积分比例」（仅当摊薄后严格更低时返回正数）。
    static func freeSavingsRatio(paid: Double?, blended: Double?) -> Double? {
        guard let paid, let blended, paid.isFinite, blended.isFinite, paid > 0, blended >= 0, blended < paid else { return nil }
        return (paid - blended) / paid
    }

    static func percent(_ ratio: Double?) -> String {
        guard let ratio, ratio.isFinite else { return "—" }
        let pct = ratio * 100
        return abs(pct - pct.rounded()) < 0.05 ? "\(Int(pct.rounded()))%" : String(format: "%.1f%%", pct)
    }

    static func kindBadge(_ kind: String) -> String {
        switch kind {
        case "paid": return "付费模型"
        case "free": return "纯免费"
        case "unknown_credit": return "未走平台积分"
        default: return kind.isEmpty ? "未知" : kind
        }
    }

    static func formulaBadge(_ kind: String) -> String {
        switch kind {
        case "linear": return "线性稳定"
        case "segmented": return "分段变价"
        case "approximate": return "波动多档"
        case "insufficient": return "样本不足"
        case "not_applicable": return "无单价公式"
        default: return kind
        }
    }

    static func pricingTag(_ tag: String) -> String {
        switch tag {
        case "paid_only": return "全付费"
        case "free_only": return "全免费"
        case "mixed_free_paid": return "付费+免费"
        case "no_platform_credit": return "未走积分"
        default: return tag
        }
    }

    static func auxSourceLabel(_ source: String) -> String {
        switch source {
        case "team_member": return "团队协作子成员"
        case "generation_tool": return "生成工具（语音转写等）"
        default: return source.isEmpty ? "其他扣费来源" : source
        }
    }

    /// 首尾有付费实测的月份比值变化幅度；只有至少两个月有实扣积分时才计算。
    static func monthlyPaidChange(_ points: [CreditMonthlyPoint]) -> Double? {
        let valid = points.compactMap { p -> Double? in
            guard let v = p.paidTokensPerCredit, v.isFinite, v > 0 else { return nil }
            return v
        }
        guard let first = valid.first, let last = valid.last, valid.count >= 2, first > 0 else { return nil }
        return (last - first) / first
    }

    /// 首尾实测变化超过 10% 时给出醒目的徽标文案。
    static func monthlyChangeBadge(_ points: [CreditMonthlyPoint]) -> String? {
        guard let diff = monthlyPaidChange(points), abs(diff) >= 0.10 else { return nil }
        let dir = diff >= 0 ? "↑" : "↓"
        return "较首个计费月 \(dir) \(String(format: "%.0f%%", abs(diff) * 100))"
    }

    /// 首尾有付费实测月份的「积分/百万 Token 综合均价」相对变化（正数=每百万更贵，负数=更省积分）。
    static func monthlyCostChange(_ points: [CreditMonthlyPoint]) -> Double? {
        let valid = points.compactMap { p -> Double? in
            guard let v = p.creditPer1MOverall, v.isFinite, v > 0 else { return nil }
            return v
        }
        guard let first = valid.first, let last = valid.last, valid.count >= 2, first > 0 else { return nil }
        return (last - first) / first
    }

    static func monthlyCostBadge(_ points: [CreditMonthlyPoint]) -> String? {
        guard let diff = monthlyCostChange(points), abs(diff) >= 0.10 else { return nil }
        let dir = diff >= 0 ? "↑" : "↓"
        return "均价较首月 \(dir) \(String(format: "%.0f%%", abs(diff) * 100))"
    }
}

// MARK: - 解析辅助

private extension JSON {
    func intVal(_ key: String) -> Int { Int((self[key].double ?? 0).rounded()) }
    func optDouble(_ key: String) -> Double? {
        let v = self[key]
        if v.isNull { return nil }
        return v.double
    }
    func strVal(_ key: String, fallback: String = "") -> String { self[key].string ?? fallback }
    func strOpt(_ key: String) -> String? { self[key].string }
}

// MARK: - 强类型模型

struct CreditRate3: Equatable {
    var fresh: Double?
    var cache: Double?
    var output: Double?

    init(json: JSON) {
        guard !json.isNull else {
            fresh = nil; cache = nil; output = nil
            return
        }
        fresh = json.optDouble("fresh_input")
        cache = json.optDouble("cache_read")
        output = json.optDouble("output")
    }

    var hasAny: Bool { fresh != nil || cache != nil || output != nil }
}

struct CreditSpread: Equatable {
    var p25: Double?
    var p50: Double?
    var p75: Double?

    init(json: JSON) {
        if json.isNull { p25 = nil; p50 = nil; p75 = nil }
        else {
            p25 = json.optDouble("p25")
            p50 = json.optDouble("p50")
            p75 = json.optDouble("p75")
        }
    }

    var hasAny: Bool { p25 != nil || p50 != nil || p75 != nil }
}

struct CreditFit: Equatable {
    var sampleRequests: Int
    var creditPer1M: CreditRate3
    var tokensPerCredit: CreditRate3
    var exactMatchRate: Double?
    var medianRelError: Double?
    var within5PctRate: Double?
    var r2: Double?
    var nonNegative: Bool
    var label: String?
    var startDay: String?
    var endDay: String?
    var shareOfPaid: Double?
    var intervalOnly: Bool

    init(json: JSON) {
        sampleRequests = json.intVal("sample_requests")
        creditPer1M = CreditRate3(json: json["credit_per_1m"])
        tokensPerCredit = CreditRate3(json: json["tokens_per_credit"])
        exactMatchRate = json.optDouble("exact_match_rate")
        medianRelError = json.optDouble("median_rel_error")
        within5PctRate = json.optDouble("within_5pct_rate")
        r2 = json.optDouble("r2")
        nonNegative = json["non_negative"].bool ?? true
        label = json.strOpt("label")
        startDay = json.strOpt("start_day")
        endDay = json.strOpt("end_day")
        shareOfPaid = json.optDouble("share_of_paid")
        intervalOnly = json["interval_only"].bool ?? false
    }

    static func optional(_ json: JSON) -> CreditFit? {
        json.isNull ? nil : CreditFit(json: json)
    }
}

struct CreditSegment: Equatable, Identifiable {
    var label: String
    var startDay: String
    var endDay: String
    var requests: Int
    var shareOfPaid: Double?
    var fit: CreditFit?

    var id: String { "\(startDay)-\(endDay)-\(label)" }

    init(json: JSON) {
        label = json.strVal("label")
        startDay = json.strVal("start_day")
        endDay = json.strVal("end_day")
        requests = json.intVal("requests")
        shareOfPaid = json.optDouble("share_of_paid")
        fit = CreditFit.optional(json["fit"])
    }
}

struct CreditFormula: Equatable {
    var kind: String
    var overall: CreditFit?
    var active: CreditFit?
    var segments: [CreditSegment]

    init(json: JSON) {
        kind = json.strVal("kind", fallback: "not_applicable")
        overall = CreditFit.optional(json["overall"])
        active = CreditFit.optional(json["active"])
        segments = json["segments"].array.map { CreditSegment(json: $0) }
    }
}

struct CreditPaidStats: Equatable {
    var requests: Int
    var credits: String
    var creditsNum: Double
    var freshInput: Int
    var cacheRead: Int
    var cacheWrite: Int
    var output: Int
    var tokens: Int
    var tokensPerCredit: Double?
    var creditPer1MOverall: Double?

    init(json: JSON) {
        if json.isNull {
            requests = 0; credits = "0"; creditsNum = 0
            freshInput = 0; cacheRead = 0; cacheWrite = 0; output = 0; tokens = 0; tokensPerCredit = nil
            creditPer1MOverall = nil
            return
        }
        requests = json.intVal("requests")
        credits = json.strVal("credits", fallback: "0")
        creditsNum = json["credits_num"].double ?? (Double(credits) ?? 0)
        freshInput = json.intVal("fresh_input")
        cacheRead = json.intVal("cache_read")
        cacheWrite = json.intVal("cache_write")
        output = json.intVal("output")
        tokens = json.intVal("tokens")
        tokensPerCredit = json.optDouble("tokens_per_credit")
        creditPer1MOverall = json.optDouble("credit_per_1m_overall")
    }
}

struct CreditFreeStats: Equatable {
    var requests: Int
    var tokens: Int
    var freshInput: Int
    var cacheRead: Int
    var output: Int
    var originalCreditSum: Double?
    var originalCreditRows: Int

    init(json: JSON) {
        if json.isNull {
            requests = 0; tokens = 0; freshInput = 0; cacheRead = 0; output = 0
            originalCreditSum = nil; originalCreditRows = 0
            return
        }
        requests = json.intVal("requests")
        tokens = json.intVal("tokens")
        freshInput = json.intVal("fresh_input")
        cacheRead = json.intVal("cache_read")
        output = json.intVal("output")
        originalCreditSum = json.optDouble("original_credit_sum")
        originalCreditRows = json.intVal("original_credit_rows")
    }
}

struct CreditUnknownStats: Equatable {
    var requests: Int
    var tokens: Int
    var byokRequests: Int

    init(json: JSON) {
        if json.isNull {
            requests = 0; tokens = 0; byokRequests = 0
            return
        }
        requests = json.intVal("requests")
        tokens = json.intVal("tokens")
        byokRequests = json.intVal("byok_requests")
    }
}

struct CreditMonthlyPoint: Equatable, Identifiable {
    var month: String
    var requests: Int
    var paidRequests: Int
    var freeRequests: Int
    var unknownCreditRequests: Int
    var freeShare: Double?
    var paidCredits: String
    var paidTokens: Int
    var freeTokens: Int
    var paidTokensPerCredit: Double?
    var blendedTokensPerCredit: Double?
    var pricingTag: String
    var exactMatchRate: Double?
    var creditPer1MOverall: Double?
    var blendedCreditPer1MOverall: Double?
    var fitReliable: Bool
    var fitCreditPer1M: CreditRate3

    var id: String { month }

    init(json: JSON) {
        month = json.strVal("month")
        requests = json.intVal("requests")
        paidRequests = json.intVal("paid_requests")
        freeRequests = json.intVal("free_requests")
        unknownCreditRequests = json.intVal("unknown_credit_requests")
        freeShare = json.optDouble("free_share_of_explicit")
        paidCredits = json.strVal("paid_credits", fallback: "0")
        paidTokens = json.intVal("paid_tokens")
        freeTokens = json.intVal("free_tokens")
        paidTokensPerCredit = json.optDouble("paid_tokens_per_credit")
        blendedTokensPerCredit = json.optDouble("blended_tokens_per_credit")
        pricingTag = json.strVal("pricing_tag")
        exactMatchRate = json.optDouble("exact_match_rate")
        creditPer1MOverall = json.optDouble("credit_per_1m_overall")
        blendedCreditPer1MOverall = json.optDouble("blended_credit_per_1m_overall")
        fitReliable = json["fit_reliable"].bool ?? false
        fitCreditPer1M = CreditRate3(json: json["fit_credit_per_1m"])
    }

    /// 主要展示的「每积分 Token」：优先付费实测，免费月显示 nil（界面写「0 积分免费产出」）。
    var primaryTokensPerCredit: Double? { paidTokensPerCredit }
}

struct CreditModelItem: Equatable, Identifiable {
    var sku: String
    var displayName: String
    var model: String
    var upstreamModels: [String]
    var kind: String
    var requests: Int
    var tokens: Int
    var thinkingTokensInOutput: Int
    var quotaFlaggedRequests: Int
    var paid: CreditPaidStats
    var blendedTokensPerCredit: Double?
    var free: CreditFreeStats
    var unknown: CreditUnknownStats
    var adjustmentCredits: Double
    var spread: CreditSpread
    var blendedCreditPer1MOverall: Double?
    /// 逐请求「积分 / 百万 Token」的 P25/P50/P75（越低越省积分），不是 Token/积分。
    var costSpread: CreditSpread
    var formula: CreditFormula
    var monthly: [CreditMonthlyPoint]

    var id: String { sku }

    init(json: JSON) {
        sku = json.strVal("sku")
        displayName = json.strVal("display_name", fallback: sku)
        model = json.strVal("model")
        upstreamModels = json["upstream_models"].array.compactMap { $0.string }
        kind = json.strVal("kind", fallback: "paid")
        requests = json.intVal("requests")
        tokens = json.intVal("tokens")
        thinkingTokensInOutput = json.intVal("thinking_tokens_in_output")
        quotaFlaggedRequests = json.intVal("quota_flagged_requests")
        paid = CreditPaidStats(json: json["paid"])
        blendedTokensPerCredit = json.optDouble("blended_tokens_per_credit")
        free = CreditFreeStats(json: json["free"])
        unknown = CreditUnknownStats(json: json["unknown_credit"])
        adjustmentCredits = json["adjustment_credits"].double ?? 0
        spread = CreditSpread(json: json["spread_tokens_per_credit"])
        blendedCreditPer1MOverall = json.optDouble("blended_credit_per_1m_overall")
        costSpread = CreditSpread(json: json["credit_per_1m_spread"])
        formula = CreditFormula(json: json["formula"])
        monthly = json["monthly"].array.map { CreditMonthlyPoint(json: $0) }
    }
}

struct CreditPeriodSummary: Equatable {
    var requests: Int
    var tokens: Int
    var paidRequests: Int
    var paidCredits: String
    var paidCreditsNum: Double
    var paidTokens: Int
    var freeRequests: Int
    var freeTokens: Int
    var unknownCreditRequests: Int
    var unknownCreditTokens: Int
    var byokRequests: Int
    var paidTokensPerCredit: Double?
    var blendedTokensPerCredit: Double?
    var paidCreditPer1MOverall: Double?
    var blendedCreditPer1MOverall: Double?
    var skuCount: Int
    var paidSkuCount: Int
    var freeOnlySkuCount: Int
    var linearSkuCount: Int
    var segmentedSkuCount: Int

    init(json: JSON) {
        requests = json.intVal("requests")
        tokens = json.intVal("tokens")
        paidRequests = json.intVal("paid_requests")
        paidCredits = json.strVal("paid_credits", fallback: "0")
        paidCreditsNum = json["paid_credits_num"].double ?? (Double(paidCredits) ?? 0)
        paidTokens = json.intVal("paid_tokens")
        freeRequests = json.intVal("free_requests")
        freeTokens = json.intVal("free_tokens")
        unknownCreditRequests = json.intVal("unknown_credit_requests")
        unknownCreditTokens = json.intVal("unknown_credit_tokens")
        byokRequests = json.intVal("byok_requests")
        paidTokensPerCredit = json.optDouble("paid_tokens_per_credit")
        blendedTokensPerCredit = json.optDouble("blended_tokens_per_credit")
        paidCreditPer1MOverall = json.optDouble("paid_credit_per_1m_overall")
        blendedCreditPer1MOverall = json.optDouble("blended_credit_per_1m_overall")
        skuCount = json.intVal("sku_count")
        paidSkuCount = json.intVal("paid_sku_count")
        freeOnlySkuCount = json.intVal("free_only_sku_count")
        linearSkuCount = json.intVal("linear_sku_count")
        segmentedSkuCount = json.intVal("segmented_sku_count")
    }
}

struct CreditAuxSource: Equatable, Identifiable {
    var source: String
    var requests: Int
    var credits: String
    var creditsNum: Double

    var id: String { source }

    init(json: JSON) {
        source = json.strVal("source")
        requests = json.intVal("requests")
        credits = json.strVal("credits", fallback: "0")
        creditsNum = json["credits_num"].double ?? (Double(credits) ?? 0)
    }
}

struct CreditAuxInfo: Equatable {
    var requests: Int
    var credits: String
    var creditsNum: Double
    var bySource: [CreditAuxSource]

    init(json: JSON) {
        requests = json.intVal("requests")
        credits = json.strVal("credits", fallback: "0")
        creditsNum = json["credits_num"].double ?? (Double(credits) ?? 0)
        bySource = json["by_source"].array.map { CreditAuxSource(json: $0) }
    }
}

struct CreditPeriodData: Equatable {
    var start: String
    var end: String
    var summary: CreditPeriodSummary
    var models: [CreditModelItem]
    var aux: CreditAuxInfo

    init(json: JSON) {
        start = json.strVal("start")
        end = json.strVal("end")
        summary = CreditPeriodSummary(json: json["summary"])
        models = json["models"].array.map { CreditModelItem(json: $0) }
        aux = CreditAuxInfo(json: json["aux"])
    }
}

struct OtherToolNote: Equatable, Identifiable {
    var id: String
    var name: String
    var convertible: Bool
    var reason: String
}

struct CreditTokensReport: Equatable {
    var workbuddyStatus: String
    var workbuddyReason: String
    var periods: [String: CreditPeriodData]
    var otherTools: [OtherToolNote]
    var notes: [String]

    static let noteOrder = ["paid_only", "blended", "free_zero", "unknown_credit", "aux_separate", "remote_gap", "no_fx"]

    init(json: JSON) {
        let wb = json["workbuddy"]
        workbuddyStatus = wb["status"].string ?? (wb.isNull ? "not_found" : "available")
        workbuddyReason = wb["reason"].string ?? ""
        var parsed: [String: CreditPeriodData] = [:]
        for (key, value) in wb["periods"].object where !value.isNull {
            parsed[key] = CreditPeriodData(json: value)
        }
        periods = parsed
        otherTools = json["other_tools"].array.map {
            OtherToolNote(id: $0["id"].string ?? UUID().uuidString,
                          name: $0["name"].string ?? "其他工具",
                          convertible: $0["convertible"].bool ?? false,
                          reason: $0["reason"].string ?? "")
        }
        let n = json["notes"]
        notes = CreditTokensReport.noteOrder.compactMap { n[$0].string }
    }
}

// MARK: - 离线预览演示数据（纯虚构数值，仅用于 --preview 与单元测试，不读取任何用户文件）

enum CreditTokensPreview {
    static let demoJSON: JSON = {
        guard let data = rawDemo.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSON.self, from: data) else {
            return .object([:])
        }
        return json
    }()

    private static let rawDemo = """
    {
      "schema": 1,
      "timezone": "Asia/Shanghai",
      "currency_conversion": false,
      "workbuddy": {
        "id": "workbuddy",
        "name": "WorkBuddy",
        "unit": "workbuddy_credits",
        "status": "available",
        "periods": {
          "all": {
            "start": null,
            "end": {
              "epoch_seconds": 1798126147.5311732,
              "utc": "2026-12-24T15:29:07.531173+00:00",
              "display": "2026-12-24T23:29:07.531173+08:00"
            },
            "summary": {
              "requests": 10156,
              "tokens": 2292692526,
              "paid_requests": 6984,
              "paid_credits": "5509.65",
              "paid_credits_num": 5509.65,
              "paid_tokens": 1783897558,
              "free_requests": 2868,
              "free_tokens": 483257448,
              "unknown_credit_requests": 304,
              "unknown_credit_tokens": 25537520,
              "byok_requests": 304,
              "paid_tokens_per_credit": 323776.9,
              "blended_tokens_per_credit": 411488.0,
              "paid_credit_per_1m_overall": 3.0885,
              "blended_credit_per_1m_overall": 2.4302,
              "sku_count": 6,
              "paid_sku_count": 4,
              "free_only_sku_count": 1,
              "linear_sku_count": 2,
              "segmented_sku_count": 1
            },
            "models": [
              {
                "sku": "hy4-preview",
                "display_name": "Hy4 preview",
                "model": "hy4-preview",
                "upstream_models": [],
                "kind": "paid",
                "requests": 3272,
                "tokens": 517891285,
                "thinking_tokens_in_output": 316747,
                "quota_flagged_requests": 0,
                "paid": {
                  "requests": 1182,
                  "credits": "2066.36",
                  "credits_num": 2066.36,
                  "fresh_input": 6194707,
                  "cache_read": 176349568,
                  "cache_write": 0,
                  "output": 608109,
                  "tokens": 183152384,
                  "tokens_per_credit": 88635.3,
                  "credit_per_1m_overall": 11.2822
                },
                "blended_tokens_per_credit": 250629.7,
                "blended_credit_per_1m_overall": 3.9899,
                "free": {
                  "requests": 2090,
                  "fresh_input": 12725616,
                  "cache_read": 320584339,
                  "cache_write": 0,
                  "output": 1428946,
                  "tokens": 334738901,
                  "original_credit_sum": null,
                  "original_credit_rows": 0
                },
                "unknown_credit": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "byok_requests": 0
                },
                "adjustment_credits": "0",
                "spread_tokens_per_credit": {
                  "p25": 106342,
                  "p50": 134021,
                  "p75": 153577
                },
                "credit_per_1m_spread": {
                  "p25": 6.5109,
                  "p50": 7.4594,
                  "p75": 9.3998
                },
                "formula": {
                  "kind": "linear",
                  "overall": {
                    "sample_requests": 1182,
                    "credit_per_1m": {
                      "fresh_input": 142.857,
                      "cache_read": 5.7143,
                      "output": 285.7
                    },
                    "tokens_per_credit": {
                      "fresh_input": 7000,
                      "cache_read": 175000,
                      "output": 3500
                    },
                    "exact_match_rate": 0.9992,
                    "median_rel_error": 0.0021,
                    "within_5pct_rate": 1.0,
                    "r2": 1.0,
                    "non_negative": true
                  },
                  "active": {
                    "sample_requests": 1182,
                    "credit_per_1m": {
                      "fresh_input": 142.857,
                      "cache_read": 5.7143,
                      "output": 285.7
                    },
                    "tokens_per_credit": {
                      "fresh_input": 7000,
                      "cache_read": 175000,
                      "output": 3500
                    },
                    "exact_match_rate": 0.9992,
                    "median_rel_error": 0.0021,
                    "within_5pct_rate": 1.0,
                    "r2": 1.0,
                    "non_negative": true,
                    "label": "本周期整体拟合",
                    "start_day": "2026-09-14",
                    "end_day": "2026-09-30",
                    "share_of_paid": 1.0,
                    "interval_only": false
                  },
                  "segments": []
                },
                "monthly": [
                  {
                    "month": "2026-08",
                    "requests": 732,
                    "paid_requests": 0,
                    "free_requests": 732,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 1.0,
                    "paid_credits": "0",
                    "paid_tokens": 0,
                    "free_tokens": 114662769,
                    "paid_tokens_per_credit": null,
                    "blended_tokens_per_credit": null,
                    "credit_per_1m_overall": null,
                    "blended_credit_per_1m_overall": null,
                    "pricing_tag": "free_only",
                    "exact_match_rate": null,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  },
                  {
                    "month": "2026-09",
                    "requests": 2272,
                    "paid_requests": 1182,
                    "free_requests": 1090,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.4798,
                    "paid_credits": "2066.36",
                    "paid_tokens": 183152384,
                    "free_tokens": 190642601,
                    "paid_tokens_per_credit": 88635.3,
                    "blended_tokens_per_credit": 180895.4,
                    "credit_per_1m_overall": 11.2822,
                    "blended_credit_per_1m_overall": 5.5281,
                    "pricing_tag": "mixed_free_paid",
                    "exact_match_rate": 0.9992,
                    "fit_reliable": true,
                    "fit_credit_per_1m": {
                      "fresh_input": 142.857,
                      "cache_read": 5.7143,
                      "output": 285.7
                    }
                  },
                  {
                    "month": "2026-10",
                    "requests": 268,
                    "paid_requests": 0,
                    "free_requests": 268,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 1.0,
                    "paid_credits": "0",
                    "paid_tokens": 0,
                    "free_tokens": 29433531,
                    "paid_tokens_per_credit": null,
                    "blended_tokens_per_credit": null,
                    "credit_per_1m_overall": null,
                    "blended_credit_per_1m_overall": null,
                    "pricing_tag": "free_only",
                    "exact_match_rate": null,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  }
                ]
              },
              {
                "sku": "hy4std",
                "display_name": "Hy4",
                "model": "hy4",
                "upstream_models": [
                  "hy4"
                ],
                "kind": "paid",
                "requests": 315,
                "tokens": 102035361,
                "thinking_tokens_in_output": 163058,
                "quota_flagged_requests": 0,
                "paid": {
                  "requests": 315,
                  "credits": "1241.94",
                  "credits_num": 1241.94,
                  "fresh_input": 3413179,
                  "cache_read": 98375424,
                  "cache_write": 0,
                  "output": 246758,
                  "tokens": 102035361,
                  "tokens_per_credit": 82158.0,
                  "credit_per_1m_overall": 12.1717
                },
                "blended_tokens_per_credit": 82158.0,
                "blended_credit_per_1m_overall": 12.1717,
                "free": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "original_credit_sum": null,
                  "original_credit_rows": 0
                },
                "unknown_credit": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "byok_requests": 0
                },
                "adjustment_credits": "0",
                "spread_tokens_per_credit": {
                  "p25": 97869,
                  "p50": 123815,
                  "p75": 157156
                },
                "credit_per_1m_spread": {
                  "p25": 6.3592,
                  "p50": 8.0765,
                  "p75": 10.1388
                },
                "formula": {
                  "kind": "segmented",
                  "overall": {
                    "sample_requests": 315,
                    "credit_per_1m": {
                      "fresh_input": 158.0,
                      "cache_read": 5.671,
                      "output": 500.0
                    },
                    "tokens_per_credit": {
                      "fresh_input": 6329,
                      "cache_read": 176336,
                      "output": 2000
                    },
                    "exact_match_rate": 0.0603,
                    "median_rel_error": 0.0718,
                    "within_5pct_rate": 0.4159,
                    "r2": 0.9872,
                    "non_negative": true
                  },
                  "active": {
                    "sample_requests": 186,
                    "credit_per_1m": {
                      "fresh_input": 175.72,
                      "cache_read": 7.03,
                      "output": 351.0
                    },
                    "tokens_per_credit": {
                      "fresh_input": 5691,
                      "cache_read": 142248,
                      "output": 2849
                    },
                    "exact_match_rate": 0.9677,
                    "median_rel_error": 0.0013,
                    "within_5pct_rate": 1.0,
                    "r2": 1.0,
                    "non_negative": true,
                    "label": "最近吻合区间 · 12/10–12/11",
                    "start_day": "2026-12-10",
                    "end_day": "2026-12-11",
                    "share_of_paid": 0.5905,
                    "interval_only": true
                  },
                  "segments": [
                    {
                      "label": "11/04–11/05",
                      "start_day": "2026-11-04",
                      "end_day": "2026-11-05",
                      "requests": 129,
                      "share_of_paid": 0.4095,
                      "fit": {
                        "sample_requests": 129,
                        "credit_per_1m": {
                          "fresh_input": 142.86,
                          "cache_read": 5.7159,
                          "output": 284.7
                        },
                        "tokens_per_credit": {
                          "fresh_input": 7000,
                          "cache_read": 174951,
                          "output": 3512
                        },
                        "exact_match_rate": 0.969,
                        "median_rel_error": 0.0008,
                        "within_5pct_rate": 1.0,
                        "r2": 1.0,
                        "non_negative": true
                      }
                    },
                    {
                      "label": "12/10–12/11",
                      "start_day": "2026-12-10",
                      "end_day": "2026-12-11",
                      "requests": 186,
                      "share_of_paid": 0.5905,
                      "fit": {
                        "sample_requests": 186,
                        "credit_per_1m": {
                          "fresh_input": 175.72,
                          "cache_read": 7.03,
                          "output": 351.0
                        },
                        "tokens_per_credit": {
                          "fresh_input": 5691,
                          "cache_read": 142248,
                          "output": 2849
                        },
                        "exact_match_rate": 0.9677,
                        "median_rel_error": 0.0013,
                        "within_5pct_rate": 1.0,
                        "r2": 1.0,
                        "non_negative": true
                      }
                    }
                  ]
                },
                "monthly": [
                  {
                    "month": "2026-11",
                    "requests": 129,
                    "paid_requests": 129,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "591.26",
                    "paid_tokens": 64062455,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 108349.0,
                    "blended_tokens_per_credit": 108349.0,
                    "credit_per_1m_overall": 9.2294,
                    "blended_credit_per_1m_overall": 9.2294,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 0.969,
                    "fit_reliable": true,
                    "fit_credit_per_1m": {
                      "fresh_input": 142.86,
                      "cache_read": 5.7159,
                      "output": 284.7
                    }
                  },
                  {
                    "month": "2026-12",
                    "requests": 186,
                    "paid_requests": 186,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "650.68",
                    "paid_tokens": 37972906,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 58358.8,
                    "blended_tokens_per_credit": 58358.8,
                    "credit_per_1m_overall": 17.1354,
                    "blended_credit_per_1m_overall": 17.1354,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 0.9677,
                    "fit_reliable": true,
                    "fit_credit_per_1m": {
                      "fresh_input": 175.72,
                      "cache_read": 7.03,
                      "output": 351.0
                    }
                  }
                ]
              },
              {
                "sku": "deepseek-v4.1-flash",
                "display_name": "Deepseek-V4.1-Flash",
                "model": "deepseek-v4.1-flash",
                "upstream_models": [],
                "kind": "paid",
                "requests": 5191,
                "tokens": 1345799241,
                "thinking_tokens_in_output": 2288797,
                "quota_flagged_requests": 784,
                "paid": {
                  "requests": 5191,
                  "credits": "1640.47",
                  "credits_num": 1640.47,
                  "fresh_input": 19796762,
                  "cache_read": 1321333504,
                  "cache_write": 0,
                  "output": 4668975,
                  "tokens": 1345799241,
                  "tokens_per_credit": 820374.2,
                  "credit_per_1m_overall": 1.219
                },
                "blended_tokens_per_credit": 820374.2,
                "blended_credit_per_1m_overall": 1.219,
                "free": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "original_credit_sum": null,
                  "original_credit_rows": 0
                },
                "unknown_credit": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "byok_requests": 0
                },
                "adjustment_credits": "0",
                "spread_tokens_per_credit": {
                  "p25": 660736,
                  "p50": 1424536,
                  "p75": 2531573
                },
                "credit_per_1m_spread": {
                  "p25": 0.3949,
                  "p50": 0.702,
                  "p75": 1.5131
                },
                "formula": {
                  "kind": "approximate",
                  "overall": {
                    "sample_requests": 5191,
                    "credit_per_1m": {
                      "fresh_input": 30.88,
                      "cache_read": 0.2211,
                      "output": 102.8
                    },
                    "tokens_per_credit": {
                      "fresh_input": 32383,
                      "cache_read": 4522840,
                      "output": 9728
                    },
                    "exact_match_rate": 0.1073,
                    "median_rel_error": 0.3098,
                    "within_5pct_rate": 0.1162,
                    "r2": 0.6261,
                    "non_negative": true
                  },
                  "active": null,
                  "segments": []
                },
                "monthly": [
                  {
                    "month": "2026-09",
                    "requests": 1952,
                    "paid_requests": 1952,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "484.93",
                    "paid_tokens": 561197754,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 1157275.8,
                    "blended_tokens_per_credit": 1157275.8,
                    "credit_per_1m_overall": 0.8641,
                    "blended_credit_per_1m_overall": 0.8641,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 0.1486,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  },
                  {
                    "month": "2026-10",
                    "requests": 1804,
                    "paid_requests": 1804,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "351.89",
                    "paid_tokens": 493722407,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 1403058.9,
                    "blended_tokens_per_credit": 1403058.9,
                    "credit_per_1m_overall": 0.7127,
                    "blended_credit_per_1m_overall": 0.7127,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 0.4828,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  },
                  {
                    "month": "2026-11",
                    "requests": 1023,
                    "paid_requests": 1023,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "384.93",
                    "paid_tokens": 167218274,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 434412.2,
                    "blended_tokens_per_credit": 434412.2,
                    "credit_per_1m_overall": 2.302,
                    "blended_credit_per_1m_overall": 2.302,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 0.0,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  },
                  {
                    "month": "2026-12",
                    "requests": 412,
                    "paid_requests": 412,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "418.72",
                    "paid_tokens": 123660806,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 295330.5,
                    "blended_tokens_per_credit": 295330.5,
                    "credit_per_1m_overall": 3.386,
                    "blended_credit_per_1m_overall": 3.386,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 0.0413,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  }
                ]
              },
              {
                "sku": "glm-5.3-flash",
                "display_name": "GLM-5.3-Flash",
                "model": "glm-5.3-flash",
                "upstream_models": [],
                "kind": "paid",
                "requests": 296,
                "tokens": 152910572,
                "thinking_tokens_in_output": 77961,
                "quota_flagged_requests": 0,
                "paid": {
                  "requests": 296,
                  "credits": "560.88",
                  "credits_num": 560.88,
                  "fresh_input": 6222577,
                  "cache_read": 146474304,
                  "cache_write": 0,
                  "output": 213691,
                  "tokens": 152910572,
                  "tokens_per_credit": 272626.2,
                  "credit_per_1m_overall": 3.668
                },
                "blended_tokens_per_credit": 272626.2,
                "blended_credit_per_1m_overall": 3.668,
                "free": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "original_credit_sum": null,
                  "original_credit_rows": 0
                },
                "unknown_credit": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "byok_requests": 0
                },
                "adjustment_credits": "0",
                "spread_tokens_per_credit": {
                  "p25": 295185,
                  "p50": 299837,
                  "p75": 301954
                },
                "credit_per_1m_spread": {
                  "p25": 3.3116,
                  "p50": 3.335,
                  "p75": 3.3867
                },
                "formula": {
                  "kind": "linear",
                  "overall": {
                    "sample_requests": 296,
                    "credit_per_1m": {
                      "fresh_input": 11.429,
                      "cache_read": 3.2858,
                      "output": 40.0
                    },
                    "tokens_per_credit": {
                      "fresh_input": 87497,
                      "cache_read": 304340,
                      "output": 25000
                    },
                    "exact_match_rate": 1.0,
                    "median_rel_error": 0.0013,
                    "within_5pct_rate": 1.0,
                    "r2": 1.0,
                    "non_negative": true
                  },
                  "active": {
                    "sample_requests": 296,
                    "credit_per_1m": {
                      "fresh_input": 11.429,
                      "cache_read": 3.2858,
                      "output": 40.0
                    },
                    "tokens_per_credit": {
                      "fresh_input": 87497,
                      "cache_read": 304340,
                      "output": 25000
                    },
                    "exact_match_rate": 1.0,
                    "median_rel_error": 0.0013,
                    "within_5pct_rate": 1.0,
                    "r2": 1.0,
                    "non_negative": true,
                    "label": "本周期整体拟合",
                    "start_day": "2026-09-05",
                    "end_day": "2026-09-27",
                    "share_of_paid": 1.0,
                    "interval_only": false
                  },
                  "segments": []
                },
                "monthly": [
                  {
                    "month": "2026-09",
                    "requests": 296,
                    "paid_requests": 296,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "560.88",
                    "paid_tokens": 152910572,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 272626.2,
                    "blended_tokens_per_credit": 272626.2,
                    "credit_per_1m_overall": 3.668,
                    "blended_credit_per_1m_overall": 3.668,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 1.0,
                    "fit_reliable": true,
                    "fit_credit_per_1m": {
                      "fresh_input": 11.429,
                      "cache_read": 3.2858,
                      "output": 40.0
                    }
                  }
                ]
              },
              {
                "sku": "hy4free",
                "display_name": "Hy4",
                "model": "hy4-free",
                "upstream_models": [
                  "hy4-free"
                ],
                "kind": "free",
                "requests": 778,
                "tokens": 148518547,
                "thinking_tokens_in_output": 0,
                "quota_flagged_requests": 5,
                "paid": {
                  "requests": 0,
                  "credits": "0",
                  "credits_num": 0.0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "tokens_per_credit": null,
                  "credit_per_1m_overall": null
                },
                "blended_tokens_per_credit": null,
                "blended_credit_per_1m_overall": null,
                "free": {
                  "requests": 778,
                  "fresh_input": 3420246,
                  "cache_read": 144403456,
                  "cache_write": 0,
                  "output": 694845,
                  "tokens": 148518547,
                  "original_credit_sum": "201.10",
                  "original_credit_rows": 125
                },
                "unknown_credit": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "byok_requests": 0
                },
                "adjustment_credits": "0",
                "spread_tokens_per_credit": null,
                "credit_per_1m_spread": null,
                "formula": {
                  "kind": "not_applicable",
                  "overall": null,
                  "active": null,
                  "segments": []
                },
                "monthly": [
                  {
                    "month": "2026-11",
                    "requests": 778,
                    "paid_requests": 0,
                    "free_requests": 778,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 1.0,
                    "paid_credits": "0",
                    "paid_tokens": 0,
                    "free_tokens": 148518547,
                    "paid_tokens_per_credit": null,
                    "blended_tokens_per_credit": null,
                    "credit_per_1m_overall": null,
                    "blended_credit_per_1m_overall": null,
                    "pricing_tag": "free_only",
                    "exact_match_rate": null,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  }
                ]
              },
              {
                "sku": "custom-local:ark-code-latest",
                "display_name": "ark-code-latest",
                "model": "glm-5-3-flash",
                "upstream_models": [
                  "deepseek-v4-flash",
                  "glm-5-3-flash"
                ],
                "kind": "unknown_credit",
                "requests": 304,
                "tokens": 25537520,
                "thinking_tokens_in_output": 0,
                "quota_flagged_requests": 0,
                "paid": {
                  "requests": 0,
                  "credits": "0",
                  "credits_num": 0.0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "tokens_per_credit": null,
                  "credit_per_1m_overall": null
                },
                "blended_tokens_per_credit": null,
                "blended_credit_per_1m_overall": null,
                "free": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "original_credit_sum": null,
                  "original_credit_rows": 0
                },
                "unknown_credit": {
                  "requests": 304,
                  "fresh_input": 25444686,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 92834,
                  "tokens": 25537520,
                  "byok_requests": 304
                },
                "adjustment_credits": "0",
                "spread_tokens_per_credit": null,
                "credit_per_1m_spread": null,
                "formula": {
                  "kind": "not_applicable",
                  "overall": null,
                  "active": null,
                  "segments": []
                },
                "monthly": [
                  {
                    "month": "2026-08",
                    "requests": 176,
                    "paid_requests": 0,
                    "free_requests": 0,
                    "unknown_credit_requests": 176,
                    "free_share_of_explicit": null,
                    "paid_credits": "0",
                    "paid_tokens": 0,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": null,
                    "blended_tokens_per_credit": null,
                    "credit_per_1m_overall": null,
                    "blended_credit_per_1m_overall": null,
                    "pricing_tag": "no_platform_credit",
                    "exact_match_rate": null,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  },
                  {
                    "month": "2026-09",
                    "requests": 128,
                    "paid_requests": 0,
                    "free_requests": 0,
                    "unknown_credit_requests": 128,
                    "free_share_of_explicit": null,
                    "paid_credits": "0",
                    "paid_tokens": 0,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": null,
                    "blended_tokens_per_credit": null,
                    "credit_per_1m_overall": null,
                    "blended_credit_per_1m_overall": null,
                    "pricing_tag": "no_platform_credit",
                    "exact_match_rate": null,
                    "fit_reliable": false,
                    "fit_credit_per_1m": null
                  }
                ]
              }
            ],
            "aux": {
              "requests": 117,
              "credits": "157.18",
              "credits_num": 157.18,
              "by_source": [
                {
                  "source": "team_member",
                  "requests": 113,
                  "credits": "148.39",
                  "credits_num": 148.39
                },
                {
                  "source": "generation_tool",
                  "requests": 4,
                  "credits": "8.79",
                  "credits_num": 8.79
                }
              ]
            }
          },
          "7d": {
            "start": {
              "epoch_seconds": 1797523200,
              "utc": "2026-12-17T16:00:00+00:00",
              "display": "2026-12-18T00:00:00+08:00"
            },
            "end": {
              "epoch_seconds": 1798126156.687744,
              "utc": "2026-12-24T15:29:16.687744+00:00",
              "display": "2026-12-24T23:29:16.687744+08:00"
            },
            "summary": {
              "requests": 36,
              "tokens": 2139359,
              "paid_requests": 36,
              "paid_credits": "7.56",
              "paid_credits_num": 7.56,
              "paid_tokens": 2139359,
              "free_requests": 0,
              "free_tokens": 0,
              "unknown_credit_requests": 0,
              "unknown_credit_tokens": 0,
              "byok_requests": 0,
              "paid_tokens_per_credit": 282984.0,
              "blended_tokens_per_credit": 282984.0,
              "paid_credit_per_1m_overall": 3.5338,
              "blended_credit_per_1m_overall": 3.5338,
              "sku_count": 1,
              "paid_sku_count": 1,
              "free_only_sku_count": 0,
              "linear_sku_count": 1,
              "segmented_sku_count": 0
            },
            "models": [
              {
                "sku": "deepseek-v4.1-flash",
                "display_name": "DeepSeek-V4.1-Flash",
                "model": "deepseek-v4.1-flash",
                "upstream_models": [],
                "kind": "paid",
                "requests": 36,
                "tokens": 2139359,
                "thinking_tokens_in_output": 3796,
                "quota_flagged_requests": 0,
                "paid": {
                  "requests": 36,
                  "credits": "7.56",
                  "credits_num": 7.56,
                  "fresh_input": 117581,
                  "cache_read": 2009088,
                  "cache_write": 0,
                  "output": 12690,
                  "tokens": 2139359,
                  "tokens_per_credit": 282984.0,
                  "credit_per_1m_overall": 3.5338
                },
                "blended_tokens_per_credit": 282984.0,
                "blended_credit_per_1m_overall": 3.5338,
                "free": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "original_credit_sum": null,
                  "original_credit_rows": 0
                },
                "unknown_credit": {
                  "requests": 0,
                  "fresh_input": 0,
                  "cache_read": 0,
                  "cache_write": 0,
                  "output": 0,
                  "tokens": 0,
                  "byok_requests": 0
                },
                "adjustment_credits": "0",
                "spread_tokens_per_credit": {
                  "p25": 348319,
                  "p50": 481800,
                  "p75": 586975
                },
                "credit_per_1m_spread": {
                  "p25": 1.6946,
                  "p50": 2.069,
                  "p75": 2.8143
                },
                "formula": {
                  "kind": "linear",
                  "overall": {
                    "sample_requests": 36,
                    "credit_per_1m": {
                      "fresh_input": 36.3,
                      "cache_read": 0.721,
                      "output": 146.0
                    },
                    "tokens_per_credit": {
                      "fresh_input": 27548,
                      "cache_read": 1386963,
                      "output": 6849
                    },
                    "exact_match_rate": 1.0,
                    "median_rel_error": 0.0163,
                    "within_5pct_rate": 0.9167,
                    "r2": 0.9999,
                    "non_negative": true
                  },
                  "active": {
                    "sample_requests": 36,
                    "credit_per_1m": {
                      "fresh_input": 36.3,
                      "cache_read": 0.721,
                      "output": 146.0
                    },
                    "tokens_per_credit": {
                      "fresh_input": 27548,
                      "cache_read": 1386963,
                      "output": 6849
                    },
                    "exact_match_rate": 1.0,
                    "median_rel_error": 0.0163,
                    "within_5pct_rate": 0.9167,
                    "r2": 0.9999,
                    "non_negative": true,
                    "label": "本周期整体拟合",
                    "start_day": "2026-12-21",
                    "end_day": "2026-12-21",
                    "share_of_paid": 1.0,
                    "interval_only": false
                  },
                  "segments": []
                },
                "monthly": [
                  {
                    "month": "2026-12",
                    "requests": 36,
                    "paid_requests": 36,
                    "free_requests": 0,
                    "unknown_credit_requests": 0,
                    "free_share_of_explicit": 0.0,
                    "paid_credits": "7.56",
                    "paid_tokens": 2139359,
                    "free_tokens": 0,
                    "paid_tokens_per_credit": 282984.0,
                    "blended_tokens_per_credit": 282984.0,
                    "credit_per_1m_overall": 3.5338,
                    "blended_credit_per_1m_overall": 3.5338,
                    "pricing_tag": "paid_only",
                    "exact_match_rate": 1.0,
                    "fit_reliable": true,
                    "fit_credit_per_1m": {
                      "fresh_input": 36.3,
                      "cache_read": 0.721,
                      "output": 146.0
                    }
                  }
                ]
              }
            ],
            "aux": {
              "requests": 0,
              "credits": "0",
              "credits_num": 0.0,
              "by_source": []
            }
          },
          "today": {
            "start": "2026-12-24",
            "end": "2026-12-24",
            "summary": {
              "requests": 0,
              "tokens": 0,
              "paid_requests": 0,
              "paid_credits": "0",
              "paid_credits_num": 0,
              "paid_tokens": 0,
              "free_requests": 0,
              "free_tokens": 0,
              "unknown_credit_requests": 0,
              "unknown_credit_tokens": 0,
              "byok_requests": 0,
              "paid_tokens_per_credit": null,
              "blended_tokens_per_credit": null,
              "paid_credit_per_1m_overall": null,
              "blended_credit_per_1m_overall": null,
              "sku_count": 0,
              "paid_sku_count": 0,
              "free_only_sku_count": 0,
              "linear_sku_count": 0,
              "segmented_sku_count": 0
            },
            "models": [],
            "aux": {
              "requests": 0,
              "credits": "0",
              "credits_num": 0.0,
              "by_source": []
            }
          }
        }
      },
      "other_tools": [
        {
          "id": "qoder",
          "name": "Qoder CN",
          "convertible": false,
          "local_token_status": "zeroed_in_local_ledger",
          "reason": "本地会话账本只记积分，Token 字段被记为 0（未提供），不能把 0 当成真实 Token 消耗来换算。"
        },
        {
          "id": "account_credit_only",
          "name": "仅提供账户积分池的工具",
          "convertible": false,
          "local_token_status": "no_per_request_pair",
          "reason": "账户接口只给积分余额或扣减，缺少「同一请求积分 + 同一请求 Token」成对记录时，只能按外部价格表估算，不能当作实测等效关系。"
        }
      ],
      "notes": {
        "paid_only": "主口径为积分 / 百万 Token：综合均价 = credit>0 的实扣积分 ÷ 同批付费总 Token × 100 万；新输入/缓存读/输出分项单价只在拟合精确吻合账单（fit_reliable / linear / 分段吻合区间）时给出，绝不用总积分硬除某一类 Token。",
        "blended": "含免费摊薄（积分 / 百万 Token）= 实扣积分 ÷（付费 Token + 同 SKU credit=0 免费 Token）× 100 万，数值越低越省积分；不含自带 Key（credit=null）的 Token。综合均价同时受单价与 Token 构成（缓存占比）影响，纯单价变化看分项系数。",
        "free_zero": "credit=0 表示真实消耗了 Token 但扣了 0 积分，积分/百万 Token 与每积分 Token 均无定义，显示为免费产出而非 0。",
        "unknown_credit": "credit 字段缺失（本机全部为 custom-local 自带 Key）不当作 0 积分，也不进入任何积分换算比值。",
        "aux_separate": "credit-usage（团队协作子成员、语音转写等）只有积分扣费、本地无对应模型 Token，单独列示，不分摊到模型头上。",
        "remote_gap": "远端子代理或云端工具的扣费可能没有本地逐响应明细，因此本地模型可解释积分不一定等于平台账户总扣费。",
        "no_fx": "全部系数与比值均使用原生积分单位，未使用人民币或美元汇率换算；费用价格表不参与本页。"
      }
    }
    """
}
