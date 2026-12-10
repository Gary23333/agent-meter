import WebKit
import XCTest
@testable import AgentMeterBar

/// Uses a random, empty test store only; never opens or deletes a user's login store.
final class WebsiteStoreCleanupTests: XCTestCase {
    @MainActor
    func testPersistentStoreAndCookiesCanBeRemovedByIdentifier() async throws {
        let identifier = UUID()
        var store: WKWebsiteDataStore? = WKWebsiteDataStore(forIdentifier: identifier)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "agentmeter-lifecycle-test",
            .value: "isolated",
            .domain: "example.com",
            .path: "/",
            .secure: true
        ]))
        await store?.httpCookieStore.setCookie(cookie)
        let before = await store?.httpCookieStore.allCookies()
        XCTAssertTrue(before?.contains { $0.name == "agentmeter-lifecycle-test" } == true)

        store = nil
        try await WebProvider.removeDataStore(identifier: identifier)
        let remainingIdentifiers = await WKWebsiteDataStore.allDataStoreIdentifiers
        XCTAssertFalse(remainingIdentifiers.contains(identifier))

        var recreated: WKWebsiteDataStore? = WKWebsiteDataStore(forIdentifier: identifier)
        let after = await recreated?.httpCookieStore.allCookies()
        XCTAssertFalse(after?.contains { $0.name == "agentmeter-lifecycle-test" } == true)
        recreated = nil
        try await WebProvider.removeDataStore(identifier: identifier)
    }
}
