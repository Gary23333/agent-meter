import AppKit
import SwiftUI

/// 年终总结独立窗口（单例），激活方式与 ReportWindow 一致。
@MainActor
enum YearSummaryWindow {
    private static var window: NSWindow?
    private static let delegate = ReleaseOnClose()

    private final class ReleaseOnClose: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            YearSummaryWindow.window?.contentViewController = nil
            YearSummaryWindow.window = nil
        }
    }

    static func show() {
        guard YearSummaryRules.isAvailable() else { return }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 840),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = YearSummaryRules.title
            w.isReleasedWhenClosed = false
            w.delegate = delegate
            w.contentViewController = NSHostingController(rootView: YearSummaryView().environment(UsageStore.shared))
            w.minSize = NSSize(width: 880, height: 660)
            w.center()
            window = w
        }
        StatusBarController.shared.closePanel()
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // accessory 应用单靠 NSApp.activate 可能延迟：立即抢焦点，再在下一轮 runloop 补两次。
        activate(window)
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            activate(window)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak window] in
                guard let window else { return }
                activate(window)
            }
        }
    }

    private static func activate(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        window.makeKey()
    }
}
