import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// 2026 年终总结窗口：顶部窄栏 + 下方单文件 3D 页面。
struct YearSummaryView: View {
    @Environment(UsageStore.self) private var store
    private var theme: PanelTheme { store.theme }

    private enum Content {
        case loading
        case ready(html: String)
        case empty
        case failed(String)
    }

    @State private var content: Content = .loading
    @State private var throughDay: String?
    @State private var summaryYear = YearSummaryRules.year
    @State private var toast: String?

    private var isLoading: Bool {
        if case .loading = content { return true }
        return false
    }

    private var isReady: Bool {
        if case .ready = content { return true }
        return false
    }

    private var subtitle: String {
        guard let throughDay, !throughDay.isEmpty else { return YearSummaryRules.dateRange }
        return "\(YearSummaryRules.dateRange) · 数据截至 \(throughDay)"
    }

    private let spaceBg = Color(red: 0.027, green: 0.039, blue: 0.09)
    private let inkPrimary = Color(red: 0.93, green: 0.96, blue: 1.0)
    private let inkSecondary = Color(red: 0.70, green: 0.77, blue: 0.89)
    private let inkTertiary = Color(red: 0.52, green: 0.60, blue: 0.74)

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            bodyContent
        }
        .frame(minWidth: 880, minHeight: 660)
        .background(spaceBg)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .top) { toastView }
        .task { await load() }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(spacing: 12) {
            // 左侧留出 macOS 红黄绿交通灯位置（.fullSizeContentView）
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.37, green: 0.95, blue: 1.0),
                                                      Color(red: 0.55, green: 0.42, blue: 1.0),
                                                      Color(red: 1.0, green: 0.37, blue: 0.69)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text("AM").font(.system(size: 11, weight: .heavy, design: .rounded)).foregroundStyle(Color(red: 0.03, green: 0.06, blue: 0.14))
                }
                .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        Text(YearSummaryRules.title)
                            .font(theme.font(14, weight: .semibold))
                            .foregroundStyle(inkPrimary)
                        Text("深空年度星图")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(red: 0.45, green: 0.90, blue: 1.0))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Color(red: 0.13, green: 0.91, blue: 1.0).opacity(0.12)))
                    }
                    Text(subtitle)
                        .font(theme.font(11))
                        .foregroundStyle(inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                headerButton("全屏", systemImage: "arrow.up.left.and.arrow.down.right") { toggleFullScreen() }
                    .help("切换原生全屏（⌃⌘F）")
                    .keyboardShortcut("f", modifiers: [.command, .control])
                headerButton("重新读取", systemImage: "arrow.clockwise", disabled: isLoading) {
                    Task { await load() }
                }
                .help("重新读取年度数据并刷新页面（⌘R）")
                .keyboardShortcut("r", modifiers: .command)
                headerButton("导出 HTML…", systemImage: "square.and.arrow.up", disabled: !isReady) { export() }
                    .help("把当前页面导出为可离线打开的单个 HTML 文件（⌘E）")
                    .keyboardShortcut("e", modifiers: .command)
            }
        }
        .padding(.leading, 78)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 9)
        .background(spaceBg)
    }

    private func headerButton(_ title: String, systemImage: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 10.5, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(disabled ? inkTertiary : inkPrimary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(disabled ? 0.04 : 0.09)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func toggleFullScreen() {
        let target = NSApp.windows.first { $0.title == YearSummaryRules.title && $0.isVisible } ?? NSApp.keyWindow
        target?.toggleFullScreen(nil)
    }

    @ViewBuilder private var toastView: some View {
        if let toast {
            Text(toast)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(.black.opacity(0.68)))
                .padding(.top, 52)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    // MARK: 内容

    @ViewBuilder private var bodyContent: some View {
        switch content {
        case .loading:
            statusPane {
                ProgressView().controlSize(.regular)
                Text("正在读取 \(YearSummaryRules.year) 年度数据…")
                    .font(theme.font(12))
                    .foregroundStyle(inkSecondary)
            }
        case .empty:
            statusPane {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 28))
                    .foregroundStyle(inkTertiary)
                Text("\(YearSummaryRules.year) 年还没有可总结的用量")
                    .font(theme.font(13, weight: .semibold))
                    .foregroundStyle(inkPrimary)
                Text("等有使用记录后，点「重新读取」再看。")
                    .font(theme.font(11))
                    .foregroundStyle(inkSecondary)
                headerButton("重新读取", systemImage: "arrow.clockwise") { Task { await load() } }
            }
        case .failed(let message):
            statusPane {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.orange)
                Text("暂时无法读取年终总结")
                    .font(theme.font(13, weight: .semibold))
                    .foregroundStyle(inkPrimary)
                Text(message)
                    .font(theme.font(11))
                    .foregroundStyle(inkSecondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 520)
                headerButton("重试", systemImage: "arrow.clockwise") { Task { await load() } }
            }
        case .ready(let html):
            YearSummaryWebView(html: html) { result in
                handleShareCard(result)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func statusPane<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 10) { content() }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 数据与导出

    @MainActor
    private func load() async {
        content = .loading
        throughDay = nil
        do {
            guard let root = YearSummaryResources.root() else {
                throw YearSummaryHTML.AssemblyError.missingResources
            }
            guard let json = try await store.fetchYearSummary(year: YearSummaryRules.year) else {
                content = .empty
                return
            }
            let payload = YearSummaryPayload(json)
            let html = try YearSummaryHTML.assemble(root: root, data: json)
            summaryYear = payload.year
            throughDay = payload.throughDay
            content = .ready(html: html)
        } catch {
            content = .failed(error.localizedDescription)
        }
    }

    private func export() {
        guard case .ready(let html) = content else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.canCreateDirectories = true
        panel.title = "导出\(YearSummaryRules.title)"
        panel.nameFieldStringValue = YearSummaryRules.exportFilename(year: summaryYear)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try html.write(to: url, atomically: true, encoding: .utf8)
            show("已导出 \(url.lastPathComponent)")
        } catch {
            show("导出失败：\(error.localizedDescription)")
        }
    }

    private func handleShareCard(_ result: Result<YearSummaryShareCard.Message, YearSummaryShareCard.ParseError>) {
        switch result {
        case .failure(let error):
            show("保存分享卡失败：\(error.localizedDescription)")
        case .success(let card):
            saveShareCard(card)
        }
    }

    private func saveShareCard(_ card: YearSummaryShareCard.Message) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.title = YearSummaryRules.shareCardSaveTitle(year: summaryYear)
        panel.nameFieldStringValue = card.fileName
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try card.data.write(to: url, options: .atomic)
            show("已保存 \(url.lastPathComponent)")
        } catch {
            show("保存失败：\(error.localizedDescription)")
        }
    }

    private func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if toast == message { toast = nil }
        }
    }
}

/// 单文件 HTML 的 WebKit 宿主；content 不变时不重复加载，避免 3D 场景重建。
private struct YearSummaryWebView: NSViewRepresentable {
    let html: String
    let onShareCard: (Result<YearSummaryShareCard.Message, YearSummaryShareCard.ParseError>) -> Void

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.onShareCard = onShareCard
        return coordinator
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: YearSummaryShareCard.handlerName)
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = false
        view.underPageBackgroundColor = NSColor(srgbRed: 0.02, green: 0.024, blue: 0.059, alpha: 1)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.onShareCard = onShareCard
        guard context.coordinator.loadedHTML != html else { return }
        context.coordinator.loadedHTML = html
        nsView.loadHTMLString(html, baseURL: nil)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: YearSummaryShareCard.handlerName)
        coordinator.onShareCard = nil
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loadedHTML: String?
        var onShareCard: ((Result<YearSummaryShareCard.Message, YearSummaryShareCard.ParseError>) -> Void)?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == YearSummaryShareCard.handlerName else { return }
            let body = message.body
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onShareCard = self.onShareCard,
                          let result = YearSummaryShareCard.parse(body: body) else { return }
                    onShareCard(result)
                }
            }
        }
    }
}
