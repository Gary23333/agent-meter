import Combine
import Sparkle
import SwiftUI

/// Sparkle 更新封装：后台定期检查 + 面板内横幅提醒（温和提醒，不弹模态窗口）。
///
/// - 后台每 `checkInterval` 检查一次，发现新版本时只在面板顶部显示横幅；
/// - 横幅可「立即更新」（打开 Sparkle 更新窗口）、「稍后提醒」（24 小时后再提示同一版本）、
///   「忽略此版本」（该版本不再提示，更新的版本仍会提示）；
/// - 手动「检查更新…」仍走 Sparkle 标准界面。
@MainActor
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    static let checkInterval: TimeInterval = 4 * 3600
    static let remindInterval: TimeInterval = 24 * 3600

    private enum Key {
        static let skippedVersion = "update.skippedVersion"
        static let snoozedVersion = "update.snoozedVersion"
        static let snoozedUntil = "update.snoozedUntil"
    }

    @Published private(set) var canCheckForUpdates = false
    /// Sparkle 最近一次检查发现、尚未安装的新版本（显示用版本号）。
    @Published private(set) var availableVersion: String?
    @Published private(set) var lastChecked: Date?
    /// 用户操作后刷新横幅可见性。
    @Published private var stateTick = 0

    private var controller: SPUStandardUpdaterController?
    private let defaults = UserDefaults.standard

    var isConfigured: Bool { controller != nil }

    func start() {
        guard controller == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") is String,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") is String else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                      userDriverDelegate: self)
        self.controller = controller
        controller.updater.updateCheckInterval = Self.checkInterval
        lastChecked = controller.updater.lastUpdateCheckDate
        controller.startUpdater()
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .assign(to: &$canCheckForUpdates)
    }

    /// 当前应显示在横幅里的版本；已忽略或处于“稍后提醒”期内时为 nil。
    var bannerVersion: String? {
        _ = stateTick
        guard let version = availableVersion else { return nil }
        if defaults.string(forKey: Key.skippedVersion) == version { return nil }
        if defaults.string(forKey: Key.snoozedVersion) == version,
           let until = defaults.object(forKey: Key.snoozedUntil) as? Date, until > Date() { return nil }
        return version
    }

    /// 手动检查（Sparkle 标准界面）；也用于横幅的“立即更新”。
    func checkForUpdates() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        StatusBarController.shared.closePanel()
        controller.checkForUpdates(nil)
    }

    func remindLater() {
        guard let version = availableVersion else { return }
        defaults.set(version, forKey: Key.snoozedVersion)
        defaults.set(Date().addingTimeInterval(Self.remindInterval), forKey: Key.snoozedUntil)
        stateTick += 1
    }

    func skipCurrentVersion() {
        guard let version = availableVersion else { return }
        defaults.set(version, forKey: Key.skippedVersion)
        stateTick += 1
    }

    fileprivate func found(version: String) {
        availableVersion = version
        lastChecked = controller?.updater.lastUpdateCheckDate ?? Date()
        stateTick += 1
    }

    fileprivate func notFound() {
        availableVersion = nil
        lastChecked = controller?.updater.lastUpdateCheckDate ?? Date()
        stateTick += 1
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in self.found(version: version) }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in self.notFound() }
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    /// 声明支持温和提醒：定时检查发现更新时不抢焦点弹窗，由面板横幅提示。
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// 定时（非用户发起）检查发现更新时，交给面板内横幅，不弹 Sparkle 窗口。
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject private var updater = AppUpdater.shared

    var body: some View {
        if updater.isConfigured {
            Button(updater.availableVersion.map { "检查更新…（新版本 \($0)）" } ?? "检查更新…") {
                updater.checkForUpdates()
            }
            .disabled(!updater.canCheckForUpdates)
        }
    }
}

/// 面板顶部的更新提醒横幅。
struct UpdateBanner: View {
    @ObservedObject private var updater = AppUpdater.shared

    var body: some View {
        Group {
            if let version = updater.bannerVersion {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text("发现新版本 \(version)")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 8)
                    Button("忽略") { withAnimation { updater.skipCurrentVersion() } }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("忽略此版本，更新的版本仍会提醒")
                    Button("稍后") { withAnimation { updater.remindLater() } }
                        .controlSize(.small)
                        .help("24 小时后再提醒")
                    Button("立即更新") { updater.checkForUpdates() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.12))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: updater.bannerVersion)
    }
}
