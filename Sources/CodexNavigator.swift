import AppKit
import Foundation

enum CodexNavigationResult: Equatable, Sendable {
    case activatedDesktopApp
    case fallbackToMonitorWall
}

/// Brings the Codex desktop app forward when available; otherwise signals the
/// caller to open the session drawer directly in the local monitor wall.
enum CodexNavigator {
    private static let desktopBundleIDs = [
        "com.openai.codex",
        "com.openai.codex.desktop",
    ]

    @MainActor
    static func openSession(_ session: MonitorSession, beforeActivate: (() -> Void)? = nil) -> CodexNavigationResult {
        if let app = self.findRunningCodexApp() {
            beforeActivate?()
            if app.isHidden {
                app.unhide()
            }
            _ = app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            return .activatedDesktopApp
        }
        return .fallbackToMonitorWall
    }

    @MainActor
    private static func findRunningCodexApp() -> NSRunningApplication? {
        for bid in self.desktopBundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .first(where: { !$0.isTerminated }) {
                return app
            }
        }
        return NSWorkspace.shared.runningApplications.first { app in
            guard !app.isTerminated else { return false }
            let name = (app.localizedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return name == "codex"
        }
    }
}
