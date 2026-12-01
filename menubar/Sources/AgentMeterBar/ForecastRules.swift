import Foundation

/// 一条规则回答「全员重置有没有真的发生」，吉祥物与系统通知共用，
/// 与 agent_meter/forecast_history.py 的 `recent_landing` 逐条对应（桌宠帧也走同一规则）。
///
/// 追踪站里大多数帖子是「明天下午 4 点重置」这类预告，不是落地证据。
/// 只有站点自己标出的 `observed`（观测到）或 `verified`（核实档案）才算数；
/// `pending`（预告待验证）和 `unknown`（站点没说）一律不当作已落地。
enum ForecastLanding {
    static let landed: Set<String> = ["observed", "verified"]

    static func isLanding(_ event: JSON) -> Bool {
        event["kind"].string == "reset"
            && ["high", "medium"].contains(event["confidence"].string ?? "")
            && landed.contains(event["landing"].string ?? "")
    }

    /// 最近 `within` 秒内公告、且已落地的最新一次重置。
    /// 排在它前面的预告或重置卡帖子不会把它遮住；找到的最新落地若已超出窗口，就不再往更早找。
    static func recent(in forecast: JSON, now: Date, within: TimeInterval = 86400) -> JSON? {
        for event in forecast["history_events"].array where isLanding(event) {
            guard let at = event["announced_at"].date, at <= now else { continue }
            return now.timeIntervalSince(at) < within ? event : nil
        }
        return nil
    }
}

/// 预测页与新闻卡里的中文口径；追踪站没见过的取值原样显示，不猜。
extension ForecastCopy {
    static func landing(_ state: String?) -> String? {
        switch state {
        case "observed": return "已观测落地"
        case "verified": return "已核实"
        case "pending": return "待验证"
        default: return nil
        }
    }

    static func provider(_ id: String?) -> String {
        switch id {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case .some(let id) where !id.isEmpty: return id.prefix(1).uppercased() + id.dropFirst()
        default: return "其他"
        }
    }

    static func newsKind(_ kind: String?) -> String {
        switch kind {
        case "reset": return "重置"
        case "banked": return "重置卡"
        case "policy": return "限额调整"
        case .some(let v) where !v.isEmpty: return v
        default: return "事件"
        }
    }

    static func newsScope(_ scope: String?) -> String? {
        switch scope {
        case "all": return "全员"
        case "paid plans": return "付费套餐"
        case "affected users": return "受影响用户"
        case .some(let v) where !v.isEmpty: return v
        default: return nil
        }
    }

    static func feed(_ id: String?) -> String {
        switch id {
        case "claude_resets": return "Claude Resets"
        case .some(let id): return id
        default: return "新闻源"
        }
    }

    /// 追踪站报的公告时区；认得的给中文，不认得的原样。
    static func zone(_ id: String?) -> String {
        switch id {
        case "America/Los_Angeles": return "太平洋时间"
        case "America/New_York": return "美东时间"
        case "UTC", "GMT": return "UTC"
        case .some(let v) where !v.isEmpty: return v
        default: return "站点所在时区"
        }
    }

    /// 下一次重试的时间说明，用在失败的追踪站和新闻源旁。
    static func retry(_ health: JSON, now: Date) -> String? {
        guard let failures = health["failures"].double, failures > 0 else { return nil }
        var text = "已连续失败 \(Int(failures)) 次"
        if let next = health["next_try_at"].date, next > now { text += "，\(Fmt.countdown(to: next, now: now))再试" }
        return text
    }
}

/// 账户卡里的重置卡：Codex 与 Claude 的卡用同一个形状，Claude 多带类型、清空范围与可用性。
enum ResetCardCopy {
    struct Group: Identifiable {
        let id: String
        /// 已识别的类型名（完整重置、Fable 重置……）；nil 时界面显示「第 N 张」。
        let title: String?
        let position: Int
        let count: Int
        let expires: Date?
        let note: String?
    }

    static func title(for card: JSON) -> String? {
        switch (card["reset_type"].string ?? "").lowercased() {
        case "full": return "完整重置"
        case "fable": return "Fable 重置"
        case "five_hour", "5h", "5_hour": return "5 小时重置"
        case "weekly", "seven_day", "week": return "每周重置"
        default: return nil
        }
    }

    /// 一行补充：现在不能用 > 需要先触顶 > 回补周额度。
    static func note(for card: JSON) -> String? {
        if card["usable_now"].bool == false {
            if let why = card["unavailable_reason"].string, !why.isEmpty { return "暂不可用：\(why)" }
            return "暂不可用"
        }
        if card["use_requires_limit"].bool == true { return "触顶后可用" }
        if card["gives_back_weekly"].bool == true { return "回补周额度" }
        return nil
    }

    /// 同类型、同到期时间的卡并成一张「×N」；没认出类型的卡各自成张，保持原先「第 N 张」。
    static func groups(_ cards: [JSON]) -> [Group] {
        var out: [Group] = []
        for (index, card) in cards.enumerated() {
            let title = title(for: card)
            let expires = card["expires_at"].date
            let note = note(for: card)
            if let title {
                let key = "\(title)|\(expires.map { Int($0.timeIntervalSince1970) } ?? 0)|\(note ?? "")"
                if let at = out.firstIndex(where: { $0.id == key }) {
                    let g = out[at]
                    out[at] = Group(id: key, title: title, position: g.position, count: g.count + 1, expires: g.expires, note: g.note)
                    continue
                }
                out.append(Group(id: key, title: title, position: index + 1, count: 1, expires: expires, note: note))
            } else {
                out.append(Group(id: "card-\(index)", title: nil, position: index + 1, count: 1, expires: expires, note: note))
            }
        }
        return out
    }

    /// 到期说明精确到小时：不足一天时不再写成「0 天后」。
    static func remaining(_ expires: Date?, now: Date) -> String {
        guard let expires else { return "" }
        let left = expires.timeIntervalSince(now)
        if left <= 0 { return "已到期" }
        if left < 3600 { return "1 小时内到期" }
        if left < 86400 { return "\(Int(left / 3600)) 小时后到期" }
        return "\(Int(left / 86400)) 天后到期"
    }

    /// 7 天内到期用警示色（与原先一致）。
    static func isUrgent(_ expires: Date?, now: Date) -> Bool {
        guard let expires else { return false }
        return expires.timeIntervalSince(now) < 7 * 86400
    }
}
