import XCTest
@testable import AgentMeterBar

final class CreditTokensTests: XCTestCase {
    private func report() -> CreditTokensReport {
        CreditTokensReport(json: CreditTokensPreview.demoJSON)
    }

    private func model(_ sku: String, in p: CreditPeriodData) -> CreditModelItem? {
        p.models.first { $0.sku == sku }
    }

    func testDemoReportParsesPeriodsModelsAndSummary() throws {
        let r = report()
        XCTAssertEqual(r.workbuddyStatus, "available")
        let all = try XCTUnwrap(r.periods["all"])
        XCTAssertEqual(all.models.count, 6)
        XCTAssertEqual(all.summary.paidCredits, "5509.65")
        XCTAssertEqual(all.summary.paidCreditsNum, 5509.65, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(all.summary.paidTokensPerCredit), 323776.9, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(all.summary.blendedTokensPerCredit), 411488.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(all.summary.paidCreditPer1MOverall), 3.0885, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(all.summary.blendedCreditPer1MOverall), 2.4302, accuracy: 1e-6)
        XCTAssertEqual(all.aux.requests, 117)
        XCTAssertEqual(all.aux.bySource.map(\.source), ["team_member", "generation_tool"])

        // 周期切换数据齐全（today 为空周期、7d 为真实子集）
        XCTAssertEqual(r.periods["today"]?.models.count, 0)
        XCTAssertEqual(r.periods["today"]?.summary.paidTokensPerCredit, nil)
        XCTAssertEqual(r.periods["today"]?.summary.paidCreditPer1MOverall, nil)
        XCTAssertEqual(r.periods["7d"]?.models.count, 1)
        XCTAssertEqual(r.periods["7d"]?.models.first?.formula.kind, "linear")
        XCTAssertEqual(r.otherTools.count, 2)
        XCTAssertEqual(r.otherTools.allSatisfy { !$0.convertible }, true)
        XCTAssertEqual(r.notes.count, 7)
    }

    func testNullRatiosStayNilAndNeverBecomeZero() throws {
        let all = try XCTUnwrap(report().periods["all"])
        let free = try XCTUnwrap(model("hy4free", in: all))
        XCTAssertEqual(free.kind, "free")
        XCTAssertNil(free.paid.tokensPerCredit)
        XCTAssertNil(free.paid.creditPer1MOverall)
        XCTAssertNil(free.blendedTokensPerCredit)
        XCTAssertNil(free.blendedCreditPer1MOverall)
        XCTAssertFalse(free.costSpread.hasAny)
        XCTAssertEqual(free.paid.creditsNum, 0)
        XCTAssertEqual(free.free.requests, 778)
        XCTAssertEqual(free.free.tokens, 148_518_547)
        XCTAssertEqual(free.free.originalCreditSum ?? 0, 201.1, accuracy: 1e-6)

        let byok = try XCTUnwrap(model("custom-local:ark-code-latest", in: all))
        XCTAssertEqual(byok.kind, "unknown_credit")
        XCTAssertNil(byok.paid.tokensPerCredit)
        XCTAssertEqual(byok.unknown.requests, 304)
        XCTAssertEqual(byok.unknown.tokens, 25_537_520)
        XCTAssertEqual(byok.unknown.byokRequests, 304)
        XCTAssertEqual(CreditTokensFormat.tokensPerCredit(nil), "—")

        // 混合 SKU（hy4-preview）：付费比值与摊薄比值不同，免费请求不丢失
        let mixed = try XCTUnwrap(model("hy4-preview", in: all))
        XCTAssertEqual(try XCTUnwrap(mixed.paid.tokensPerCredit), 88635.3, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(mixed.blendedTokensPerCredit), 250629.7, accuracy: 0.01)
        XCTAssertEqual(mixed.free.requests, 2090)
        XCTAssertEqual(mixed.free.tokens, 334_738_901)
        // 积分 / 百万 Token：综合均价与含免费摊薄均价（数值越低越省积分）
        let paidP = try XCTUnwrap(mixed.paid.creditPer1MOverall)
        let blendP = try XCTUnwrap(mixed.blendedCreditPer1MOverall)
        XCTAssertEqual(paidP, 11.2822, accuracy: 1e-4)
        XCTAssertEqual(blendP, 3.9899, accuracy: 1e-4)
        let saving = try XCTUnwrap(CreditTokensFormat.freeSavingsRatio(paid: paidP, blended: blendP))
        XCTAssertEqual(saving, (paidP - blendP) / paidP, accuracy: 1e-9)
        XCTAssertNil(CreditTokensFormat.freeSavingsRatio(paid: nil, blended: 2.0))
        XCTAssertNil(CreditTokensFormat.freeSavingsRatio(paid: 2.0, blended: 2.5))
    }

    func testSegmentedRegimeAndApproximateMonthlyChangesArePreserved() throws {
        let all = try XCTUnwrap(report().periods["all"])

        let seg = try XCTUnwrap(model("hy4std", in: all))
        XCTAssertEqual(seg.formula.kind, "segmented")
        let active = try XCTUnwrap(seg.formula.active)
        XCTAssertTrue(active.intervalOnly)
        XCTAssertEqual(try XCTUnwrap(active.tokensPerCredit.fresh), 5691, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(active.creditPer1M.fresh), 175.72, accuracy: 0.001)
        XCTAssertEqual(seg.formula.segments.count, 2)
        XCTAssertEqual(try XCTUnwrap(seg.formula.segments[0].fit?.creditPer1M.fresh), 142.86, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(seg.formula.segments[1].fit?.creditPer1M.fresh), 175.72, accuracy: 0.001)
        XCTAssertEqual(seg.monthly.count, 2)
        XCTAssertTrue(seg.monthly.allSatisfy { $0.fitReliable })
        XCTAssertEqual(try XCTUnwrap(seg.monthly[0].creditPer1MOverall), 9.2294, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(seg.monthly[1].creditPer1MOverall), 17.1354, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(seg.monthly[1].fitCreditPer1M.fresh), 175.72, accuracy: 0.001)

        let approx = try XCTUnwrap(model("deepseek-v4.1-flash", in: all))
        XCTAssertEqual(approx.formula.kind, "approximate")
        XCTAssertNil(approx.formula.active)
        XCTAssertEqual(try XCTUnwrap(approx.paid.creditPer1MOverall), 1.219, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(approx.spread.p50), 1_424_536, accuracy: 0.5)
        let cs = approx.costSpread
        XCTAssertEqual(try XCTUnwrap(cs.p25), 0.3949, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(cs.p50), 0.702, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(cs.p75), 1.5131, accuracy: 1e-4)
        XCTAssertTrue(try XCTUnwrap(cs.p25) < XCTUnwrap(cs.p50) && XCTUnwrap(cs.p50) < XCTUnwrap(cs.p75))
        XCTAssertEqual(approx.monthly.count, 4)
        let monthlyCosts = approx.monthly.compactMap { $0.creditPer1MOverall }
        XCTAssertEqual(monthlyCosts.count, 4)
        XCTAssertEqual(monthlyCosts[0], 0.8641, accuracy: 1e-4)
        XCTAssertEqual(monthlyCosts[1], 0.7127, accuracy: 1e-4)
        XCTAssertEqual(monthlyCosts[2], 2.302, accuracy: 1e-4)
        XCTAssertEqual(monthlyCosts[3], 3.386, accuracy: 1e-4)
        // 峰谷波动月份：综合均价有值，但不给不可靠的分项拟合单价
        for mo in approx.monthly {
            XCTAssertFalse(mo.fitReliable)
            XCTAssertFalse(mo.fitCreditPer1M.hasAny)
        }
        let costBadge = try XCTUnwrap(CreditTokensFormat.monthlyCostBadge(approx.monthly))
        XCTAssertTrue(costBadge.contains("↑"), costBadge)
        XCTAssertTrue(costBadge.contains("292%"), costBadge)
        // 旧口径 Token/积分 方向相反（下降表示每积分买到的 Token 变少）
        let tokenBadge = try XCTUnwrap(CreditTokensFormat.monthlyChangeBadge(approx.monthly))
        XCTAssertTrue(tokenBadge.contains("↓"), tokenBadge)
        XCTAssertTrue(tokenBadge.contains("74%"), tokenBadge)

        // 免费占比从 100% 到混合再到 100%，免费月比值为 nil 而非 0
        let hy4p = try XCTUnwrap(model("hy4-preview", in: all))
        XCTAssertEqual(hy4p.monthly.count, 3)
        XCTAssertNil(hy4p.monthly[0].paidTokensPerCredit)
        XCTAssertEqual(hy4p.monthly[0].pricingTag, "free_only")
        XCTAssertNotNil(hy4p.monthly[1].paidTokensPerCredit)
        XCTAssertNil(hy4p.monthly[2].paidTokensPerCredit)
    }

    func testFormatters() {
        XCTAssertEqual(CreditTokensFormat.tokensPerCredit(295124.6), "29.5 万")
        XCTAssertEqual(CreditTokensFormat.tokensPerCredit(88635.3), "8.86 万")
        XCTAssertEqual(CreditTokensFormat.tokensPerCredit(7000), Fmt.grouped(7000))
        XCTAssertEqual(CreditTokensFormat.tokensPerCredit(nil), "—")
        XCTAssertEqual(CreditTokensFormat.tokensPerCredit(0), "—")
        XCTAssertEqual(CreditTokensFormat.tokenCount(2_762_586_732), "27.63 亿")
        XCTAssertEqual(CreditTokensFormat.credits("6990.10"), "6,990.10")
        XCTAssertEqual(CreditTokensFormat.credits("0"), "0.00")
        XCTAssertEqual(CreditTokensFormat.credits(nil), "—")
        XCTAssertEqual(CreditTokensFormat.unitPrice(0.286), "0.286")
        XCTAssertEqual(CreditTokensFormat.unitPrice(142.857), "142.86")
        XCTAssertEqual(CreditTokensFormat.overallPrice(nil), "—")
        XCTAssertEqual(CreditTokensFormat.overallPrice(0), "—")
        XCTAssertEqual(CreditTokensFormat.overallPrice(0.8641), "0.864")
        XCTAssertEqual(CreditTokensFormat.overallPrice(11.2822), "11.28")
        XCTAssertEqual(CreditTokensFormat.overallPrice(142.86), "142.86")
        XCTAssertEqual(CreditTokensFormat.overallPrice(123.44), "123.44")
        XCTAssertEqual(CreditTokensFormat.overallPrice(1234.56), "1234.6")
        XCTAssertEqual(CreditTokensFormat.millionTokens(183_152_384), "183.15")
        XCTAssertEqual(CreditTokensFormat.millionTokens(1_321_333_504), "1,321.3")
        XCTAssertEqual(CreditTokensFormat.millionTokens(1_783_897_558), "1,783.9")
        XCTAssertEqual(CreditTokensFormat.millionTokens(608_109), "0.608")
        XCTAssertEqual(CreditTokensFormat.percent(0.9966), "99.7%")
        XCTAssertEqual(CreditTokensFormat.percent(1.0), "100%")
        XCTAssertEqual(CreditTokensFormat.percent(nil), "—")
        XCTAssertEqual(CreditTokensFormat.formulaBadge("segmented"), "分段变价")
        XCTAssertEqual(CreditTokensFormat.pricingTag("mixed_free_paid"), "付费+免费")
        XCTAssertEqual(CreditTokensFormat.auxSourceLabel("team_member"), "团队协作子成员")
    }

    func testTabRegistrationAndPetWhitelist() {
        XCTAssertEqual(Tab(rawValue: "credits"), .credits)
        XCTAssertEqual(Tab.credits.label, "积分对应")
        XCTAssertEqual(Tab.allCases.count, 8)
        XCTAssertEqual(Set(Tab.allCases.map(\.label)).count, Tab.allCases.count)
        XCTAssertTrue(PetAction.tabs.contains("credits"))
        XCTAssertEqual(PetAction.tabs, Set(Tab.allCases.map(\.rawValue)))
    }

    func testNoMonetaryKeysOrCurrencySymbolsInProjection() {
        func walk(_ j: JSON) {
            if case .object(let o) = j {
                for (k, v) in o {
                    let lk = k.lowercased()
                    XCTAssertFalse(lk.contains("cny") || lk.contains("usd") || lk == "cost" || lk == "price" || ((lk.contains("fx") || lk.contains("exchange")) && lk != "no_fx"),
                                   "unexpected monetary key: \(k)")
                    walk(v)
                }
            } else if case .array(let a) = j {
                a.forEach(walk)
            } else if case .string(let s) = j {
                XCTAssertFalse(s.contains("¥"))
            }
        }
        walk(CreditTokensPreview.demoJSON)
        XCTAssertEqual(CreditTokensPreview.demoJSON["currency_conversion"].bool, false)
    }
}
