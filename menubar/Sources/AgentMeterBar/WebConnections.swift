import AppKit
import SwiftUI
import WebKit

/// A source that reads usage with a website login.
struct WebProvider: Identifiable {
    let id: String              // backend source id
    let loginURL: URL
    let cookieDomain: String?   // cookie-based providers
    let note: String
    /// Records the structure (never values) of the page's own JSON responses.
    var discovers = false
    /// False when the app, not the backend, uses the login (即梦).
    var backendManaged = true
    /// Watches the page's own API calls for one request header (TRAE, ZCode, 火山).
    var tokenCapture: TokenCapture? = nil
    /// Keys typed in instead of logging in; each save adds an account.
    var manual: ManualEntry? = nil
    /// Where to get those keys, shown as a link.
    var keyHelp: (title: String, url: URL)? = nil
    /// Pages a hidden window visits to renew `tokenCapture` after the first login.
    var renewPaths: [String] = []
    /// 登录窗口提供「从豆包 App 导入」：直接读本机 App 的登录态。
    var appImport = false

    static let all: [WebProvider] = [
        WebProvider(id: "claude", loginURL: URL(string: "https://claude.ai/login")!,
                    cookieDomain: "claude.ai",
                    note: "与 Claude 桌面客户端同一账户，读取 5 小时 / 7 天额度。Google 登录可能拒绝内嵌窗口，建议用邮箱验证码登录。"),
        WebProvider(id: "qoder", loginURL: URL(string: "https://qoder.com.cn/account/usage")!,
                    cookieDomain: "qoder.com.cn",
                    note: "中国区账户额度，登录后替代读取失败的 Qoder SDK。"),
        WebProvider(id: "workbuddy", loginURL: URL(string: "https://www.workbuddy.cn/profile/plans-usage")!,
                    cookieDomain: "workbuddy.cn",
                    note: "积分包剩余、冻结与套餐；登录态与本窗口的浏览器标识绑定。"),
        WebProvider(id: "trae_cn", loginURL: URL(string: "https://www.trae.cn/")!,
                    cookieDomain: nil,
                    note: "登录一次后 App 会在后台自动续期 Cloud-IDE-JWT；也可登录后打开用量/账户页手动捕获，或手动粘贴。",
                    tokenCapture: TokenCapture(url: #"^https:\/\/api\.trae\.cn\/"#, value: #"^Cloud-IDE-JWT\s+\S+$"#,
                                               strip: "Cloud-IDE-JWT "),
                    manual: ManualEntry(fields: [KeyField(field: "token", placeholder: "或粘贴 Cloud-IDE-JWT（新增一个账号）")],
                                        strip: "Cloud-IDE-JWT "),
                    renewPaths: ["/pricing", "/account-setting"]),
        WebProvider(id: "zcode", loginURL: URL(string: "https://bigmodel.cn/coding-plan/personal/usage")!,
                    cookieDomain: nil,
                    note: "实验性：登录智谱开放平台（ZCode 的 GLM Coding Plan 账户），打开「用量」页后自动捕获页面自己的查询凭据，读取 5 小时 / 每周额度与 MCP 次数。也可粘贴 Coding Plan API Key。重置卡只在 ZCode 桌面端，暂不读取。",
                    tokenCapture: TokenCapture(url: #"^https:\/\/(open\.)?bigmodel\.cn\/api\/"#,
                                               value: #"^(Bearer\s+)?[A-Za-z0-9._\-]{20,}$"#, urlField: "origin"),
                    manual: ManualEntry(fields: [KeyField(field: "api_key", placeholder: "或粘贴 Coding Plan API Key（新增一个账号）")])),
        WebProvider(id: "volcengine", loginURL: URL(string: "https://console.volcengine.com/ark/region:cn-beijing/subscription/coding-plan")!,
                    cookieDomain: "volcengine.com",
                    note: "推荐：登录火山引擎控制台并停在 Coding Plan 订阅页，看到用量后点「完成连接」，App 记下页面自己的用量查询，不需要任何密钥。也可填写 AccessKey（访问控制 → API 访问密钥）。方舟控制台里的 API Key 只能调用模型，无法查询用量。",
                    tokenCapture: TokenCapture(url: #"^https:\/\/console\.volcengine\.com\/api\/top\/ark\/[^\/?#]+\/[^\/?#]+\/GetCodingPlanUsage"#,
                                               value: #"^[A-Za-z0-9_\-:.]{8,200}$"#, header: "x-csrf-token",
                                               field: "csrf_token", urlField: "usage_url", required: false),
                    manual: ManualEntry(fields: [KeyField(field: "access_key_id", placeholder: "Access Key ID（AKLT…）", mustStartWith: "AK",
                                                          wrongPrefixHint: "这是方舟 API Key，不能查询用量。请填访问控制里的 AccessKey ID（以 AK 开头），或直接点「登录…」。"),
                                                 KeyField(field: "secret_access_key", placeholder: "Secret Access Key")]),
                    keyHelp: ("打开 AccessKey 管理页", URL(string: "https://console.volcengine.com/iam/keymanage")!)),
        WebProvider(id: "doubao", loginURL: URL(string: "https://www.doubao.com/member/quota-management")!,
                    cookieDomain: "doubao.com",
                    note: "登录豆包后打开「额度状态 / 豆包订阅」页面再点「完成连接」。只读取额度点数与重置时间，不读聊天内容；豆包和豆包工作不提供 Token 用量。",
                    appImport: true),
        WebProvider(id: "dreamina", loginURL: URL(string: "https://jimeng.jianying.com/ai-tool/home")!,
                    cookieDomain: "jianying.com",
                    note: "实验性：登录后请打开「会员 / 积分」相关页面，再点「完成连接」。本步只记录页面接口的字段结构，用来定位续费与积分更新时间。",
                    discovers: true, backendManaged: false),
        WebProvider(id: "mimo", loginURL: URL(string: "https://platform.xiaomimimo.com/#/console/balance")!,
                    cookieDomain: "xiaomimimo.com",
                    note: "小米 MiMo API 开放平台：账户余额（现金 / 赠送）与 Token Plan。登录小米账号后看到余额页再点「完成连接」；API Key 无权查询余额。"),
        WebProvider(id: "stepfun", loginURL: URL(string: "https://platform.stepfun.com/plan-subscribe")!,
                    cookieDomain: "stepfun.com",
                    note: "阶跃星辰开放平台：账户余额与 STEP plan 用量。登录后停在「订阅 / 用量」页再点「完成连接」，App 只保留页面自己的 Oasis-Token。也可粘贴开放平台 API Key——它只能查余额，读不到 STEP plan 用量。",
                    manual: ManualEntry(fields: [KeyField(field: "api_key", placeholder: "或粘贴开放平台 API Key（新增一个账号）")])),
    ]

    static func find(_ id: String) -> WebProvider? { all.first { $0.id == id } }

    struct TokenCapture {
        /// JS regex sources: which request URLs to watch and which header values to accept.
        let url: String
        let value: String
        var header = "Authorization"
        /// Scheme word removed before saving ("Cloud-IDE-JWT ").
        var strip: String? = nil
        /// Session key for the captured value.
        var field = "token"
        /// Also save the request: "origin" keeps its origin, any other key its full URL.
        var urlField: String? = nil
        /// False when the cookie alone can still work (火山 falls back to its csrf cookie).
        var required = true
    }

    struct ManualEntry {
        let fields: [KeyField]
        var strip: String? = nil
    }

    /// One secret the user types in; `field` is its backend session key.
    struct KeyField {
        let field: String
        let placeholder: String
        var mustStartWith: String? = nil
        var wrongPrefixHint: String? = nil
        var optional = false
    }

    struct APIKeyProvider {
        let id: String
        let hint: String
        var fields = [KeyField(field: "api_key", placeholder: "粘贴 API Key")]
    }

    /// Sources that take keys typed into the app instead of a web login.
    static let apiKeyProviders: [APIKeyProvider] = [
        APIKeyProvider(id: "deepseek_api", hint: "DeepSeek 开放平台的 API Key（sk-…），用于查询余额。",
                       fields: [KeyField(field: "api_key", placeholder: "粘贴 API Key"),
                                KeyField(field: "user_token", placeholder: "网页 userToken（可选，近 30 天用量展示）", optional: true)]),
        APIKeyProvider(id: "minimax_code", hint: "MiniMax Token Plan 的 API Key（国内版）。"),
    ]
    static func isAPIKeyProvider(_ id: String) -> Bool { apiKeyProviders.contains { $0.id == id } }

    /// Must match the backend default so WorkBuddy's UA binding holds.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// Providers whose captured token is short-lived: their login window keeps a
    /// persistent website store, so a hidden window can renew it later.
    static let persistentWebsiteStores: Set<String> = ["trae_cn"]
    static let autoRenew: Set<String> = ["trae_cn"]

    static func isAutoRenew(_ slot: String) -> Bool {
        autoRenew.contains(ConnectionManager.provider(ofSlot: slot))
    }

    /// Website store for one login slot. Renewing providers get a persistent
    /// store so cookies survive launches; the captured token still leaves only
    /// through the Keychain.
    static func dataStore(forSlot slot: String) -> WKWebsiteDataStore {
        guard persistentWebsiteStores.contains(ConnectionManager.provider(ofSlot: slot)) else { return .nonPersistent() }
        return WKWebsiteDataStore(forIdentifier: storeID(for: slot))
    }

    private static func storeKey(for slot: String) -> String { "webStoreUUID." + slot }

    /// Persistent stores are keyed by UUID, so one is minted per slot and kept
    /// in UserDefaults to recognise the same account's cookies on every launch.
    static func storeID(for slot: String, defaults: UserDefaults = .standard) -> UUID {
        if let existing = existingStoreID(for: slot, defaults: defaults) { return existing }
        let uuid = UUID()
        defaults.set(uuid.uuidString, forKey: storeKey(for: slot))
        return uuid
    }

    /// Cleanup must never create a website store just to delete it.
    static func existingStoreID(for slot: String, defaults: UserDefaults = .standard) -> UUID? {
        guard let raw = defaults.string(forKey: storeKey(for: slot)) else { return nil }
        return UUID(uuidString: raw)
    }

    static func clearStoreID(for slot: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storeKey(for: slot))
    }

    /// WebKit's network process can release a store shortly after its last
    /// WebView/cookie writer goes away. Retry only that asynchronous handoff;
    /// a final failure keeps the disconnect pending and the UUID retryable.
    @MainActor
    static func removeDataStore(identifier: UUID) async throws {
        var lastError: Error?
        for attempt in 0..<4 {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: identifier)
                return
            } catch {
                lastError = error
                if attempt < 3 { try? await Task.sleep(for: .milliseconds(150)) }
            }
        }
        if let lastError { throw lastError }
    }

    /// Pages a hidden window tries, in order, until one re-triggers the API call.
    func renewURLs() -> [URL] {
        guard let host = loginURL.host else { return [loginURL] }
        let root = "\(loginURL.scheme ?? "https")://\(host)"
        return ([loginURL] + renewPaths.compactMap { URL(string: root + $0) })
    }
}

/// Owns stored sessions and keeps the backend in sync with them. Each login
/// is a Keychain slot: "qoder" for the first account, "qoder#2"... for more.
enum ConnectionSaveFailure: Error {
    case disconnectInProgress
    case staleCompletion
}

@MainActor
final class ConnectionManager {
    static let shared = ConnectionManager()
    static let maxAccounts = 5
    private nonisolated static let pendingDisconnectKey = "webDisconnectPendingSlots"
    private var windows: [String: NSWindow] = [:]
    private var loginModels: [String: WebLoginModel] = [:]
    private var connectionsWindow: NSWindow?
    private var generations = SessionGeneration()

    nonisolated static func provider(ofSlot slot: String) -> String {
        String(slot.split(separator: "#", maxSplits: 1).first ?? Substring(slot))
    }

    nonisolated static func order(ofSlot slot: String) -> Int {
        slot.split(separator: "#").dropFirst().first.flatMap { Int($0) } ?? 1
    }

    nonisolated static func pendingDisconnects(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: pendingDisconnectKey) ?? [])
    }

    nonisolated static func setDisconnectPending(_ slot: String, _ pending: Bool,
                                                  defaults: UserDefaults = .standard) {
        var slots = pendingDisconnects(defaults: defaults)
        if pending { slots.insert(slot) } else { slots.remove(slot) }
        defaults.set(slots.sorted(), forKey: pendingDisconnectKey)
    }

    nonisolated static func connectedSlots(_ slots: [String], pending: Set<String>) -> [String] {
        slots.filter { !pending.contains($0) }
    }

    func isDisconnectPending(_ slot: String) -> Bool { Self.pendingDisconnects().contains(slot) }

    /// Saved slots plus accounts whose disconnect still needs cleanup.
    func slots(for provider: String) -> [String] {
        let all = Set(SessionKeychain.slots()).union(Self.pendingDisconnects())
        return all.filter { Self.provider(ofSlot: $0) == provider }
            .sorted { Self.order(ofSlot: $0) < Self.order(ofSlot: $1) }
    }

    /// Source ids are positional ("qoder", "qoder#2"), slots may have gaps.
    func slot(forSourceID id: String) -> String? {
        let provider = Self.provider(ofSlot: id)
        let index = Self.order(ofSlot: id) - 1
        let list = Self.connectedSlots(slots(for: provider), pending: Self.pendingDisconnects())
        return list.indices.contains(index) ? list[index] : nil
    }

    func isConnected(_ sourceID: String) -> Bool { slot(forSourceID: sourceID) != nil }

    private func nextSlot(for provider: String) -> String? {
        let used = Set(slots(for: provider).map(Self.order(ofSlot:)))
        guard let n = (1...Self.maxAccounts).first(where: { !used.contains($0) }) else { return nil }
        return n == 1 ? provider : provider + "#" + String(n)
    }

    /// Providers whose sessions may be read at startup. Mirrors the source
    /// toggles UsageStore persists in UserDefaults; providers without a toggle
    /// are enabled. UserDefaults reads are thread-safe, so this also works
    /// from the detached startup task.
    nonisolated static func enabledProviders(defaults: UserDefaults = .standard) -> Set<String> {
        var ids = Set(WebProvider.all.map(\.id) + WebProvider.apiKeyProviders.map(\.id))
        if defaults.object(forKey: "claudeEnabled") as? Bool == false { ids.remove("claude") }
        return ids
    }

    /// Disabled sources and partially disconnected accounts are never restored.
    nonisolated static func startupSlots(_ slots: [String], defaults: UserDefaults = .standard) -> [String] {
        let enabled = enabledProviders(defaults: defaults)
        let pending = pendingDisconnects(defaults: defaults)
        return slots.filter { enabled.contains(provider(ofSlot: $0)) && !pending.contains($0) }
    }

    /// Startup never prompts. Every read failure is returned for per-slot UI.
    nonisolated func storedSessions() async -> StoredSessionScan {
        if ProcessInfo.processInfo.environment["AGENT_METER_NO_KEYCHAIN"] == "1" { return StoredSessionScan() }
        return await Task.detached {
            var scan = StoredSessionScan()
            for slot in Self.startupSlots(SessionKeychain.slots()) {
                switch SessionKeychain.loadResult(slot) {
                case .success(let session):
                    scan.sessions[slot] = session
                case .failure(let reason):
                    scan.failures[slot] = reason
                    NSLog("AgentMeterBar keychain: slot %@ not loaded at startup: %@", slot, reason.logDescription)
                }
            }
            return scan
        }.value
    }

    func generation(for slot: String) -> Int { generations.current(slot) }

    func save(_ slot: String, _ session: [String: String], expectedGeneration: Int? = nil) throws {
        guard !isDisconnectPending(slot), !UsageStore.shared.disconnectingSlots.contains(slot) else {
            throw ConnectionSaveFailure.disconnectInProgress
        }
        if let expectedGeneration, !generations.accepts(expectedGeneration, for: slot) {
            throw ConnectionSaveFailure.staleCompletion
        }
        do {
            try SessionSaveCoordinator(
                persist: { try SessionKeychain.save(slot, session) },
                cache: { UsageStore.shared.cacheSession(slot, session) },
                publish: { UsageStore.shared.syncSessionsAndRefresh() }
            ).save()
            UsageStore.shared.clearSessionIssue(slot)
        } catch let error as SessionWriteFailure {
            UsageStore.shared.setSessionIssue(slot, .saveFailed)
            throw error
        }
    }

    /// Explicit, user-initiated interactive Keychain recovery.
    func recoverAuthorization(_ slot: String) async {
        let store = UsageStore.shared
        guard !isDisconnectPending(slot), !store.authorizingSlots.contains(slot) else { return }
        let expected = generations.current(slot)
        store.authorizingSlots.insert(slot)
        defer { store.authorizingSlots.remove(slot) }
        let result = await Task.detached { SessionKeychain.loadInteractiveResult(slot) }.value
        guard generations.accepts(expected, for: slot), !isDisconnectPending(slot) else { return }
        switch result {
        case .success(let session):
            store.cacheSession(slot, session)
            store.clearSessionIssue(slot)
            store.syncSessionsAndRefresh()
        case .failure(let reason):
            store.setSessionIssue(slot, SessionIssue(readFailure: reason))
        }
    }

    /// Stops use immediately, then attempts every cleanup and leaves a durable
    /// pending marker so a partial disconnect cannot be restored next launch.
    @discardableResult
    func disconnect(_ slot: String) async -> Bool {
        let store = UsageStore.shared
        guard !store.disconnectingSlots.contains(slot) else { return false }
        Self.setDisconnectPending(slot, true)
        store.disconnectingSlots.insert(slot)
        _ = generations.advance(slot)
        defer { store.disconnectingSlots.remove(slot) }

        await TokenRenewer.shared.stop(slot: slot)
        closeLoginWindow(slot)
        store.cacheSession(slot, nil)
        var failed = false

        do { try await store.pushSessions() } catch { failed = true }
        do { try SessionKeychain.delete(slot) } catch { failed = true }

        if let uuid = WebProvider.existingStoreID(for: slot) {
            do {
                try await WebProvider.removeDataStore(identifier: uuid)
                WebProvider.clearStoreID(for: slot)
            } catch {
                NSLog("AgentMeterBar website store removal failed for %@: %@", slot, String(describing: error))
                failed = true
            }
        }
        TokenRenewer.clearMetadata(for: slot)

        if failed {
            store.setSessionIssue(slot, .disconnectFailed)
        } else {
            Self.setDisconnectPending(slot, false)
            store.clearSessionIssue(slot)
        }
        await store.refreshAfterSessionChange()
        return !failed
    }

    func showConnections() {
        if connectionsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "连接网页账户 / API 密钥"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ConnectionsView().environment(UsageStore.shared))
            window.center()
            connectionsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        connectionsWindow?.makeKeyAndOrderFront(nil)
    }

    private func closeLoginWindow(_ slot: String) {
        loginModels[slot]?.dispose()
        loginModels[slot] = nil
        windows[slot]?.contentView = nil
        windows[slot]?.close()
        windows[slot] = nil
    }

    /// Re-login an existing account (slot) or add a new one (slot nil).
    func login(_ provider: WebProvider, slot existing: String? = nil) {
        guard let slot = existing ?? nextSlot(for: provider.id), !isDisconnectPending(slot) else { return }
        if let w = windows[slot] { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); return }
        let expectedGeneration = generations.advance(slot)
        let label = existing.flatMap { UsageStore.shared.session(for: $0)?["label"] }
            ?? (slot == provider.id ? "" : "账号 \(Self.order(ofSlot: slot))")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "登录 " + Catalog.brand(provider.id).name
        window.isReleasedWhenClosed = false
        let model = WebLoginModel(provider: provider, slot: slot, label: label, generation: expectedGeneration)
        window.contentView = NSHostingView(rootView: WebLoginView(model: model) { [weak self, weak window, weak model] in
            model?.dispose()
            window?.contentView = nil
            window?.close()
            self?.windows[slot] = nil
            self?.loginModels[slot] = nil
        })
        window.center()
        windows[slot] = window
        loginModels[slot] = model
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Login button for a source row ("qoder#2" re-logs that account).
    func login(sourceID: String) {
        guard let provider = WebProvider.find(Self.provider(ofSlot: sourceID)) else { return }
        login(provider, slot: slot(forSourceID: sourceID))
    }
}

/// Read-only observer of the page's own API calls. Shared by the login window
/// and by the background renewer, so both accept exactly the same credentials.
enum AuthCapture {
    /// Records a request header the page already sends; never alters the page.
    static func script(_ c: WebProvider.TokenCapture) -> String {
        """
        (function(){
          const URL_RE = new RegExp(\(jsString(c.url))), VALUE_RE = new RegExp(\(jsString(c.value)), 'i');
          const HEADER = \(jsString(c.header.lowercased()));
          const send = (u, v) => { try {
            const parsed = new URL(String(u), location.href);
            window.webkit.messageHandlers.agentMeterAuth.postMessage({ origin: parsed.origin, url: parsed.href, value: String(v) });
          } catch (e) {} };
          const pick = (url, h) => { try {
            const abs = new URL(String(url), location.href).href;
            if (!URL_RE.test(abs)) return;
            let v = null;
            if (h instanceof Headers) v = h.get(HEADER);
            else if (Array.isArray(h)) { for (const [k, x] of h) if (String(k).toLowerCase() === HEADER) v = x; }
            else if (h) { for (const k in h) if (k.toLowerCase() === HEADER) v = h[k]; }
            if (v && VALUE_RE.test(String(v).trim())) send(abs, String(v).trim());
          } catch (e) {} };
          const f = window.fetch;
          window.fetch = function(input, init) {
            try { pick(typeof input === 'string' ? input : input.url, (init && init.headers) || (input && input.headers)); } catch (e) {}
            return f.apply(this, arguments);
          };
          const open = XMLHttpRequest.prototype.open, set = XMLHttpRequest.prototype.setRequestHeader;
          XMLHttpRequest.prototype.open = function(m, u) { this.__amUrl = u; return open.apply(this, arguments); };
          XMLHttpRequest.prototype.setRequestHeader = function(k, v) {
            if (String(k).toLowerCase() === HEADER) pick(this.__amUrl, { [HEADER]: v });
            return set.apply(this, arguments);
          };
        })();
        """
    }

    static func jsString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        return String(data: data ?? Data("[\"\"]".utf8), encoding: .utf8).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// Drops the scheme word ("Cloud-IDE-JWT "); nil when the value is unusable.
    static func normalize(_ value: String, strip: String?) -> String? {
        var token = value
        if let strip {
            token = token.replacingOccurrences(of: strip, with: "", options: [.caseInsensitive, .anchored])
        }
        token = token.trimmingCharacters(in: .whitespaces)
        return token.isEmpty || token.count >= 8000 ? nil : token
    }
}

// MARK: Login window

@MainActor @Observable
final class WebLoginModel: NSObject, WKScriptMessageHandler {
    let provider: WebProvider
    let slot: String
    let generation: Int
    var label: String
    let webView: WKWebView
    var capturedToken: String?
    var capturedOrigin: String?
    var capturedURL: String?
    /// 从豆包 App 导入的 Cookie，保存时优先于网页窗口的 Cookie。
    var importedCookie: String?
    var importing = false
    @ObservationIgnored let discovery = DreaminaDiscovery()
    var status = "请在下方完成登录，然后点「完成连接」。"
    var saving = false

    init(provider: WebProvider, slot: String, label: String, generation: Int) {
        self.provider = provider
        self.slot = slot
        self.label = label
        self.generation = generation
        let config = WKWebViewConfiguration()
        // Auto-renew providers keep their website cookies on disk so a hidden
        // window can renew later; the token still leaves only via the Keychain.
        config.websiteDataStore = WebProvider.dataStore(forSlot: slot)
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = WebProvider.userAgent
        self.webView = web
        super.init()
        if provider.discovers {
            config.userContentController.add(self, name: DreaminaDiscovery.handlerName)
            config.userContentController.addUserScript(WKUserScript(source: DreaminaDiscovery.script,
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        if let capture = provider.tokenCapture {
            config.userContentController.add(self, name: "agentMeterAuth")
            config.userContentController.addUserScript(WKUserScript(source: AuthCapture.script(capture),
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        web.load(URLRequest(url: provider.loginURL))
    }

    func dispose() {
        webView.stopLoading()
        if provider.discovers {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: DreaminaDiscovery.handlerName)
        }
        if provider.tokenCapture != nil {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "agentMeterAuth")
        }
    }

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == DreaminaDiscovery.handlerName {
            guard let body = message.body as? [String: Any], let url = body["url"] as? String,
                  let json = body["json"] as? String else { return }
            Task { @MainActor in
                if self.discovery.record(url: url, json: json) {
                    self.status = "已记录 \(self.discovery.count) 个接口结构。打开会员 / 积分页面后点「完成连接」。"
                }
            }
            return
        }
        guard let body = message.body as? [String: Any], let value = body["value"] as? String,
              let origin = body["origin"] as? String, let url = body["url"] as? String else { return }
        Task { @MainActor in
            guard let token = AuthCapture.normalize(value, strip: self.provider.tokenCapture?.strip) else { return }
            self.capturedToken = token
            self.capturedOrigin = origin
            self.capturedURL = url
            self.status = "已捕获登录凭据，可以点「完成连接」。"
        }
    }

    /// 读取豆包 App 的登录数据；失败只在状态栏提示，不留任何凭据日志。
    func importAppCookies() async {
        guard let project = UsageStore.shared.projectDirectory else {
            status = "后端尚未启动，稍后再试。"
            return
        }
        importing = true
        defer { importing = false }
        do {
            importedCookie = try await BackendClient(project: project).importDoubaoCookies()
            status = "已读取豆包 App 登录态，点「完成连接」保存。"
        } catch BackendError.http(_, let code) {
            status = code.map(Catalog.reason) ?? "读取豆包 App 登录数据失败。"
        } catch {
            status = "读取豆包 App 登录数据失败：" + error.localizedDescription
        }
    }

    func finish() async -> Bool {
        saving = true
        defer { saving = false }
        var session = ["user_agent": WebProvider.userAgent]
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)
        if !cleanLabel.isEmpty { session["label"] = String(cleanLabel) }
        if let capture = provider.tokenCapture {
            if let token = capturedToken {
                session[capture.field] = token
                // The backend accepts only its own allowlisted hosts / actions for this.
                if let key = capture.urlField { session[key] = key == "origin" ? capturedOrigin : capturedURL }
            } else if capture.required {
                status = "还没有捕获到凭据：登录后打开账户 / 用量页面再试，或在连接窗口手动粘贴。"
                return false
            }
        }
        if let domain = provider.cookieDomain {
            if let imported = importedCookie, !imported.isEmpty {
                // 优先使用 App 导入的登录态，网页窗口的 Cookie 不覆盖它。
                guard imported.utf8.count < 16 * 1024 else { status = "Cookie 过大，无法保存。"; return false }
                session["cookie"] = imported
            } else {
                let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
                let now = Date()
                let header = cookies
                    .filter { c in
                        let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
                        return (d == domain || d.hasSuffix("." + domain)) && (c.expiresDate ?? .distantFuture) > now
                    }
                    .map { "\($0.name)=\($0.value)" }
                    .joined(separator: "; ")
                guard !header.isEmpty else {
                    status = "没有找到 \(domain) 的登录 Cookie，请先完成登录。"
                    return false
                }
                guard header.utf8.count < 16 * 1024 else { status = "Cookie 过大，无法保存。"; return false }
                session["cookie"] = header
            }
        }
        if provider.discovers, let dir = UsageStore.shared.projectDirectory {
            discovery.write(to: dir.appendingPathComponent(".runtime/dreamina-discovery.json"))
        }
        do {
            try ConnectionManager.shared.save(slot, session, expectedGeneration: generation)
            TokenRenewer.shared.reset(slot: slot)
            return true
        } catch {
            status = "无法保存到钥匙串，请重试。输入和原登录均已保留。"
            return false
        }
    }
}

private struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct WebLoginView: View {
    @Bindable var model: WebLoginModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BrandBadge(brand: Catalog.brand(model.provider.id), size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("登录 \(Catalog.brand(model.provider.id).name)").font(.system(size: 13, weight: .semibold))
                    Text(model.status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                TextField("账号备注（可选）", text: $model.label)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                    .help("用来区分多个账号，例如「主号」「小号」")
                if model.provider.appImport {
                    Button("从豆包 App 导入") { Task { await model.importAppCookies() } }
                        .disabled(model.importing || model.saving)
                }
                Button("取消", action: close)
                Button("完成连接") {
                    Task { if await model.finish() { close() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.saving)
            }
            .padding(12)
            Divider()
            WebViewHost(webView: model.webView)
            Divider()
            Label(WebProvider.isAutoRenew(model.slot)
                  ? "凭据只存入钥匙串，并只发送给本机后端用于读取用量。登录网站留下的 Cookie 保存在本机独立的浏览器数据目录，只用于在后台自动续期，不会发送给后端。"
                  : "登录只在本窗口内进行。保存的 Cookie / 凭据仅存入钥匙串，并只发送给本机后端用于读取用量。",
                  systemImage: "lock.shield")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
        }
    }
}

// MARK: Connections window

struct ConnectionsView: View {
    @Environment(UsageStore.self) private var store
    @State private var slots: [String: [String]] = [:]
    @State private var pastedTokens: [String: String] = [:]
    @State private var manualError: [String: String] = [:]
    @State private var apiKeys: [String: String] = [:]
    @State private var savedKeys: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("API 密钥").font(.system(size: 14, weight: .semibold))
                Card { apiKeySection }
                if let error = store.sessionBackendError {
                    Text(error).font(.system(size: 11)).foregroundStyle(.orange)
                }
                Text("需要网页登录的来源").font(.system(size: 14, weight: .semibold)).padding(.top, 4)
                Text("每个来源最多 \(ConnectionManager.maxAccounts) 个账号；不同账号的余额分开显示，不会相加。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(WebProvider.all) { p in
                    Card(tint: Catalog.brand(p.id).tint) { section(p) }
                }
            }
            .padding(16)
        }
        .frame(width: 480)
        .frame(minHeight: 420)
        .themedRoot(store.theme)
        .onAppear(perform: reload)
        .onChange(of: store.snapshot?.collectedAt) { _, _ in reload() }
        .onChange(of: store.disconnectingSlots) { _, _ in reload() }
    }

    private func reload() {
        slots = Dictionary(uniqueKeysWithValues: WebProvider.all.map { ($0.id, ConnectionManager.shared.slots(for: $0.id)) })
        savedKeys = Set(WebProvider.apiKeyProviders.map(\.id).filter {
            SessionKeychain.exists($0) || ConnectionManager.shared.isDisconnectPending($0)
        })
    }

    /// Keys are written to the Keychain and only ever sent to the local backend.
    @ViewBuilder private var apiKeySection: some View {
        ForEach(Array(WebProvider.apiKeyProviders.enumerated()), id: \.element.id) { index, p in
            if index > 0 { Divider().opacity(0.4) }
            let source = store.snapshot?.sources.first { $0.id == p.id }
            HStack(spacing: 8) {
                BrandBadge(brand: Catalog.brand(p.id), size: 22, icon: AppLauncher.icon(for: p.id, in: store.snapshot))
                VStack(alignment: .leading, spacing: 1) {
                    Text(Catalog.brand(p.id).name).font(.system(size: 13, weight: .semibold))
                    Text(p.hint).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if savedKeys.contains(p.id) {
                    if ConnectionManager.shared.isDisconnectPending(p.id) {
                        StatusPill(status: "error", text: "断开未完成")
                    } else if let issue = store.sessionIssues[p.id] {
                        StatusPill(status: "error", text: issue.title).help(issue.detail)
                    } else {
                        StatusPill(status: source?.status ?? "not_provided",
                                   text: source.map { $0.status == "available" ? "已连接" : Catalog.statusLabel($0.status) } ?? "已保存")
                            .help(Catalog.reason(source?.reason))
                    }
                }
            }
            HStack {
                // Several fields (an AccessKey pair) are saved together as one session.
                ForEach(p.fields, id: \.field) { f in
                    SecureField(savedKeys.contains(p.id) ? "已保存（输入新值可替换）" : f.placeholder,
                                text: Binding(get: { apiKeys[p.id + "." + f.field] ?? "" }, set: { apiKeys[p.id + "." + f.field] = $0 }))
                        .textFieldStyle(.roundedBorder)
                }
                Button("保存") {
                    let previous = store.session(for: p.id) ?? [:]
                    var session: [String: String] = [:]
                    for f in p.fields {
                        let value = (apiKeys[p.id + "." + f.field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if value.isEmpty {
                            // Optional fields keep their stored value when left blank.
                            if f.optional, let kept = previous[f.field] { session[f.field] = kept; continue }
                            if f.optional { continue }
                            return
                        }
                        guard !value.contains("\n"), value.count < 512 else { return }
                        session[f.field] = value
                    }
                    do {
                        try ConnectionManager.shared.save(p.id, session)
                        for f in p.fields { apiKeys[p.id + "." + f.field] = "" }
                        manualError[p.id] = nil
                        reload()
                    } catch {
                        manualError[p.id] = "无法保存到钥匙串，请重试；输入已保留。"
                    }
                }
                .disabled(p.fields.contains { !$0.optional && (apiKeys[p.id + "." + $0.field] ?? "").trimmingCharacters(in: .whitespaces).isEmpty })
                if savedKeys.contains(p.id) {
                    Button(ConnectionManager.shared.isDisconnectPending(p.id) ? "重试清除" : "清除", role: .destructive) {
                        Task {
                            await ConnectionManager.shared.disconnect(p.id)
                            reload()
                        }
                    }
                    .disabled(store.disconnectingSlots.contains(p.id))
                }
            }
            .controlSize(.small)
            if let error = manualError[p.id] {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func section(_ p: WebProvider) -> some View {
        let brand = Catalog.brand(p.id)
        let list = slots[p.id] ?? []
        let connectedList = ConnectionManager.connectedSlots(list, pending: ConnectionManager.pendingDisconnects())
        HStack(spacing: 10) {
            BrandBadge(brand: brand, icon: AppLauncher.icon(for: p.id, in: store.snapshot))
            VStack(alignment: .leading, spacing: 2) {
                Text(brand.name).font(.system(size: 13, weight: .semibold))
                Text(p.note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        ForEach(Array(list.enumerated()), id: \.element) { index, slot in
            // The backend numbers accounts by this order: "qoder", "qoder#2"...
            let sourceID = connectedList.firstIndex(of: slot).map { $0 == 0 ? p.id : p.id + "#" + String($0 + 1) }
            let source = sourceID.flatMap { id in store.snapshot?.sources.first { $0.id == id } }
            let issue = store.sessionIssues[slot]
            let pending = ConnectionManager.shared.isDisconnectPending(slot)
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle.fill").foregroundStyle(brand.tint)
                Text(source?.accountLabel ?? store.session(for: slot)?["label"] ?? "账号 \(index + 1)")
                    .font(.system(size: 12, weight: .medium))
                if store.disconnectingSlots.contains(slot) {
                    StatusPill(status: "loading", text: "断开清理中…")
                } else if store.authorizingSlots.contains(slot) {
                    StatusPill(status: "loading", text: "钥匙串授权中…")
                } else if store.renewingSlots.contains(slot) {
                    StatusPill(status: "loading", text: "自动续期中…")
                } else if pending {
                    StatusPill(status: "error", text: "断开未完成")
                        .help("部分本机数据尚未清理，可重试断开。")
                } else if let issue {
                    StatusPill(status: "error", text: issue.title).help(issue.detail)
                } else if p.backendManaged {
                    StatusPill(status: source?.status ?? "not_provided",
                               text: source.map { $0.status == "available" ? "已连接" : Catalog.statusLabel($0.status) } ?? "已保存")
                        .help(Catalog.reason(source?.reason))
                } else {
                    StatusPill(status: "available", text: "已保存")
                }
                Spacer()
                if pending {
                    Button("重试断开") {
                        Task {
                            await ConnectionManager.shared.disconnect(slot)
                            reload()
                        }
                    }
                } else {
                    if case .authorizationRequired? = issue {
                        Button("授权读取") { Task { await ConnectionManager.shared.recoverAuthorization(slot) } }
                    }
                    if canRetryRenewal(issue, slot: slot) {
                        Button("重试续期") { Task { await TokenRenewer.shared.retryNow(slot) } }
                    }
                    Button("重新登录") { ConnectionManager.shared.login(p, slot: slot) }
                    Button("断开", role: .destructive) {
                        Task {
                            await ConnectionManager.shared.disconnect(slot)
                            reload()
                        }
                    }
                }
            }
            .disabled(store.disconnectingSlots.contains(slot))
            .controlSize(.small)
        }
        HStack {
            Button(list.isEmpty ? "登录…" : "添加账号…") { ConnectionManager.shared.login(p) }
                .disabled(list.count >= ConnectionManager.maxAccounts)
            Spacer()
        }
        .controlSize(.small)
        if let manual = p.manual {
            HStack {
                ForEach(manual.fields, id: \.field) { f in
                    SecureField(f.placeholder, text: Binding(get: { pastedTokens[p.id + "." + f.field] ?? "" },
                                                             set: { pastedTokens[p.id + "." + f.field] = $0; manualError[p.id] = nil }))
                        .textFieldStyle(.roundedBorder)
                }
                Button("保存") { saveManual(p, manual, list: list) }
                    .disabled(manual.fields.contains { (pastedTokens[p.id + "." + $0.field] ?? "").trimmingCharacters(in: .whitespaces).isEmpty })
            }
            .controlSize(.small)
            if let error = manualError[p.id] {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let help = p.keyHelp {
            Button(help.title) { NSWorkspace.shared.open(help.url) }
                .buttonStyle(.link).font(.system(size: 11))
        }
    }

    private func canRetryRenewal(_ issue: SessionIssue?, slot: String) -> Bool {
        guard WebProvider.isAutoRenew(slot) else { return false }
        switch issue {
        case .renewalRetryScheduled?, .renewalPaused?, .renewalSaveFailed?: return true
        default: return false
        }
    }

    /// Typed keys become one more account of this provider.
    private func saveManual(_ p: WebProvider, _ manual: WebProvider.ManualEntry, list: [String]) {
        var session = ["user_agent": WebProvider.userAgent]
        for f in manual.fields {
            var value = pastedTokens[p.id + "." + f.field] ?? ""
            if let strip = manual.strip {
                value = value.replacingOccurrences(of: strip, with: "", options: [.caseInsensitive, .anchored])
            }
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !value.contains("\n"), value.count < 8000 else { return }
            if let prefix = f.mustStartWith, !value.uppercased().hasPrefix(prefix) {
                manualError[p.id] = f.wrongPrefixHint
                return
            }
            session[f.field] = value
        }
        let used = Set(list.map(ConnectionManager.order(ofSlot:)))
        guard let n = (1...ConnectionManager.maxAccounts).first(where: { !used.contains($0) }) else { return }
        do {
            try ConnectionManager.shared.save(n == 1 ? p.id : p.id + "#\(n)", session)
            for f in manual.fields { pastedTokens[p.id + "." + f.field] = "" }
            manualError[p.id] = nil
            reload()
        } catch {
            manualError[p.id] = "无法保存到钥匙串，请重试；输入已保留。"
        }
    }
}
