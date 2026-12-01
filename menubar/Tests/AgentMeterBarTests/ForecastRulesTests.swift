import Foundation
import XCTest

@testable import AgentMeterBar

/// 预测页的判断规则：什么才算「已落地」、重置卡怎么分组、倒计时怎么说。
/// 规则与 agent_meter/forecast_history.py、claude_resets.py 一一对应（Python 侧另有测试）。
final class ForecastRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_153_100)   // 2026-12-01 19:25 UTC

    private func json(_ text: String) -> JSON {
        try! JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    private func stamp(_ offset: TimeInterval) -> String {
        "{\"epoch_seconds\": \(now.timeIntervalSince1970 + offset)}"
    }

    private func event(_ id: String, kind: String = "reset", landing: String?, at offset: TimeInterval,
                       confidence: String = "high") -> String {
        let state = landing.map { "\"landing\": \"\($0)\"," } ?? ""
        return "{\"post_id\": \"\(id)\", \"kind\": \"\(kind)\", \(state) \"confidence\": \"\(confidence)\", \"announced_at\": \(stamp(offset))}"
    }

    private func forecast(_ events: String...) -> JSON {
        json("{\"history_events\": [\(events.joined(separator: ","))]}")
    }

    // MARK: - landing

    func testAnAnnouncementIsNotALanding() {
        for state in ["pending", "unknown"] {
            XCTAssertNil(ForecastLanding.recent(in: forecast(event("1", landing: state, at: -3600)), now: now), state)
        }
        XCTAssertNil(ForecastLanding.recent(in: forecast(event("1", landing: nil, at: -3600)), now: now))
    }

    func testObservedAndVerifiedResetsLand() {
        for state in ["observed", "verified"] {
            XCTAssertEqual(ForecastLanding.recent(in: forecast(event("1", landing: state, at: -3600)), now: now)?["post_id"].string, "1")
        }
    }

    func testANewerAnnouncementOrBankedPostDoesNotHideTheLandingBelowIt() {
        let value = forecast(event("new", landing: "pending", at: -60),
                             event("banked", kind: "credits", landing: "observed", at: -120),
                             event("old", landing: "observed", at: -3600))
        XCTAssertEqual(ForecastLanding.recent(in: value, now: now)?["post_id"].string, "old")
    }

    func testOnlyTheNewestLandingIsJudgedByAgeAndFutureDatesAreSkipped() {
        let stale = forecast(event("a", landing: "observed", at: -2 * 86400), event("b", landing: "observed", at: -3600))
        XCTAssertNil(ForecastLanding.recent(in: stale, now: now))
        XCTAssertNotNil(ForecastLanding.recent(in: stale, now: now, within: 3 * 86400))
        let future = forecast(event("a", landing: "observed", at: 600), event("b", landing: "observed", at: -3600))
        XCTAssertEqual(ForecastLanding.recent(in: future, now: now)?["post_id"].string, "b")
    }

    func testLowConfidenceNeverLands() {
        XCTAssertNil(ForecastLanding.recent(in: forecast(event("1", landing: "observed", at: -60, confidence: "low")), now: now))
    }

    func testTheMascotCelebratesOnlyForALandedReset() {
        let pending = forecast(event("1", landing: "pending", at: -3600))
        XCTAssertNotEqual(TiboMood.from(forecast: pending, targets: [], now: now), .celebrate)
        let landed = forecast(event("1", landing: "observed", at: -3600))
        XCTAssertEqual(TiboMood.from(forecast: landed, targets: [], now: now), .celebrate)
    }

    func testAnAnnouncedWindowInsideItsBandPressesTheButton() {
        let target = json("{\"kind\": \"promised_reset\", \"state\": \"inside_window\"}")
        XCTAssertEqual(TiboMood.from(forecast: .null, targets: [target], now: now), .resetting)
    }

    // MARK: - countdown wording

    private func promised(open: TimeInterval?, close: TimeInterval, target: TimeInterval?, state: String) -> JSON {
        let focus = target.map { ", \"target_at\": \(stamp($0))" } ?? ""
        let opened = open.map { ", \"open_at\": \(stamp($0))" } ?? ""
        return json("{\"kind\": \"promised_reset\", \"precision\": \"window\", \"state\": \"\(state)\", \"close_at\": \(stamp(close))\(focus)\(opened)}")
    }

    func testAnAnnouncedInstantCountsDownToThatInstantNotTheWindowEdge() {
        let target = promised(open: 3 * 3600, close: 6 * 3600, target: 4.5 * 3600, state: "upcoming")
        XCTAssertEqual(ForecastCopy.countdown(target, now: now), "预计 4小时30分后")
        XCTAssertEqual(ForecastCopy.ticket([target], now: now), "已公告 · 预计 4小时30分后")
    }

    func testWithoutAnInstantItFallsBackToTheWindow() {
        let target = promised(open: 3 * 3600, close: 6 * 3600, target: nil, state: "upcoming")
        XCTAssertEqual(ForecastCopy.countdown(target, now: now), "6小时后")
        XCTAssertEqual(ForecastCopy.ticket([target], now: now), "已公告时段 · 3小时后")
    }

    func testStatesKeepTheirWording() {
        XCTAssertEqual(ForecastCopy.countdown(promised(open: -3600, close: 3600, target: 0, state: "inside_window"), now: now), "窗口进行中")
        XCTAssertEqual(ForecastCopy.countdown(promised(open: -7200, close: -3600, target: nil, state: "elapsed_awaiting_landing"), now: now), "已过 · 等待落地")
        XCTAssertEqual(ForecastCopy.ticket([], now: now), "暂无可倒计时的时段")
    }

    func testRetryNotesSayHowManyFailuresAndWhenTheNextTryIs() {
        let health = json("{\"failures\": 3, \"next_try_at\": \(stamp(1200))}")
        XCTAssertEqual(ForecastCopy.retry(health, now: now), "已连续失败 3 次，20分钟后再试")
        XCTAssertNil(ForecastCopy.retry(json("{\"failures\": 0}"), now: now))
        XCTAssertEqual(ForecastCopy.retry(json("{\"failures\": 1, \"next_try_at\": \(stamp(-5))}"), now: now), "已连续失败 1 次")
    }

    func testCopyForTheSitesOwnVocabulary() {
        XCTAssertEqual(ForecastCopy.landing("observed"), "已观测落地")
        XCTAssertEqual(ForecastCopy.landing("pending"), "待验证")
        XCTAssertNil(ForecastCopy.landing("unknown"))
        XCTAssertEqual(ForecastCopy.newsKind("banked"), "重置卡")
        XCTAssertEqual(ForecastCopy.newsKind("limit_change"), "limit_change")
        XCTAssertEqual(ForecastCopy.newsScope("paid plans"), "付费套餐")
        XCTAssertEqual(ForecastCopy.newsScope("affected users"), "受影响用户")
        XCTAssertEqual(ForecastCopy.newsScope("Pro, Max + Team"), "Pro, Max + Team")
        XCTAssertEqual(ForecastCopy.provider("claude"), "Claude")
        XCTAssertEqual(ForecastCopy.provider("gemini"), "Gemini")
        XCTAssertEqual(ForecastCopy.zone("America/Los_Angeles"), "太平洋时间")
    }

    func testPlainHTTPErrorsFromDeadTrackersReadAsSuch() {
        XCTAssertEqual(Catalog.reason("http_502"), "服务器返回 HTTP 502")
        XCTAssertEqual(Catalog.reason("http_429"), "请求过于频繁，稍后再试")
        XCTAssertEqual(Catalog.reason("http_teapot"), "http_teapot")
        XCTAssertFalse(Catalog.reason("claude_reset_cards_need_web_session").hasPrefix("claude_"))
    }

    // MARK: - reset cards

    private func card(_ type: String?, expires: TimeInterval?, extra: String = "") -> JSON {
        let kind = type.map { "\"reset_type\": \"\($0)\"," } ?? ""
        let expiry = expires.map { "\"expires_at\": \(stamp($0))," } ?? ""
        return json("{\(kind) \(expiry) \"status\": \"available\"\(extra)}")
    }

    func testKnownResetTypesGetNamesAndUnknownOnesKeepTheirOrdinal() {
        XCTAssertEqual(ResetCardCopy.title(for: card("full", expires: 1)), "完整重置")
        XCTAssertEqual(ResetCardCopy.title(for: card("Fable", expires: 1)), "Fable 重置")
        XCTAssertEqual(ResetCardCopy.title(for: card("five_hour", expires: 1)), "5 小时重置")
        XCTAssertEqual(ResetCardCopy.title(for: card("weekly", expires: 1)), "每周重置")
        XCTAssertNil(ResetCardCopy.title(for: card("hard", expires: 1)))
        XCTAssertNil(ResetCardCopy.title(for: card(nil, expires: 1)))
    }

    func testCardsOfOneTypeAndExpiryShareAChip() {
        let day = 5 * 86400.0
        let groups = ResetCardCopy.groups([card("fable", expires: day), card("fable", expires: day), card("full", expires: 2 * day)])
        XCTAssertEqual(groups.map(\.title), ["Fable 重置", "完整重置"])
        XCTAssertEqual(groups.map(\.count), [2, 1])
        XCTAssertEqual(groups.map(\.position), [1, 3])
    }

    func testCardsOfOneTypeWithDifferentExpiriesStaySeparate() {
        let groups = ResetCardCopy.groups([card("fable", expires: 1000), card("fable", expires: 2000)])
        XCTAssertEqual(groups.map(\.count), [1, 1])
    }

    func testUnrecognisedCardsAreNeverMergedSoCodexKeepsItsOrdinals() {
        let groups = ResetCardCopy.groups([card(nil, expires: 1000), card(nil, expires: 1000), card("hard", expires: 1000)])
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups.map(\.position), [1, 2, 3])
        XCTAssertTrue(groups.allSatisfy { $0.title == nil && $0.count == 1 })
    }

    func testTheNoteSaysWhyACardCannotBeUsedFirst() {
        XCTAssertEqual(ResetCardCopy.note(for: card("full", expires: 1, extra: ", \"usable_now\": false, \"unavailable_reason\": \"cooldown\"")),
                       "暂不可用：cooldown")
        XCTAssertEqual(ResetCardCopy.note(for: card("full", expires: 1, extra: ", \"usable_now\": false")), "暂不可用")
        XCTAssertEqual(ResetCardCopy.note(for: card("full", expires: 1, extra: ", \"usable_now\": true, \"use_requires_limit\": true")), "触顶后可用")
        XCTAssertEqual(ResetCardCopy.note(for: card("fable", expires: 1, extra: ", \"gives_back_weekly\": true")), "回补周额度")
        XCTAssertNil(ResetCardCopy.note(for: card("full", expires: 1, extra: ", \"usable_now\": true, \"use_requires_limit\": false")))
    }

    func testExpiryIsSaidInTheRightUnit() {
        func left(_ seconds: TimeInterval) -> String { ResetCardCopy.remaining(now.addingTimeInterval(seconds), now: now) }
        XCTAssertEqual(left(8 * 86400 + 3600), "8 天后到期")
        XCTAssertEqual(left(20 * 3600), "20 小时后到期")
        XCTAssertEqual(left(1800), "1 小时内到期")
        XCTAssertEqual(left(-5), "已到期")
        XCTAssertEqual(ResetCardCopy.remaining(nil, now: now), "")
        XCTAssertTrue(ResetCardCopy.isUrgent(now.addingTimeInterval(6 * 86400), now: now))
        XCTAssertFalse(ResetCardCopy.isUrgent(now.addingTimeInterval(8 * 86400), now: now))
        XCTAssertFalse(ResetCardCopy.isUrgent(nil, now: now))
    }
}

/// 系统通知：Claude 的重置卡与 Codex 同一条到期规则；只有真正落地的重置才发「已记录落地」。
@MainActor
final class ResetAlertTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_153_100)

    private func snapshot(_ sources: String) throws -> Snapshot {
        Snapshot(try JSONDecoder().decode(JSON.self, from: Data("{\"schema_version\": 6, \"sources\": [\(sources)]}".utf8)))
    }

    private func claude(cards: String) -> String {
        """
        {"id": "claude", "scope": "account", "status": "available",
         "metrics": {"quota": {"status": "available", "value": [{"bucket": "five_hour", "remaining_percent": 80, "used_percent": 20}]},
                     "reset_cards": {"status": "available", "value": \(cards)}}}
        """
    }

    func testClaudeStoredResetsRaiseTheSameExpiryAlertAsCodex() throws {
        let soon = now.timeIntervalSince1970 + 20 * 3600
        let cards = """
        {"available_count": 3, "cards": [
          {"status": "available", "reset_type": "full", "expires_at": {"epoch_seconds": \(soon)}},
          {"status": "available", "reset_type": "fable", "expires_at": {"epoch_seconds": \(soon + 99 * 86400)}},
          {"status": "available", "reset_type": "fable", "expires_at": {"epoch_seconds": \(soon + 99 * 86400)}}]}
        """
        let alerts = Notifier.shared.alerts(try snapshot(claude(cards: cards)), threshold: 20, now: now)
        let card = alerts.filter { $0.key.hasPrefix("card|claude|") }
        XCTAssertEqual(card.map(\.key), ["card|claude|\(Int(soon))|1"])
        XCTAssertTrue(card[0].title.contains("Claude"))
        XCTAssertTrue(card[0].body.contains("当前共 3 张"))
    }

    func testNoStoredResetsMeansNoAlert() throws {
        let alerts = Notifier.shared.alerts(try snapshot(claude(cards: "{\"available_count\": 0, \"cards\": []}")), threshold: 20, now: now)
        XCTAssertTrue(alerts.filter { $0.key.hasPrefix("card|") }.isEmpty)
    }

    private func forecastSource(landing: String) -> String {
        let at = now.timeIntervalSince1970 - 3600
        return """
        {"id": "reset_forecast", "scope": "external_forecast", "status": "available",
         "metrics": {"reset_forecast": {"status": "available", "value": {"history_events": [
           {"post_id": "7", "kind": "reset", "confidence": "high", "landing": "\(landing)", "summary": "x", "sources": ["a"],
            "announced_at": {"epoch_seconds": \(at)}}]}}}}
        """
    }

    func testOnlyALandedResetIsAnnouncedAsLanded() throws {
        let landed = Notifier.shared.alerts(try snapshot(forecastSource(landing: "observed")), threshold: 20, now: now).map(\.key)
        XCTAssertTrue(landed.contains("tiboLanded|7"))
        for state in ["pending", "unknown"] {
            let keys = Notifier.shared.alerts(try snapshot(forecastSource(landing: state)), threshold: 20, now: now).map(\.key)
            XCTAssertFalse(keys.contains("tiboLanded|7"), state)
        }
    }
}
