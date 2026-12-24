import XCTest
@testable import AgentMeterBar

final class YearSummaryTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("year-summary-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    @discardableResult
    private func write(_ relative: String, _ text: String) throws -> URL {
        let url = tmp.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func json(_ text: String) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    private func shanghai(_ year: Int, _ month: Int, _ day: Int,
                          _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                  hour: hour, minute: minute, second: second))!
    }

    // MARK: 可用期与文案

    func testAvailabilityWindowUsesShanghaiCalendarAndCopy() {
        XCTAssertEqual(YearSummaryRules.year, 2026)
        XCTAssertEqual(YearSummaryRules.title, "2026 年终总结")
        XCTAssertEqual(YearSummaryRules.menuTitle, "2026 年终总结…")
        XCTAssertEqual(YearSummaryRules.dateRange, "2026.01.01 – 12.31")
        XCTAssertEqual(YearSummaryRules.exportFilename(), "AgentMeter-2026年终总结.html")
        XCTAssertEqual(YearSummaryRules.exportFilename(year: 2025), "AgentMeter-2025年终总结.html")
        XCTAssertEqual(YearSummaryRules.shareCardFilename(), "AgentMeter-2026年度分享卡.png")
        XCTAssertEqual(YearSummaryRules.shareCardFilename(year: 2025), "AgentMeter-2025年度分享卡.png")
        XCTAssertEqual(YearSummaryRules.shareCardSaveTitle(), "保存 2026 年度分享卡")
        XCTAssertEqual(YearSummaryRules.entrySubtitle, "全年用量 · 费用 · 奖章卡牌")
        XCTAssertEqual(YearSummaryRules.entryAction, "查看年度报告")

        XCTAssertTrue(YearSummaryRules.isAvailable(at: shanghai(2026, 1, 1)))
        XCTAssertTrue(YearSummaryRules.isAvailable(at: shanghai(2026, 12, 15)))
        XCTAssertFalse(YearSummaryRules.isAvailable(at: shanghai(2025, 12, 31, 23, 59, 59)))
        XCTAssertTrue(YearSummaryRules.isAvailable(at: shanghai(2027, 1, 31, 23, 59, 59)))
        XCTAssertFalse(YearSummaryRules.isAvailable(at: shanghai(2027, 2, 1)))

        // 同一时刻在 UTC 还是 1 月 31 日，但北京时间已过 2 月 1 日 00:00:00。
        let formatter = ISO8601DateFormatter()
        XCTAssertFalse(YearSummaryRules.isAvailable(at: formatter.date(from: "2027-01-31T16:00:00Z")!))
        XCTAssertTrue(YearSummaryRules.isAvailable(at: formatter.date(from: "2027-01-31T15:59:59Z")!))
    }

    func testPayloadReadsSubtitleYearAndEmptyState() throws {
        let payload = YearSummaryPayload(try json("""
        {"year":2026,"through_day":"2026-12-23","totals":{"tokens":1200,"requests":5,"active_days":3}}
        """))
        XCTAssertEqual(payload.year, 2026)
        XCTAssertEqual(payload.throughDay, "2026-12-23")
        XCTAssertEqual(payload.subtitle, "2026.01.01 – 12.31 · 数据截至 2026-12-23")
        XCTAssertEqual(payload.exportFilename, "AgentMeter-2026年终总结.html")
        XCTAssertFalse(payload.isEmpty)

        let empty = YearSummaryPayload(try json("""
        {"year":2026,"through_day":"2026-12-23","totals":{"tokens":0,"requests":0,"images":0,"active_days":0}}
        """))
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.subtitle, "2026.01.01 – 12.31 · 数据截至 2026-12-23")

        XCTAssertTrue(YearSummaryPayload(.null).isEmpty)
        XCTAssertNil(YearSummaryPayload(.null).throughDay)
        XCTAssertEqual(YearSummaryPayload(.null).year, YearSummaryRules.year)
        XCTAssertEqual(YearSummaryPayload(try json(#"{"year":2025}"#)).exportFilename, "AgentMeter-2025年终总结.html")
    }

    // MARK: 分享卡保存桥

    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02])
    private let defaultShareName = "AgentMeter-2026年度分享卡.png"

    func testShareCardParsesValidPNGAndSanitizesFileName() throws {
        let base64 = pngBytes.base64EncodedString()
        let body: [String: Any] = [
            "type": "saveShareCard",
            "fileName": "AgentMeter-2026年度分享卡.png",
            "pngBase64": base64
        ]
        let result = try XCTUnwrap(YearSummaryShareCard.parse(body: body))
        guard case .success(let message) = result else {
            return XCTFail("合法分享卡应解析成功：\(result)")
        }
        XCTAssertEqual(message.data, pngBytes)
        XCTAssertEqual(message.fileName, "AgentMeter-2026年度分享卡.png")

        func parseName(_ raw: String?) -> String? {
            var body: [String: Any] = ["type": "saveShareCard", "pngBase64": base64]
            if let raw { body["fileName"] = raw }
            guard let result = YearSummaryShareCard.parse(body: body),
                  case .success(let message) = result else { return nil }
            return message.fileName
        }
        XCTAssertEqual(parseName("../evil.png"), "evil.png")
        XCTAssertEqual(parseName("dir/sub/card.png"), "card.png")
        XCTAssertEqual(parseName("a\\b\\note.png"), "note.png")
        XCTAssertEqual(parseName("evil\u{0000}\nname.png"), "evilname.png")
        XCTAssertEqual(parseName("  padded.png  "), "padded.png")
        XCTAssertEqual(parseName("UPPER.PNG"), "UPPER.png")
        XCTAssertEqual(parseName("photo.jpg"), defaultShareName, "非 png 扩展名回退默认名")
        XCTAssertEqual(parseName("no-extension"), defaultShareName)
        XCTAssertEqual(parseName(".png"), defaultShareName)
        XCTAssertEqual(parseName("   "), defaultShareName)
        XCTAssertEqual(parseName(nil), defaultShareName)

        let longName = String(repeating: "a", count: 200) + ".png"
        let truncated = try XCTUnwrap(parseName(longName))
        XCTAssertEqual(truncated.count, YearSummaryShareCard.maxFileNameLength)
        XCTAssertTrue(truncated.hasSuffix(".png"))
        XCTAssertEqual(YearSummaryShareCard.sanitizeFileName("evil.png", year: 2025), "evil.png")
        XCTAssertEqual(YearSummaryShareCard.sanitizeFileName("evil.jpg", year: 2025), "AgentMeter-2025年度分享卡.png")
    }

    func testShareCardRejectsInvalidPayloadAndIgnoresOtherMessages() throws {
        func failure(_ body: Any) -> YearSummaryShareCard.ParseError? {
            guard let result = YearSummaryShareCard.parse(body: body) else { return nil }
            guard case .failure(let error) = result else { return nil }
            return error
        }
        XCTAssertEqual(failure(["type": "saveShareCard", "fileName": "a.png", "pngBase64": "!!!not-base64!!!"]), .invalidBase64)
        XCTAssertEqual(failure(["type": "saveShareCard", "fileName": "a.png", "pngBase64": ""]), .emptyData)
        XCTAssertEqual(failure(["type": "saveShareCard", "fileName": "a.png", "pngBase64": "  \n "]), .emptyData)
        XCTAssertEqual(failure(["type": "saveShareCard", "fileName": "a.png"]), .emptyData)
        XCTAssertEqual(failure(["type": "saveShareCard", "fileName": "a.png", "pngBase64": 123]), .emptyData)
        let notPNG = Data("hello".utf8).base64EncodedString()
        XCTAssertEqual(failure(["type": "saveShareCard", "fileName": "a.png", "pngBase64": notPNG]), .notPNG)

        XCTAssertNil(YearSummaryShareCard.parse(body: ["type": "somethingElse", "pngBase64": pngBytes.base64EncodedString()]))
        XCTAssertNil(YearSummaryShareCard.parse(body: ["pngBase64": pngBytes.base64EncodedString()]))
        XCTAssertNil(YearSummaryShareCard.parse(body: "garbage"))
        XCTAssertNil(YearSummaryShareCard.parse(body: [1, 2, 3]))
        XCTAssertNil(YearSummaryShareCard.parse(body: NSNumber(value: 1)))
    }

    // MARK: 资源定位

    func testResourceRootPrefersBundleThenHomeThenSourceTree() throws {
        let resources = tmp.appendingPathComponent("App/Contents/Resources")
        try write("App/Contents/Resources/YearSummary/index.html", "<html></html>")
        let bundled = try XCTUnwrap(YearSummaryResources.locate(bundleResources: resources, executable: nil, environment: [:]))
        XCTAssertEqual(bundled.path, resources.appendingPathComponent("YearSummary").path)

        let home = tmp.appendingPathComponent("home")
        try write("home/year-summary/index.html", "<html></html>")
        let fromEnv = try XCTUnwrap(YearSummaryResources.locate(bundleResources: resources, executable: nil,
                                                                environment: ["AGENT_METER_HOME": home.path]))
        XCTAssertEqual(fromEnv.path, resources.appendingPathComponent("YearSummary").path, "打包资源优先于开发目录")
        let envOnly = try XCTUnwrap(YearSummaryResources.locate(bundleResources: tmp.appendingPathComponent("EmptyResources"),
                                                                executable: nil,
                                                                environment: ["AGENT_METER_HOME": home.path]))
        XCTAssertEqual(envOnly.path, home.appendingPathComponent("year-summary").path)

        let checkout = tmp.appendingPathComponent("checkout")
        try write("checkout/year-summary/index.html", "<html></html>")
        let executable = checkout.appendingPathComponent("menubar/.build/debug/AgentMeterBar")
        let fromSource = try XCTUnwrap(YearSummaryResources.locate(bundleResources: tmp.appendingPathComponent("EmptyResources"),
                                                                   executable: executable, environment: [:]))
        XCTAssertEqual(fromSource.path, checkout.appendingPathComponent("year-summary").path)
    }

    func testResourceRootReturnsNilWhenEveryLocationIsMissing() throws {
        let empty = tmp.appendingPathComponent("empty")
        let executable = empty.appendingPathComponent("menubar/.build/debug/AgentMeterBar")
        XCTAssertNil(YearSummaryResources.locate(bundleResources: tmp.appendingPathComponent("no-resources"),
                                                 executable: executable, environment: [:]))
    }

    // MARK: 单文件组装

    private let template = """
    <!doctype html>
    <html><head>
    <link rel="stylesheet" href="./style.css">
    </head><body>
    <div id="app"></div>
    <script src="./vendor/three.global.js"></script>
    <script src="./app.js"></script>
    <script id="year-data" type="application/json">/*__YEAR_DATA__*/</script>
    </body></html>
    """

    func testAssemblyInlinesEveryResourceAndLeavesNoExternalReferences() throws {
        let style = "body::after { content: \"$& $1\"; }"
        let three = "window.THREE = { ok: true };"
        let app = "console.log('$&');"
        let data: JSON = .object([
            "year": .number(2026),
            "through_day": .string("2026-12-23"),
            "note": .string("</script>\u{2028}\u{2029}&<>")
        ])
        let html = try YearSummaryHTML.assemble(template: template, style: style, three: three, app: app, data: data)

        XCTAssertTrue(html.contains("<style>\n\(style)\n</style>"))
        XCTAssertTrue(html.contains("<script>\n\(three)\n</script>"))
        XCTAssertTrue(html.contains("<script>\n\(app)\n</script>"))
        XCTAssertTrue(html.contains(#""note":"\u003c/script\u003e\u2028\u2029\u0026\u003c\u003e""#))
        XCTAssertFalse(html.contains("\"note\":\"</script>\""))
        XCTAssertFalse(html.contains("\u{2028}"))
        XCTAssertFalse(html.contains("\u{2029}"))
        XCTAssertFalse(html.contains("/*__YEAR_DATA__*/"))
        // 内联代码里的 `$` 按字面保留，不被当成替换模板。
        XCTAssertTrue(html.contains("$& $1"))
        XCTAssertTrue(html.contains("console.log('$&');"))
        for external in ["./style.css", "./app.js", "./vendor/", "http"] {
            XCTAssertFalse(html.contains(external), external)
        }
    }

    func testAssemblyThrowsWhenAnyMarkerIsMissing() throws {
        let data: JSON = .object(["year": .number(2026)])
        let cases: [(String, String)] = [
            (YearSummaryHTML.styleMarker, "style"),
            (YearSummaryHTML.threeMarker, "three"),
            (YearSummaryHTML.appMarker, "app"),
            (YearSummaryHTML.dataMarker, "data")
        ]
        for (marker, name) in cases {
            let broken = template.replacingOccurrences(of: marker, with: "")
            XCTAssertThrowsError(try YearSummaryHTML.assemble(template: broken, style: "s", three: "t", app: "a", data: data), name) { error in
                XCTAssertEqual(error as? YearSummaryHTML.AssemblyError, .missingMarker(marker), name)
            }
        }
    }

    func testAssemblyFromDirectoryReadsAllFilesAndReportsMissingOnes() throws {
        let dir = tmp.appendingPathComponent("year-summary")
        try write("year-summary/index.html", template)
        try write("year-summary/style.css", "body { color: red; }")
        try write("year-summary/vendor/three.global.js", "window.THREE = {};")
        try write("year-summary/app.js", "console.log(1);")
        let data: JSON = .object(["year": .number(2026), "through_day": .string("2026-12-23")])

        let html = try YearSummaryHTML.assemble(root: dir, data: data)
        XCTAssertTrue(html.contains("body { color: red; }"))
        XCTAssertTrue(html.contains("window.THREE = {};"))
        XCTAssertTrue(html.contains("console.log(1);"))
        XCTAssertTrue(html.contains(#""through_day":"2026-12-23""#))
        XCTAssertFalse(html.contains("./style.css"))

        try FileManager.default.removeItem(at: dir.appendingPathComponent("style.css"))
        XCTAssertThrowsError(try YearSummaryHTML.assemble(root: dir, data: data)) { error in
            XCTAssertEqual(error as? YearSummaryHTML.AssemblyError, .missingFile("style.css"))
        }
    }

    // MARK: 后端地址

    func testYearSummaryURLKeepsQueryOutOfThePath() throws {
        let base = URL(string: "http://127.0.0.1:8769")!
        let url = try XCTUnwrap(BackendClient.yearSummaryURL(base: base, year: 2026))
        XCTAssertEqual(url.absoluteString, "http://127.0.0.1:8769/v1/year-summary?year=2026")
        XCTAssertEqual(url.path, "/v1/year-summary")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "year", value: "2026")])
        XCTAssertFalse(url.absoluteString.contains("%3F"))
    }
}
