import AppKit
import WebKit

enum RenewalResult: Equatable {
    case renewed
    case noCredential
    case persistenceFailed
    case cancelled
    case notEligible
}

/// Keeps TRAE's short-lived captured token fresh. Only the page's existing
/// requests are observed; no account action is triggered or submitted.
@MainActor
final class TokenRenewer {
    static let shared = TokenRenewer()

    private let renewAfter: TimeInterval = 15 * 60
    private nonisolated static let renewedKey = "tokenRenewedAt."
    private nonisolated static let failKey = "tokenRenewFails."

    /// The whole renewal operation, including its post-capture save. Disconnect
    /// awaits this task so an old writer cannot survive cleanup.
    private var running: [String: Task<RenewalResult, Never>] = [:]
    private var captures: [String: Capture] = [:]
    private var lastFailure: [String: Date] = [:]

    func isRenewing(_ slot: String) -> Bool { running[slot] != nil }

    func restoreStates() {
        for provider in WebProvider.all where WebProvider.autoRenew.contains(provider.id) {
            for slot in ConnectionManager.shared.slots(for: provider.id) {
                guard !ConnectionManager.shared.isDisconnectPending(slot) else { continue }
                let failures = UserDefaults.standard.integer(forKey: Self.failKey + slot)
                if let issue = RenewalPolicy.issue(failures: failures) {
                    UsageStore.shared.setSessionIssue(slot, issue)
                }
            }
        }
    }

    /// Called after every snapshot.
    func consider(_ snapshot: Snapshot) {
        for source in snapshot.sources
        where WebProvider.isAutoRenew(source.id) && source.status == "not_connected" && source.reason == "not_authenticated" {
            guard let slot = ConnectionManager.shared.slot(forSourceID: source.id) else { continue }
            Task { await renew(slot) }
        }
        for provider in WebProvider.all where WebProvider.autoRenew.contains(provider.id) {
            for slot in ConnectionManager.shared.slots(for: provider.id) {
                guard WebProvider.existingStoreID(for: slot) != nil else { continue }
                let at = UserDefaults.standard.double(forKey: Self.renewedKey + slot)
                if Date().timeIntervalSince1970 - at > renewAfter { Task { await renew(slot) } }
            }
        }
    }

    /// A successful manual login invalidates older captures and starts a fresh
    /// renewal window instead of immediately opening another hidden WebView.
    func reset(slot: String) {
        captures[slot]?.cancel()
        running[slot]?.cancel()
        clearFailures(for: slot)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.renewedKey + slot)
        UsageStore.shared.clearSessionIssue(slot)
    }

    /// Cancels and drains both capture and save. Cancellation is not a failure.
    func stop(slot: String) async {
        captures[slot]?.cancel()
        running[slot]?.cancel()
        if let task = running[slot] { _ = await task.value }
        running[slot] = nil
        captures[slot] = nil
        lastFailure[slot] = nil
        UsageStore.shared.renewingSlots.remove(slot)
    }

    @discardableResult
    func retryNow(_ slot: String) async -> RenewalResult {
        await renew(slot, manual: true)
    }

    @discardableResult
    func renew(_ slot: String, manual: Bool = false) async -> RenewalResult {
        guard WebProvider.isAutoRenew(slot), running[slot] == nil,
              let provider = WebProvider.find(ConnectionManager.provider(ofSlot: slot)),
              provider.tokenCapture != nil,
              UsageStore.shared.session(for: slot) != nil,
              WebProvider.existingStoreID(for: slot) != nil,
              !ConnectionManager.shared.isDisconnectPending(slot),
              !UsageStore.shared.disconnectingSlots.contains(slot) else { return .notEligible }

        let failures = UserDefaults.standard.integer(forKey: Self.failKey + slot)
        if manual {
            clearFailures(for: slot)
        } else {
            guard RenewalPolicy.allowsAutomaticAttempt(failures: failures, lastFailure: lastFailure[slot], now: Date()) else {
                if let issue = RenewalPolicy.issue(failures: failures) { UsageStore.shared.setSessionIssue(slot, issue) }
                return .notEligible
            }
        }

        let expectedGeneration = ConnectionManager.shared.generation(for: slot)
        let capture = Capture(provider: provider, slot: slot)
        captures[slot] = capture
        UsageStore.shared.renewingSlots.insert(slot)
        NSLog("AgentMeterBar renew: %@ starts a hidden window", slot)

        let task = Task { @MainActor in
            let token = await capture.start()
            return await complete(slot, provider: provider, token: token, expectedGeneration: expectedGeneration)
        }
        running[slot] = task
        let result = await task.value
        running[slot] = nil
        captures[slot] = nil
        UsageStore.shared.renewingSlots.remove(slot)
        return result
    }

    private func complete(_ slot: String, provider: WebProvider, token: String?,
                          expectedGeneration: Int) async -> RenewalResult {
        guard !Task.isCancelled,
              ConnectionManager.shared.generation(for: slot) == expectedGeneration,
              !ConnectionManager.shared.isDisconnectPending(slot),
              !UsageStore.shared.disconnectingSlots.contains(slot) else { return .cancelled }
        guard let token else {
            lastFailure[slot] = Date()
            let failures = UserDefaults.standard.integer(forKey: Self.failKey + slot) + 1
            UserDefaults.standard.set(failures, forKey: Self.failKey + slot)
            if let issue = RenewalPolicy.issue(failures: failures) { UsageStore.shared.setSessionIssue(slot, issue) }
            NSLog("AgentMeterBar renew: %@ captured nothing (fail %d/%d)", slot, failures, RenewalPolicy.maxFailures)
            return .noCredential
        }
        do {
            try Self.save(token, for: slot, provider: provider, expectedGeneration: expectedGeneration)
            clearFailures(for: slot)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.renewedKey + slot)
            UsageStore.shared.clearSessionIssue(slot)
            NSLog("AgentMeterBar renew: %@ captured a fresh credential", slot)
            return .renewed
        } catch is ConnectionSaveFailure {
            return .cancelled
        } catch {
            // A captured token is not a successful renewal until Keychain commits it.
            UsageStore.shared.setSessionIssue(slot, .renewalSaveFailed)
            return .persistenceFailed
        }
    }

    private func clearFailures(for slot: String) {
        lastFailure[slot] = nil
        UserDefaults.standard.removeObject(forKey: Self.failKey + slot)
    }

    nonisolated static func clearMetadata(for slot: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: renewedKey + slot)
        defaults.removeObject(forKey: failKey + slot)
    }

    /// Keeps the account's other fields, replaces only the captured credential.
    private static func save(_ token: String, for slot: String, provider: WebProvider,
                             expectedGeneration: Int) throws {
        guard var session = UsageStore.shared.session(for: slot), !session.isEmpty else {
            throw ConnectionSaveFailure.staleCompletion
        }
        session[provider.tokenCapture?.field ?? "token"] = token
        session["user_agent"] = WebProvider.userAgent
        try ConnectionManager.shared.save(slot, session, expectedGeneration: expectedGeneration)
    }
}

/// One hidden webview session that visits pages until the observer reports a token.
private final class Capture: NSObject, WKScriptMessageHandler {
    private let web: WKWebView
    private let urls: [URL]
    private let strip: String?
    private let pageWindow: TimeInterval = 8
    private var continuation: CheckedContinuation<String?, Never>?
    private var index = 0
    private var done = false

    init(provider: WebProvider, slot: String) {
        urls = provider.renewURLs()
        strip = provider.tokenCapture?.strip
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebProvider.dataStore(forSlot: slot)
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
        web.customUserAgent = WebProvider.userAgent
        super.init()
        let controller = config.userContentController
        controller.add(self, name: "agentMeterAuth")
        controller.addUserScript(WKUserScript(source: AuthCapture.script(provider.tokenCapture!),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }

    func start() async -> String? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            loadNext()
        }
    }

    func cancel() {
        web.stopLoading()
        finish(nil)
    }

    private func loadNext() {
        guard !done else { return }
        guard index < urls.count else { finish(nil); return }
        let url = urls[index]
        index += 1
        web.load(URLRequest(url: url))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(self?.pageWindow ?? 8))
            self?.loadNext()
        }
    }

    private func finish(_ token: String?) {
        guard !done else { return }
        done = true
        web.configuration.userContentController.removeScriptMessageHandler(forName: "agentMeterAuth")
        continuation?.resume(returning: token)
        continuation = nil
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let value = body["value"] as? String else { return }
        guard let token = AuthCapture.normalize(value, strip: strip) else { return }
        finish(token)
    }
}
