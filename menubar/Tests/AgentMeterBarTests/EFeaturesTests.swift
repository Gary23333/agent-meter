import XCTest
@testable import AgentMeterBar

final class EFeaturesTests: XCTestCase {
    private func json(_ text: String) -> JSON {
        try! JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    func testClaudeQuotaDisplayRoundsAcrossTheHourAndMidnight() {
        let current = Date(timeIntervalSince1970: 1_794_474_599.785239)
        let weekly = Date(timeIntervalSince1970: 1_794_844_799.785268)

        XCTAssertEqual(Fmt.moment(current, now: current, roundedToMinute: true), "11月12日 17:10")
        XCTAssertEqual(Fmt.moment(weekly, now: current, roundedToMinute: true), "11月17日 00:00")
        XCTAssertEqual(Fmt.moment(weekly, now: current), "11月16日 23:59")
    }

    func testProjectsFeedDecoding() {
        let feed = ProjectsFeed(json("""
        {"projects":[{"project_path":"/a/b","tokens":100,"requests":2,
          "apps":{"codex":{"tokens":100,"requests":2}}},
          {"project_path":"/a/c","tokens":40,"requests":1,
          "apps":{"claude":{"tokens":40,"requests":1}}}],
         "attributed_tokens":140,"total_tokens":200,
         "unattributed":{"tokens":60,"by_app":{"claude":{"tokens":60}}},
         "source_gaps":[{"source":"opencode","reason":"opencode_db_not_found"}]}
        """))
        XCTAssertEqual(feed.items.count, 2)
        XCTAssertEqual(feed.items[0].path, "/a/b")
        XCTAssertEqual(feed.items[0].tokens, 100)
        XCTAssertEqual(feed.items[0].apps.first?.name, "codex")
        XCTAssertEqual(feed.attributed, 140)
        XCTAssertEqual(feed.unattributed, 60)
        XCTAssertEqual(feed.gaps.first?.source, "opencode")
    }

    func testProjectAliases() {
        let encoded = ProjectAliases.encode(["/a/b": "影片项目"])
        let decoded = ProjectAliases.decode(encoded)
        XCTAssertEqual(decoded["/a/b"], "影片项目")
        XCTAssertEqual(ProjectAliases.display("/a/b", aliases: decoded), "影片项目")
        XCTAssertEqual(ProjectAliases.display("/users/x/work/alpha", aliases: [:]), "alpha")
        // Blank aliases are dropped on decode.
        XCTAssertTrue(ProjectAliases.decode(#"{"p":"   "}"#).isEmpty)
        XCTAssertTrue(ProjectAliases.decode("not json").isEmpty)
    }

    func testPeriodReportDecoding() {
        let report = PeriodReport(json("""
        {"current":{"tokens":300,"cost_cny":"1.50","days_with_data":3},
         "previous":{"tokens":200,"cost_cny":"1.00"},
         "delta":{"tokens_pct":50.0,"cost_pct":50.0,"cache_hit_rate_change":0.12},
         "top_movers":[{"model":"glm-5.3-flash","tokens":300,"delta_tokens":100},
                       {"model":"mimo-v2.6-pro","tokens":0,"delta_tokens":-20}],
         "basis":"daily_rollup_base_price_no_peak_split",
         "sources_without_daily_detail":["mystery"]}
        """))
        XCTAssertEqual(report.currentTokens, 300)
        XCTAssertEqual(report.currentCost, 1.5, accuracy: 0.001)
        XCTAssertEqual(report.tokensPct, 50.0)
        XCTAssertEqual(report.movers.count, 2)
        XCTAssertEqual(report.movers[1].delta, -20)
        XCTAssertEqual(report.gaps, ["mystery"])
    }

    func testPeriodReportNullDelta() {
        let report = PeriodReport(json(#"{"current":{"tokens":5},"previous":{"tokens":0},"delta":{"tokens_pct":null}}"#))
        XCTAssertNil(report.tokensPct)
        XCTAssertNil(report.costPct)
        XCTAssertEqual(report.comparableDays, 0)
        XCTAssertEqual(report.comparableChange, "当前周期还没有已结束的自然日")
    }

    func testPeriodReportComparableDays() {
        let report = PeriodReport(json("""
        {"current":{"tokens":300},"previous":{"tokens":200},"delta":{},
         "comparable_days":2,"current_comparable_tokens":210,"previous_comparable_tokens":0,
         "comparable_basis":"completed_natural_days_excluding_today"}
        """))
        XCTAssertEqual(report.comparableDays, 2)
        XCTAssertEqual(report.comparableCurrent, 210)
        XCTAssertEqual(report.comparablePrevious, 0)
        XCTAssertEqual(report.comparableChange, "上期为 0 · 不计算增幅")

        let changed = PeriodReport(json("""
        {"comparable_days":3,"current_comparable_tokens":120,"previous_comparable_tokens":100}
        """))
        XCTAssertEqual(changed.comparableChange, "+20.0%")
    }

    func testAllTimeKeepsRemoteUsageAcrossTheBeijingCutoff() throws {
        let after = try XCTUnwrap(Fmt.parseDay("2026-12-02"))
        let snap = Snapshot(.object(["collected_at": .object(["epoch_seconds": .number(after.timeIntervalSince1970)])]))
        let stale = json(#"{"through_day":"2026-12-01","periods":{"all":{"device_count":2}}}"#)
        let current = json(#"{"through_day":"2026-12-02"}"#)

        XCTAssertFalse(LocalUsage.remoteProjectionMatchesSnapshotDay(stale, snapshot: snap))
        XCTAssertEqual(LocalUsage.remoteForSnapshot(stale, snapshot: snap, period: .all), stale)
        for period in [Period.today, .week, .month] {
            XCTAssertNil(LocalUsage.remoteForSnapshot(stale, snapshot: snap, period: period))
            XCTAssertEqual(LocalUsage.remoteForSnapshot(current, snapshot: snap, period: period), current)
        }
    }

    func testStatusFeedDecoding() {
        let feed = StatusFeed(json("""
        {"sources":[{"id":"codex","status":"stale","reason":"rpc_timeout",
                     "observed_at":{"display":"2026-11-09T04:00:00+08:00"},
                     "last_error":"rpc_timeout"}],
         "stale_sources":["codex"],"unpriced_models":["mystery-x"],
         "disabled_sources":["claude"],"low_resource_mode":true,
         "skipped_ledgers":["gemini"],"cache_ttl_seconds":360,
         "snapshot_at":{"display":"2026-11-09T04:00:00+08:00"},"served_from_cache":true}
        """))
        XCTAssertEqual(feed.rows.count, 1)
        XCTAssertEqual(feed.rows[0].status, "stale")
        XCTAssertEqual(feed.stale, ["codex"])
        XCTAssertEqual(feed.unpriced, ["mystery-x"])
        XCTAssertTrue(feed.lowResource)
        XCTAssertEqual(feed.skipped, ["gemini"])
        XCTAssertEqual(feed.ttl, 360)
        XCTAssertTrue(feed.fromCache)
    }

    func testStatusPrefersEffectiveCacheTTLWhenPresent() {
        let feed = StatusFeed(json(#"{"cache_ttl_seconds":120,"effective_cache_ttl_seconds":360}"#))
        XCTAssertEqual(feed.ttl, 360)
    }

    func testPriceEditorPreservesFractionalTariffs() {
        let row = PriceRow(pattern: "fixture", raw: json("""
        {"input":0.0145,"cache_read":"0.00087","cache_write":0.03,"output":2,"peak_multiplier":1.025}
        """))
        XCTAssertEqual(row.input, "0.0145")
        XCTAssertEqual(row.cacheRead, "0.00087")
        XCTAssertEqual(row.cacheWrite, "0.03")
        XCTAssertEqual(row.output, "2")
        XCTAssertEqual(row.peakMultiplier, "1.025")
        XCTAssertEqual(PriceRow(pattern: "").input, "")
    }

    func testPriceAndBindingRowsKeepDistinctIdentityWhileEditing() {
        var first = PriceRow(pattern: "")
        let second = PriceRow(pattern: "")
        let firstID = first.id
        XCTAssertNotEqual(firstID, second.id)
        first.pattern = "edited"
        XCTAssertEqual(first.id, firstID)
        XCTAssertEqual([first, second].filter { $0.id != firstID }.map(\.id), [second.id])

        var binding = ModelBindingRow(alias: "", target: "")
        let other = ModelBindingRow(alias: "", target: "")
        let bindingID = binding.id
        XCTAssertNotEqual(bindingID, other.id)
        binding.alias = "edited"
        XCTAssertEqual(binding.id, bindingID)
    }
}
