import XCTest
@testable import AgentMeterBar

final class ReportTests: XCTestCase {
    private func json(_ text: String) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    private func snapshot(_ sources: String) throws -> Snapshot {
        Snapshot(try json("{\"sources\":\(sources)}"))
    }

    func testMixedSourcesConvertToSingleCurrencyAndPreserveReasoning() throws {
        let snap = try snapshot("""
        [{"id":"imported_history","scope":"local_imported_history","metrics":{
           "tokens":{"value":{"periods":{"7d":{"totals":{"total_tokens":100,"output":20,"requests":4},"groups":[{"app":"codex","model":"gpt-5.4","total_tokens":100,"output":20}]}}}},
           "cost":{"value":{"basis":"local_price_table","unit":"USD","periods":{"7d":{"amount":2,"models":{"gpt-5.4":2}}}}}}},
         {"id":"deepseek_harness","scope":"local_session_history","metrics":{
           "tokens":{"value":{"periods":{"7d":{"totals":{"total_tokens":50,"fresh_input":20,"output":10,"reasoning":20},"groups":[{"app":"dsh","model":"deepseek-v4","total_tokens":50,"reasoning":20,"peak":{"total_tokens":30},"offpeak":{"total_tokens":20}}]}}}},
           "cost":{"value":{"basis":"local_price_table","unit":"CNY","periods":{"7d":{"amount":3,"peak_models":{"deepseek-v4":2},"offpeak_models":{"deepseek-v4":1}}}}}}}]
        """)
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, period: .week, now: Date()))
        XCTAssertEqual(report.totalTokens, 150)
        XCTAssertEqual(report.output, 50)
        XCTAssertEqual(report.costAmount, 17.5)
        XCTAssertEqual(report.costUnit, "CNY")
        XCTAssertFalse(report.costText.contains(" + "))
        XCTAssertFalse(report.costText.contains("$"))
        XCTAssertEqual(Fmt.moneyTotal(["USD": 2, "CNY": 3]), 17.5)
        XCTAssertEqual(Fmt.usd(2), Fmt.amount(14.5, unit: "CNY"))
        XCTAssertEqual(report.deepseek.totalTokens, 50)
        XCTAssertEqual(report.deepseek.peakCosts["CNY"], 2)
        XCTAssertEqual(report.deepseek.offpeakCosts["CNY"], 1)
        XCTAssertTrue(report.sourceNote.contains("历史导入"))
    }

    func testSharedImportedModelCostsBelongToEachApp() throws {
        let snap = try snapshot("""
        [{"id":"imported_history","scope":"local_imported_history","metrics":{
          "tokens":{"value":{"periods":{"7d":{"totals":{"total_tokens":15},"groups":[
            {"app":"codex","model":"shared","total_tokens":10},{"app":"claude","model":"shared","total_tokens":5}]}}}},
          "cost":{"value":{"basis":"local_price_table","unit":"CNY","periods":{"7d":{"amount":"3","models":{"shared":"3"},
            "app_models":{"codex":{"shared":"2"},"claude":{"shared":"1"}}}}}}}}]
        """)
        let data = try XCTUnwrap(LocalUsage.merged(snapshot: snap, period: .week))
        XCTAssertEqual(data["groups"].array.map { LocalUsage.groupCost($0, data: data)["CNY"] }, [2, 1])
        XCTAssertEqual(Catalog.applicationID("codex_images"), "codex")
        XCTAssertEqual(Catalog.applicationID("kimi_chat"), "kimi_desktop")
    }

    func testShareReportUsesMergedTokensRequestsAndRankings() throws {
        let snap = try snapshot("""
        [{"id":"codex","scope":"local_session_history","metrics":{
           "tokens":{"value":{"periods":{"7d":{"totals":{"total_tokens":100,"requests":4,"fresh_input":60,"cache_read":40},
             "groups":[{"app":"codex","model":"gpt-5.4","total_tokens":100,"requests":4}]}}}},
           "cost":{"value":{"basis":"local_price_table","unit":"CNY","periods":{"7d":{"amount":2,"models":{"gpt-5.4":2}}}}}}}]
        """)
        let remote = try json("""
        {"device_count":2,"periods":{"7d":{
          "totals":{"total_tokens":80,"requests":3,"fresh_input":20,"cache_read":30,"output":20,"reasoning":10},
          "groups":[{"app":"codex","model":"openai/gpt-5-4","total_tokens":30,"requests":1},
                    {"app":"dsh","model":"deepseek-v4","total_tokens":50,"requests":2,"reasoning":10}],
          "device_count":2,"cost":{"unit":"CNY","amount":3,"models":{"openai/gpt-5-4":1,"deepseek-v4":2},
            "app_models":{"codex":{"openai/gpt-5-4":1},"dsh":{"deepseek-v4":2}},"unmatched_models":["unpriced-model"]}}}}
        """)
        let data = try XCTUnwrap(LocalUsage.mergedAll(snapshot: snap, remote: remote, period: .week))
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .week, now: Date()))
        XCTAssertEqual(report.totalTokens, data["totals"]["total_tokens"].double)
        XCTAssertEqual(report.totalTokens, 180)
        XCTAssertEqual(report.requests, 7)
        XCTAssertEqual(report.output, 30)
        XCTAssertEqual(report.cacheHitRate, 70.0 / 150.0)
        XCTAssertEqual(report.costAmount, 5)
        XCTAssertEqual(report.apps.map(\.tokens), [130, 50])
        XCTAssertEqual(report.apps.first?.requests, 5)
        XCTAssertEqual(report.models.map(\.tokens), [130, 50])
        XCTAssertEqual(report.models.first?.cost, Fmt.amount(3, unit: "CNY"))
        XCTAssertEqual(report.deepseek.totalTokens, 50)
        XCTAssertEqual(report.deepseek.offpeakTokens, 0)
        XCTAssertEqual(report.deepseek.offpeakCosts["CNY"], 2)
        XCTAssertEqual(report.unpricedModels, ["unpriced-model"])
        XCTAssertEqual(report.scopeLabel, "全部设备")
        XCTAssertEqual(report.shareSourceLabel, "含已同步设备记录")
        XCTAssertTrue(report.sourceNote.contains("本机与已同步设备"))
        XCTAssertNil(ReportData.build(snapshot: snap, remote: remote, period: .today, now: Date()))
    }

    func testRestoredUsageAddsDeltaWithoutBecomingARemoteDevice() throws {
        let snap = Snapshot(try json("""
        {"application_usage":{"codex":{"all":{"total_tokens":100,"requests":2}}},"sources":[]}
        """))
        let restored = try json("""
        {"periods":{"all":{"totals":{"total_tokens":60,"requests":1,"unclassified":60},
          "groups":[{"app":"codex","model":"gpt-5.4","total_tokens":60,"requests":1,"unclassified":60}]}}}
        """)
        let data = try XCTUnwrap(LocalUsage.mergedAll(snapshot: snap, remote: nil, restored: restored, period: .all))
        XCTAssertEqual(data["totals"]["total_tokens"].double, 60)
        XCTAssertEqual(data["restored_tokens"].double, 60)
        XCTAssertNil(data["remote_devices"].double)
        XCTAssertEqual(LocalUsage.appTotals(snap, restored: restored, period: .all)["codex"]?.tokens, 160)
        XCTAssertEqual(LocalUsage.appTotals(snap, restored: restored, period: .all)["codex"]?.requests, 3)
    }

    func testRestoredImagesJoinLocalAndRemoteWithoutCallCountInference() throws {
        let snap = try snapshot("""
        [{"id":"codex","metrics":{"image_generation":{"status":"available","value":{"currency":"USD",
          "call_counts_available":true,"periods":{"all":{"images":8,"calls":4,"estimated_cost":"0.4"}}}}}}]
        """)
        let restored = try json("""
        {"periods":{"all":{"images":{"count":2,"cost":{"unit":"USD","amount":0.1}}}}}
        """)
        let usage = try XCTUnwrap(LocalUsage.imageUsage(snapshot: snap, remote: nil, restored: restored, period: .all))
        XCTAssertEqual(usage.images, 10)
        XCTAssertEqual(usage.restoredImages, 2)
        XCTAssertNil(usage.calls)
        XCTAssertEqual(usage.costs["USD"], 0.5)
        XCTAssertTrue(usage.estimateBasis.contains("恢复历史"))
    }

    func testRemoteOnlyUsageProducesShareReport() throws {
        let snap = try snapshot("[]")
        let remote = try json("""
        {"periods":{"all":{"totals":{"total_tokens":42,"requests":2},"device_count":1,
          "groups":[{"app":"codex","model":"gpt-5.4","total_tokens":42,"requests":2}]}}}
        """)
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .all, now: Date()))
        XCTAssertTrue(report.hasTokenUsage)
        XCTAssertEqual(report.totalTokens, 42)
        XCTAssertEqual(report.apps.first?.id, "codex")
        XCTAssertEqual(report.costText, "—")
        XCTAssertTrue(report.dateRange.hasPrefix("全部历史"))
        XCTAssertTrue(report.sourceNote.contains("其他设备的同步记录"))
    }

    func testReportCombinesSyncedImagesAndEstimatesWithoutAssumingCallCounts() throws {
        let snap = try snapshot("""
        [{"id":"codex","metrics":{"image_generation":{"status":"available","value":{"currency":"USD",
          "call_counts_available":true,"periods":{"7d":{"images":8,"calls":4,"estimated_cost":"0.4"}}}}}}]
        """)
        let remote = try json("""
        {"device_count":0,"periods":{"7d":{"images":{"count":3,"cost":{"unit":"CNY","amount":2}}}}}
        """)
        let localReport = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .week,
                                                        scope: .local, now: Date()))
        XCTAssertEqual(localReport.imageUsage?.calls, 4)
        XCTAssertEqual(localReport.imageUsage?.images, 8)
        XCTAssertEqual(localReport.scopeLabel, "本机消耗")
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .week, now: Date()))
        XCTAssertFalse(report.hasTokenUsage)
        XCTAssertEqual(report.imageUsage?.images, 11)
        XCTAssertEqual(report.imageUsage?.costs, ["USD": 0.4, "CNY": 2])
        XCTAssertNil(report.imageUsage?.calls)
        XCTAssertTrue(report.hasSyncedUsage)
        let remoteOnly = try XCTUnwrap(ReportData.build(snapshot: try snapshot("[]"), remote: remote, period: .week, now: Date()))
        XCTAssertEqual(remoteOnly.imageUsage?.images, 3)
        XCTAssertTrue(remoteOnly.sourceNote.contains("其他设备的同步记录"))
    }

    func testImageOnlyReportAndUnknownCalls() throws {
        let snap = try snapshot("""
        [{"id":"codex","metrics":{"image_generation":{"status":"partial","value":{"currency":"USD","quality_assumption":"high","call_counts_available":false,"periods":{"7d":{"images":8,"calls":0,"estimated_cost":"0.4"}}}}}}]
        """)
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, period: .week, now: Date()))
        XCTAssertEqual(report.imageUsage?.images, 8)
        XCTAssertNil(report.imageUsage?.calls)
        XCTAssertEqual(report.totalTokens, 0)
        XCTAssertFalse(report.hasTokenUsage)
        XCTAssertEqual(report.costText, "—")
        XCTAssertTrue(report.sourceNote.contains("本机记录"))
        XCTAssertTrue(report.imageUsage?.partial == true)
    }

    func testEmptySnapshotHasNoReport() throws {
        XCTAssertNil(ReportData.build(snapshot: try snapshot("[]"), period: .today, now: Date()))
    }

    func testRemoteAndLocalApplicationAliasesMergeAndLocalScopeExcludesPeer() throws {
        let snap = try snapshot("""
        [{"id":"dsh","metrics":{"tokens":{"value":{"periods":{"7d":{"totals":{"total_tokens":15},
           "groups":[{"app":"dsh","model":"deepseek-v3","total_tokens":15}]}}}}}}]
        """)
        let remote = try json("""
        {"periods":{"7d":{"totals":{"total_tokens":25},"device_count":1,
          "groups":[{"app":"deepseek_harness","model":"deepseek-v3","total_tokens":25}],
          "unmatched_models":["deepseek-v3"]}}}
        """)
        let all = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .week, now: Date()))
        let local = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .week,
                                                   scope: .local, now: Date()))
        XCTAssertEqual(all.apps.map(\.id), ["deepseek_harness"])
        XCTAssertEqual(all.models.map(\.tokens), [40])
        XCTAssertEqual(all.unpricedModels, ["deepseek-v3"])
        XCTAssertEqual(local.totalTokens, 15)
        XCTAssertEqual(local.scopeLabel, "本机消耗")
        XCTAssertFalse(local.hasSyncedUsage)
    }

    func testLegacyRestoredAndRemoteCalendarWindowsStaySeparate() throws {
        let snap = Snapshot(try json("""
        {"restored_from_disk":true,"collected_at":{"epoch_seconds":1796058000},
         "sources":[{"id":"codex","metrics":{"tokens":{"value":{"periods":{
           "7d":{"totals":{"total_tokens":15},"groups":[]}}}}}}]}
        """))
        let remote = try json("""
        {"periods":{"7d":{"totals":{"total_tokens":25},"device_count":1,"groups":[]}}}
        """)
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .week, now: Date()))
        XCTAssertEqual(report.totalTokens, 15)
        XCTAssertTrue(report.restoredLegacyWindow)
        XCTAssertEqual(report.coverageIssue, .unalignedWindow)
        XCTAssertEqual(report.scopeLabel, "本机 · 云端待汇总")
        XCTAssertEqual(report.shareSourceLabel, "等待云端统计周期对齐")
        XCTAssertTrue(report.sourceNote.contains(report.shareSourceLabel))
        XCTAssertEqual(report.usageThrough, snap.collectedAt)
    }

    func testInitialSyncHistoryLoadIsDisclosedInShare() throws {
        let snap = try snapshot("""
        [{"id":"codex","metrics":{"tokens":{"value":{"periods":{
           "today":{"totals":{"total_tokens":15},"groups":[]}}}}}}]
        """)
        let pending = try XCTUnwrap(ReportData.build(snapshot: snap, period: .today,
                                                        syncHistoryPending: true, now: Date()))
        XCTAssertEqual(pending.totalTokens, 15)
        XCTAssertEqual(pending.coverageIssue, .awaitingHistory)
        XCTAssertEqual(pending.scopeLabel, "本机 · 云端待汇总")
        XCTAssertEqual(pending.shareSourceLabel, "等待读取云端设备记录")
        let loaded = try XCTUnwrap(ReportData.build(snapshot: snap, remote: .null, period: .today, now: Date()))
        XCTAssertNil(loaded.coverageIssue)
        XCTAssertEqual(loaded.shareSourceLabel, "数据来自本机账本")
    }

    func testAllHistoryShareUsesTheLaterIncludedDay() throws {
        let snap = Snapshot(try json("""
        {"collected_at":{"epoch_seconds":1796058000},"sources":[{"id":"codex","metrics":{"tokens":{
           "value":{"periods":{"all":{"totals":{"total_tokens":15},"groups":[]}}}}}}]}
        """))
        let remote = try json("""
        {"through_day":"2026-12-02","periods":{"all":{"through_day":"2026-12-03",
          "totals":{"total_tokens":25},"device_count":1,"groups":[]}}}
        """)
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, remote: remote, period: .all, now: Date()))
        XCTAssertEqual(report.totalTokens, 40)
        XCTAssertNil(report.coverageIssue)
        XCTAssertEqual(report.dateRange, "全部历史 · 截至 2026.12.03")
    }

    func testRemotePreviewDisclosesPendingLocalSnapshot() throws {
        let remote = try json("""
        {"periods":{"all":{"totals":{"total_tokens":25},"device_count":1,"groups":[]}}}
        """)
        let report = try XCTUnwrap(ReportData.build(snapshot: try snapshot("[]"), remote: remote, period: .all,
                                                    localPending: true, now: Date()))
        XCTAssertEqual(report.totalTokens, 25)
        XCTAssertEqual(report.coverageIssue, .awaitingLocal)
        XCTAssertEqual(report.scopeLabel, "云端 · 本机待汇总")
        XCTAssertEqual(report.shareSourceLabel, "本机用量待读取")
    }

    func testMergedCacheReusesOnlyCurrentSnapshotPeriods() throws {
        let first = try snapshot("[]")
        let second = try snapshot("[]")
        let cache = LocalUsageMergedCache()
        let value: JSON = .object(["totals": .object(["total_tokens": .number(42)])])

        XCTAssertEqual(cache.value(for: first, period: .today) { value }, value)
        XCTAssertEqual(cache.value(for: first, period: .today) { .null }, value)
        XCTAssertEqual(cache.computations, 1)
        XCTAssertEqual(cache.value(for: first, period: .month) { value }, value)
        XCTAssertEqual(cache.computations, 2)
        XCTAssertEqual(cache.value(for: second, period: .today) { .null }, .null)
        XCTAssertEqual(cache.computations, 3)
        XCTAssertEqual(cache.value(for: second, period: .today) { value }, .null)
        XCTAssertEqual(cache.computations, 3, "Empty projections should be cached too")
    }

    func testDateRangeUsesBeijingCalendar() throws {
        let snap = try snapshot("""
        [{"id":"kimi","metrics":{"tokens":{"value":{"periods":{"7d":{"totals":{},"groups":[]}}}}}}]
        """)
        let now = ISO8601DateFormatter().date(from: "2026-10-29T17:00:00Z")!
        let report = try XCTUnwrap(ReportData.build(snapshot: snap, period: .week, now: now))
        XCTAssertEqual(report.dateRange, "2026.10.24 — 2026.10.30")
    }
}
