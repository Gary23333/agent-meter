import Foundation
import Security

/// Non-secret, per-account session health shown in the connections window.
enum SessionIssue: Equatable, Sendable {
    case authorizationRequired
    case invalidData
    case readFailed(OSStatus)
    case saveFailed
    case renewalRetryScheduled(failures: Int)
    case renewalPaused(failures: Int)
    case renewalSaveFailed
    case disconnectFailed

    init(readFailure: SessionReadFailure) {
        switch readFailure {
        case .authorizationRequired: self = .authorizationRequired
        case .invalidData: self = .invalidData
        case .other(let status): self = .readFailed(status)
        case .notFound: self = .invalidData
        }
    }

    var title: String {
        switch self {
        case .authorizationRequired: return "需要钥匙串授权"
        case .invalidData: return "保存的登录数据不可读"
        case .readFailed: return "钥匙串读取失败"
        case .saveFailed: return "钥匙串保存失败"
        case .renewalRetryScheduled: return "续期失败，稍后重试"
        case .renewalPaused: return "自动续期已暂停"
        case .renewalSaveFailed: return "续期凭据保存失败"
        case .disconnectFailed: return "断开未完全完成"
        }
    }

    var detail: String {
        switch self {
        case .authorizationRequired: return "点“授权读取”后才会请求钥匙串权限，不需要重新登录网站。"
        case .invalidData: return "原登录仍保留在钥匙串中，可重新登录以替换。"
        case .readFailed(let status): return "Security framework OSStatus \(status)。"
        case .saveFailed: return "未更新内存或后端；输入和原钥匙串内容均已保留。"
        case .renewalRetryScheduled(let failures): return "第 \(failures) 次未捕获到新凭据，将自动退避重试。"
        case .renewalPaused(let failures): return "连续 \(failures) 次未捕获到新凭据，网站登录可能已失效。可手动重试或重新登录。"
        case .renewalSaveFailed: return "已捕获新凭据，但钥匙串写入失败；不会记为续期成功。"
        case .disconnectFailed: return "已停止使用该登录；部分本机数据尚未清理，可重试断开。"
        }
    }
}

struct StoredSessionScan: Sendable {
    var sessions: [String: [String: String]] = [:]
    var failures: [String: SessionReadFailure] = [:]
}

/// Monotonic per-slot token used to reject completions from an older login,
/// authorization recovery, renewal, or disconnect operation.
struct SessionGeneration {
    private var values: [String: Int] = [:]

    func current(_ slot: String) -> Int { values[slot] ?? 0 }

    mutating func advance(_ slot: String) -> Int {
        let next = current(slot) + 1
        values[slot] = next
        return next
    }

    func accepts(_ generation: Int, for slot: String) -> Bool {
        generation == current(slot)
    }
}

/// The Keychain write is the commit point. Cache and backend publication are
/// deliberately separate steps so a failed write cannot look connected.
struct SessionSaveCoordinator {
    let persist: () throws -> Void
    let cache: () -> Void
    let publish: () -> Void

    func save() throws {
        try persist()
        cache()
        publish()
    }
}

enum RenewalPolicy {
    static let maxFailures = 3
    static let retryWait: TimeInterval = 10 * 60

    static func issue(failures: Int) -> SessionIssue? {
        guard failures > 0 else { return nil }
        return failures >= maxFailures
            ? .renewalPaused(failures: failures)
            : .renewalRetryScheduled(failures: failures)
    }

    static func allowsAutomaticAttempt(failures: Int, lastFailure: Date?, now: Date) -> Bool {
        guard failures < maxFailures else { return false }
        if let lastFailure, now.timeIntervalSince(lastFailure) < retryWait { return false }
        return true
    }
}
