import XCTest
@testable import AgentMeterBar

final class SessionLifecycleTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "AgentMeterBarTests.session-lifecycle." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testSaveCommitsKeychainBeforeCacheAndPublication() throws {
        var events: [String] = []
        let coordinator = SessionSaveCoordinator(
            persist: { events.append("keychain") },
            cache: { events.append("cache") },
            publish: { events.append("backend") }
        )
        try coordinator.save()
        XCTAssertEqual(events, ["keychain", "cache", "backend"])
    }

    func testSaveFailureDoesNotTouchCacheOrBackend() {
        enum Failure: Error { case denied }
        var events: [String] = []
        let coordinator = SessionSaveCoordinator(
            persist: { events.append("keychain"); throw Failure.denied },
            cache: { events.append("cache") },
            publish: { events.append("backend") }
        )
        XCTAssertThrowsError(try coordinator.save())
        XCTAssertEqual(events, ["keychain"])
    }

    func testGenerationRejectsAnOlderCompletion() {
        var generations = SessionGeneration()
        let first = generations.advance("trae_cn")
        XCTAssertTrue(generations.accepts(first, for: "trae_cn"))
        let second = generations.advance("trae_cn")
        XCTAssertFalse(generations.accepts(first, for: "trae_cn"))
        XCTAssertTrue(generations.accepts(second, for: "trae_cn"))
        let otherAccount = generations.advance("trae_cn#2")
        XCTAssertTrue(generations.accepts(otherAccount, for: "trae_cn#2"))
        XCTAssertFalse(generations.accepts(second, for: "trae_cn#2"))
    }

    func testPendingDisconnectIsDurableAndExcludedFromStartup() {
        let slots = ["qoder", "qoder#2", "trae_cn"]
        ConnectionManager.setDisconnectPending("qoder#2", true, defaults: defaults)
        XCTAssertEqual(ConnectionManager.pendingDisconnects(defaults: defaults), ["qoder#2"])
        XCTAssertEqual(ConnectionManager.startupSlots(slots, defaults: defaults), ["qoder", "trae_cn"])
        ConnectionManager.setDisconnectPending("qoder#2", false, defaults: defaults)
        XCTAssertEqual(ConnectionManager.startupSlots(slots, defaults: defaults), slots)
    }

    func testPendingDisconnectDoesNotConsumeABackendAccountPosition() {
        let connected = ConnectionManager.connectedSlots(
            ["qoder", "qoder#2", "qoder#3"], pending: ["qoder"])
        XCTAssertEqual(connected, ["qoder#2", "qoder#3"])
    }

    func testExistingStoreLookupNeverMintsAUUID() {
        XCTAssertNil(WebProvider.existingStoreID(for: "trae_cn", defaults: defaults))
        XCTAssertNil(defaults.string(forKey: "webStoreUUID.trae_cn"))
        let uuid = UUID()
        defaults.set(uuid.uuidString, forKey: "webStoreUUID.trae_cn")
        XCTAssertEqual(WebProvider.existingStoreID(for: "trae_cn", defaults: defaults), uuid)
    }

    func testDisconnectMetadataCleanupIsScopedToOneSlot() {
        defaults.set(1.0, forKey: "tokenRenewedAt.trae_cn")
        defaults.set(3, forKey: "tokenRenewFails.trae_cn")
        defaults.set(2.0, forKey: "tokenRenewedAt.trae_cn#2")
        defaults.set(1, forKey: "tokenRenewFails.trae_cn#2")
        defaults.set(UUID().uuidString, forKey: "webStoreUUID.trae_cn")
        defaults.set(UUID().uuidString, forKey: "webStoreUUID.trae_cn#2")

        TokenRenewer.clearMetadata(for: "trae_cn", defaults: defaults)
        WebProvider.clearStoreID(for: "trae_cn", defaults: defaults)

        XCTAssertNil(defaults.object(forKey: "tokenRenewedAt.trae_cn"))
        XCTAssertNil(defaults.object(forKey: "tokenRenewFails.trae_cn"))
        XCTAssertNil(defaults.object(forKey: "webStoreUUID.trae_cn"))
        XCTAssertEqual(defaults.double(forKey: "tokenRenewedAt.trae_cn#2"), 2.0)
        XCTAssertEqual(defaults.integer(forKey: "tokenRenewFails.trae_cn#2"), 1)
        XCTAssertNotNil(defaults.object(forKey: "webStoreUUID.trae_cn#2"))
    }

    func testRenewalFailurePolicyPausesOnlyAtTheLimit() {
        XCTAssertNil(RenewalPolicy.issue(failures: 0))
        XCTAssertEqual(RenewalPolicy.issue(failures: 1), .renewalRetryScheduled(failures: 1))
        XCTAssertEqual(RenewalPolicy.issue(failures: 2), .renewalRetryScheduled(failures: 2))
        XCTAssertEqual(RenewalPolicy.issue(failures: 3), .renewalPaused(failures: 3))
    }

    func testAutomaticRenewalUsesBackoffAndFailureLimit() {
        let now = Date()
        XCTAssertTrue(RenewalPolicy.allowsAutomaticAttempt(failures: 0, lastFailure: nil, now: now))
        XCTAssertFalse(RenewalPolicy.allowsAutomaticAttempt(
            failures: 1, lastFailure: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(RenewalPolicy.allowsAutomaticAttempt(
            failures: 1, lastFailure: now.addingTimeInterval(-RenewalPolicy.retryWait - 1), now: now))
        XCTAssertFalse(RenewalPolicy.allowsAutomaticAttempt(
            failures: RenewalPolicy.maxFailures, lastFailure: nil, now: now))
    }

    func testOnlyTraeHasPersistentAutomaticWebsiteRenewal() {
        XCTAssertEqual(WebProvider.persistentWebsiteStores, ["trae_cn"])
        XCTAssertEqual(WebProvider.autoRenew, ["trae_cn"])
        XCTAssertFalse(WebProvider.isAutoRenew("zcode"))
        XCTAssertTrue(WebProvider.isAutoRenew("trae_cn#2"))
    }

    func testReadFailuresHaveDistinctPresentation() {
        XCTAssertEqual(SessionIssue(readFailure: .authorizationRequired(errSecInteractionNotAllowed)), .authorizationRequired)
        XCTAssertEqual(SessionIssue(readFailure: .invalidData), .invalidData)
        XCTAssertEqual(SessionIssue(readFailure: .other(errSecParam)), .readFailed(errSecParam))
        XCTAssertNotEqual(SessionIssue.authorizationRequired.title, SessionIssue.renewalPaused(failures: 3).title)
    }
}
