import Foundation

enum BackendError: LocalizedError {
    case projectNotFound
    case tokenMissing
    case unauthorized
    case unreachable
    case startFailed
    case http(Int, String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .projectNotFound: return "找不到后端项目目录（需包含 agent_meter）。可设置环境变量 AGENT_METER_HOME。"
        case .tokenMissing: return "未找到 .runtime/api.token，后端可能尚未启动。"
        case .unauthorized: return "本地 token 不匹配。\(BackendClient.port) 端口上可能是另一个后端实例。"
        case .unreachable: return "无法连接本机后端 127.0.0.1:\(BackendClient.port)。"
        case .startFailed: return "后端启动失败，详见 .runtime/menubar-backend.log。"
        case .http(let code, let err): return "后端返回 \(code)\(err.map { "（\($0)）" } ?? "")。"
        case .invalidResponse: return "后端返回了无法解析的数据。"
        }
    }
}

/// Talks to `python3 -m agent_meter serve`. No Origin header is sent, so the
/// backend's browser rejection does not apply; Host is 127.0.0.1:<port>.
struct BackendClient {
    static let defaultPort = 8769
    /// 8769, unless `AGENT_METER_PORT` says otherwise. That is for development only: it lets a build under test
    /// run next to the installed app, which owns 8769 and its data.
    static let port: Int = port(from: ProcessInfo.processInfo.environment)

    static func port(from environment: [String: String]) -> Int {
        if let raw = environment["AGENT_METER_PORT"], let value = Int(raw), (1024...65535).contains(value) { return value }
        return defaultPort
    }

    let project: URL
    let base = URL(string: "http://127.0.0.1:\(BackendClient.port)")!

    private var tokenURL: URL { project.appendingPathComponent(".runtime/api.token") }

    private func token() throws -> String {
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8) else { throw BackendError.tokenMissing }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 32 else { throw BackendError.tokenMissing }
        return t
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    private func request(_ path: String, method: String = "GET", timeout: TimeInterval) throws -> URLRequest {
        try request(url: base.appendingPathComponent(path), method: method, timeout: timeout)
    }

    private func request(url: URL, method: String = "GET", timeout: TimeInterval) throws -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer " + (try token()), forHTTPHeaderField: "Authorization")
        if method == "POST" { r.httpBody = Data() }
        return r
    }

    /// True when something answers /v1/health with our token.
    func healthy() async -> Bool {
        guard let r = try? request("v1/health", timeout: 2),
              let (_, resp) = try? await Self.session.data(for: r),
              let http = resp as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    /// Whether any process listens on the port, regardless of auth.
    func portInUse() async -> Bool {
        var r = URLRequest(url: base.appendingPathComponent("v1/health"), timeoutInterval: 2)
        r.httpMethod = "GET"
        return (try? await Self.session.data(for: r)) != nil
    }

    /// Hands website logins to the backend's memory (never persisted there).
    func putSessions(_ sessions: [String: [String: String]]) async throws {
        var r = try request("v1/web-sessions", method: "PUT", timeout: 10)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Send every known provider so a disconnect clears the backend copy;
        // several accounts go as a list in slot order ("qoder", "qoder#2"...).
        var body: [String: [[String: String]]?] = [:]
        for p in WebProvider.apiKeyProviders { body[p.id] = sessions[p.id].map { [$0] } }
        for p in WebProvider.all where p.backendManaged {
            let list = sessions.filter { ConnectionManager.provider(ofSlot: $0.key) == p.id }
                .sorted { ConnectionManager.order(ofSlot: $0.key) < ConnectionManager.order(ofSlot: $1.key) }
                .map(\.value)
            body[p.id] = list.isEmpty ? nil : list
        }
        r.httpBody = try JSONEncoder().encode(body)
        let (_, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else { throw BackendError.http(http.statusCode, nil) }
    }

    /// 读取豆包 App 的登录 Cookie。返回值只在登录窗口内交给 Keychain，不打印。
    func importDoubaoCookies() async throws -> String {
        let r = try request("v1/doubao/import-app-cookies", method: "POST", timeout: 30)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        if http.statusCode == 200 {
            guard let json = try? JSONDecoder().decode(JSON.self, from: data),
                  let cookie = json["cookie"].string else { throw BackendError.invalidResponse }
            return cookie
        }
        let code = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
        throw BackendError.http(http.statusCode, code)
    }

    /// Allowlisted 即梦 page observations (see DreaminaMonitor).
    func putObservations(_ dreamina: [[String: Any]]) async throws {
        var r = try request("v1/observations", method: "PUT", timeout: 10)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["dreamina": dreamina])
        let (_, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard http.statusCode == 200 else { throw BackendError.http(http.statusCode, nil) }
    }

    /// Runtime on/off switches for sources and the low-resource mode (kept in
    /// backend memory). Every key is sent so the backend copy stays complete.
    /// Claiming has no switch here: the backend claims only when asked to.
    func putPreferences(disabled: [String], lowResource: Bool = false, skipLedgers: [String] = []) async throws {
        var r = try request("v1/preferences", method: "PUT", timeout: 10)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: [
            "disabled_sources": disabled,
            "low_resource_mode": lowResource,
            "skip_ledgers_low_resource": skipLedgers])
        let (_, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw BackendError.invalidResponse }
    }

    /// `GET /v1/year-summary?year=2026`。query 不能拼进 appendingPathComponent，否则 `?` 会被转义。
    static func yearSummaryURL(base: URL, year: Int) -> URL? {
        var components = URLComponents(url: base.appendingPathComponent("v1/year-summary"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "year", value: String(year))]
        return components?.url
    }

    /// Project attribution / calendar comparison / collection status are all
    /// projections of the backend's cached snapshot, never a new collection.
    func getProjects() async throws -> JSON { try await projection("v1/projects", timeout: 90) }
    func getPeriods(kind: String, scope: UsageScope = .local) async throws -> JSON {
        try await projection("v1/periods/" + scope.routePrefix + kind, timeout: 30)
    }
    func getStatus() async throws -> JSON { try await projection("v1/status", timeout: 15) }

    /// 年度总结投影（GET /v1/year-summary）。只读缓存，不触发采集。
    func getYearSummary(year: Int = YearSummaryRules.year) async throws -> JSON {
        guard let url = Self.yearSummaryURL(base: base, year: year) else { throw BackendError.invalidResponse }
        let r = try request(url: url, timeout: 30)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    /// 原生积分 ↔ Token 等效投影（GET /v1/credit-tokens）。只读本机日志与缓存，不触发采集。
    func getCreditTokens() async throws -> JSON {
        try await projection("v1/credit-tokens", timeout: 30)
    }

    private func projection(_ path: String, timeout: TimeInterval) async throws -> JSON {
        let r = try request(path, timeout: timeout)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200,
              let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    /// Claims daily rewards now when the user asks: one account ("trae_cn",
    /// "workbuddy#2"...), or every account when `slot` is nil. This is the
    /// only write to a provider account, and nothing calls it on a schedule.
    /// The path component percent-encodes "#".
    @discardableResult
    func claimReward(_ slot: String? = nil) async throws -> JSON {
        let path = slot.map { "v1/rewards/claim/" + $0 } ?? "v1/rewards/claim"
        let r = try request(path, method: "POST", timeout: 60)
        let (data, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard http.statusCode == 200 else { throw BackendError.http(http.statusCode, nil) }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    /// Local price table (GET/PUT /v1/prices).
    func getPrices(currency: String? = nil) async throws -> JSON {
        let path = currency.map { "v1/prices/" + $0 } ?? "v1/prices"
        let r = try request(path, timeout: 10)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    func putPrices(currency: String, models: [String: [String: Double]], aliases: [String: String],
                   peakMultipliers: [String: Double]) async throws -> JSON {
        var r = try request("v1/prices", method: "PUT", timeout: 10)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["currency": currency, "models": models,
                                                                 "aliases": aliases, "peak_multipliers": peakMultipliers])
        let (_, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw BackendError.http(http.statusCode, nil) }
        return .null
    }

    /// Refresh model names and public list prices. Daily throttling and stale
    /// fallback are owned by the backend; failures never clear the local table.
    func syncPrices() async throws -> JSON {
        let r = try request("v1/prices/sync", method: "POST", timeout: 25)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse,
              let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        guard http.statusCode == 200 else { throw BackendError.http(http.statusCode, json["last_error"].string) }
        return json
    }

    /// Budget config + estimate-based progress (GET/PUT /v1/budget). GET never
    /// triggers a collection; it uses the backend's current snapshot.
    func getBudget() async throws -> JSON {
        let r = try request("v1/budget", timeout: 10)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    /// nil amounts clear the budget (no alerts). Amounts travel as Decimal
    /// strings; the backend rejects anything non-numeric or negative.
    func putBudget(daily: String?, weekly: String?, multiplier: String) async throws -> JSON {
        var r = try request("v1/budget", method: "PUT", timeout: 10)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["daily_cny": (daily as Any?) ?? NSNull(),
                                   "weekly_cny": (weekly as Any?) ?? NSNull(),
                                   "anomaly_multiplier": multiplier]
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    /// History export is derived from cached data, including sync rows on request.
    func exportHistory(format: String, scope: UsageScope = .local) async throws -> Data {
        let r = try request("v1/export/" + scope.routePrefix + format, timeout: 30)
        let (data, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw BackendError.invalidResponse }
        return data
    }

    /// Forecast landing scorecard over the local observation store.
    func forecastLandings() async throws -> JSON {
        let r = try request("v1/forecast/landings", timeout: 15)
        let (data, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    /// Manual announcement time: a fact only; the backend adds no probability.
    func postForecastAnnouncement(announcedAt: Double, note: String?) async throws -> JSON {
        var r = try request("v1/forecast/announcement", method: "POST", timeout: 10)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["announced_at": announcedAt]
        if let note, !note.isEmpty { body["note"] = note }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return json
    }

    /// Processes started by local harnesses (never any other process). Reads the process table on the
    /// backend; like activity() it cannot trigger a collection.
    func processes() async throws -> ProcessFeed {
        let r = try request("v1/processes", timeout: 15)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return ProcessFeed(json)
    }

    /// Recent session/turn activity. A lightweight local scan on the backend;
    /// unlike snapshot() this never triggers full account collection.
    func activity() async throws -> ActivityFeed {
        let r = try request("v1/activity", timeout: 30)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return ActivityFeed(json)
    }

    /// The redacted payload this device may upload (POST /v1/sync/payload).
    /// Raw JSON bytes: the sync client seals them exactly as they are. The
    /// settings travel with the moment each one changed here, so another
    /// device can tell whether its own value is the newer one.
    func syncPayload(localDevice: String, name: String, appVersion: String,
                     settings: SyncSettings) async throws -> Data {
        var r = try request("v1/sync/payload", method: "POST", timeout: 30)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["device": localDevice]
        let carried = settings.payload
        if !carried.isEmpty {
            body["settings"] = carried
            body["settings_times"] = settings.changedAt
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        return data
    }

    /// Hands a payload decrypted from the sync service to the backend
    /// (PUT /v1/sync/import). Own payloads restore only the usage archive.
    func importSync(localDevice: String, payload: Data, own: Bool = false) async throws {
        var r = try request("v1/sync/import", method: "PUT", timeout: 60)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let object = try JSONSerialization.jsonObject(with: payload)
        r.httpBody = try JSONSerialization.data(withJSONObject: ["local_device": localDevice,
                                                                 "payload": object, "own": own])
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
    }

    /// The user left the sync space: the backend forgets every other device's
    /// rows and the quota history it kept only for sync (POST /v1/sync/reset).
    func resetSync() async throws {
        try await syncPost("v1/sync/reset", [:])
    }

    /// One other device was taken out of the space: the backend drops what it
    /// had sent (POST /v1/sync/forget). This device's own rows are never
    /// stored, so there is nothing to forget for it.
    func forgetSyncDevice(_ device: String) async throws {
        try await syncPost("v1/sync/forget", ["device": device])
    }

    func reconcileSync(localDevice: String, manifest: [SyncDeviceManifest], imported: Set<String>) async throws {
        let devices: [[String: Any]] = manifest.map { entry in
            var device: [String: Any] = ["device": entry.deviceID]
            if imported.contains(entry.deviceID) { device["uploaded_at"] = entry.updatedAt.timeIntervalSince1970 }
            return device
        }
        try await syncPost("v1/sync/reconcile", ["local_device": localDevice, "devices": devices])
    }

    private func syncPost(_ path: String, _ body: [String: Any]) async throws {
        var r = try request(path, method: "POST", timeout: 20)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
    }

    /// Local rows plus the remote devices' merged projection
    /// (GET /v1/sync/history). Used by the account view to show quota
    /// observations that came from another Mac.
    func syncHistory() async throws -> JSON {
        let r = try request("v1/sync/history", timeout: 20)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        do { return try JSONDecoder().decode(JSON.self, from: data) }
        catch { throw BackendError.invalidResponse }
    }

    /// The desktop pet's current frame (raw JSON, forwarded to the web view). Cheap: it only interprets
    /// cached data and never triggers a collection.
    func petFrame() async throws -> Data {
        let r = try request("v1/pet", timeout: 10)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else { throw BackendError.http(http.statusCode, nil) }
        return data
    }

    /// Hook-style events for the pet (focus timer, price sync ...). In-memory on the backend, never persisted.
    func petEvent(_ payload: [String: Any]) async throws {
        var r = try request("v1/pet/events", method: "POST", timeout: 5)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw BackendError.invalidResponse }
    }

    func putPetPreferences(_ preferences: [String: Any]) async throws {
        var r = try request("v1/pet/preferences", method: "PUT", timeout: 5)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: preferences)
        let (_, resp) = try await Self.session.data(for: r)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw BackendError.invalidResponse }
    }

    /// Render last-known data while startup credentials and the fresh snapshot load.
    /// Older backends and first launches may return 404 for this projection.
    func cachedSnapshot() async throws -> Snapshot {
        Snapshot(try await projection("v1/snapshot/cached", timeout: 4))
    }

    func snapshot(force: Bool) async throws -> Snapshot {
        let r = try request(force ? "v1/refresh" : "v1/snapshot", method: force ? "POST" : "GET", timeout: 120)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) } catch { throw BackendError.unreachable }
        guard let http = resp as? HTTPURLResponse else { throw BackendError.invalidResponse }
        if http.statusCode == 401 { throw BackendError.unauthorized }
        guard http.statusCode == 200 else {
            let err = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].string
            throw BackendError.http(http.statusCode, err)
        }
        guard let json = try? JSONDecoder().decode(JSON.self, from: data) else { throw BackendError.invalidResponse }
        return Snapshot(json)
    }
}

/// The loopback backend is where a sync payload comes from and where a
/// decrypted payload goes back to.
extension BackendClient: SyncBackend {}

/// Owns a backend child process when none is already running.
final class BackendProcess {
    private var process: Process?
    var isOwned: Bool { process?.isRunning == true }

    private static var bundledExecutable: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("backend/agent-meter-backend"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// Explicit development override first, then a writable data directory for
    /// the bundled backend. Installing or updating the app preserves this data.
    static func projectDirectory() -> URL? {
        var candidates: [String] = []
        if let v = ProcessInfo.processInfo.environment["AGENT_METER_HOME"],
           FileManager.default.fileExists(atPath: URL(fileURLWithPath: v).appendingPathComponent("agent_meter/__init__.py").path) {
            return URL(fileURLWithPath: v)
        }
        if bundledExecutable != nil {
            guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
            let data = support.appendingPathComponent("AgentMeter", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                return data
            } catch { return nil }
        }
        if let v = UserDefaults.standard.string(forKey: "projectDirectory") { candidates.append(v) }
        if let v = Bundle.main.object(forInfoDictionaryKey: "AgentMeterProjectDir") as? String { candidates.append(v) }
        var dir = Bundle.main.executableURL?.deletingLastPathComponent()
        for _ in 0..<8 {
            guard let d = dir else { break }
            candidates.append(d.path)
            dir = d.deletingLastPathComponent()
        }
        return candidates.lazy.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("agent_meter/__init__.py").path) }
    }

    /// GUI apps inherit a minimal PATH; add the places the backend's CLIs live.
    private static func searchPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extra = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin",
                     home + "/.local/bin", home + "/.kimi-code/bin",
                     "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existing = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (extra + existing).filter { seen.insert($0).inserted }.joined(separator: ":")
    }

    func start(project: URL) throws {
        let runtime = project.appendingPathComponent(".runtime")
        try? FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let logURL = runtime.appendingPathComponent("menubar-backend.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let log = try? FileHandle(forWritingTo: logURL)

        let p = Process()
        // A login shell picks up credentials exported in the user's profile
        // (MINIMAX_TOKEN_PLAN_KEY, DEEPSEEK_API_KEY); exec keeps the PID.
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // A build on a development port does not start the Kimi helper: that belongs to the installed app.
        let flags = BackendClient.port == BackendClient.defaultPort ? "--start-kimi-server" : "--port \(BackendClient.port)"
        if Self.bundledExecutable != nil,
           !FileManager.default.fileExists(atPath: project.appendingPathComponent("agent_meter/__init__.py").path) {
            p.arguments = ["-lc", "export PATH=\"$AGENT_METER_PATH:$PATH\"; exec \"$AGENT_METER_BACKEND\" serve \(flags)"]
            // The path is passed as data, so spaces and shell characters in an
            // installation directory cannot alter the command.
        } else {
            p.arguments = ["-lc", "export PATH=\"$AGENT_METER_PATH:$PATH\"; exec python3 -m agent_meter serve \(flags)"]
        }
        p.currentDirectoryURL = project
        var env = ProcessInfo.processInfo.environment
        env["AGENT_METER_PATH"] = Self.searchPath()
        env["PATH"] = Self.searchPath()
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        if let executable = Self.bundledExecutable { env["AGENT_METER_BACKEND"] = executable.path }
        p.environment = env
        p.standardOutput = log ?? FileHandle.nullDevice
        p.standardError = log ?? FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw BackendError.startFailed }
        process = p
    }

    func stop() {
        guard let p = process, p.isRunning else { return }
        p.terminate()
        p.waitUntilExit()
        process = nil
    }
}
