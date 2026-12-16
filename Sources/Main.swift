import AppKit
import SwiftUI

@main
@MainActor
final class AgentMonitorBarMain {
    private static var delegateStorage: AppDelegate?

    static func main() {
        // Process-local smoke check for CI and build verification:
        // no UI, network, TCC, or single-instance side effects.
        if CommandLine.arguments.contains("--self-check") {
            let signature = StatusBarSignature(
                running: [],
                history: [],
                isOffline: false,
                hubOrigin: MonitorLogic.defaultHubOrigin
            )
            let codex = MonitorSession(id: "codex-smoke", title: "Codex Smoke", engine: "codex", status: "运行中", isRunning: true)
            let agy = MonitorSession(id: "agy-smoke", title: "AGY Smoke", engine: "agy", status: "运行中", isRunning: true)
            let sub = MonitorSession(id: "sub-smoke", title: "Subagent", engine: "codex", status: "运行中", isRunning: true, isSubagent: true, parentID: "codex-smoke")
            let partitioned = MonitorLogic.partitionSessions([codex, agy, sub])
            guard signature.icon == .idle,
                  signature.label == "任务",
                  MonitorLogic.defaultHubOrigin == "http://127.0.0.1:18865",
                  partitioned.running.count == 2 else {
                exit(1)
            }
            let bundleID = Bundle.main.bundleIdentifier ?? "io.github.agentmonitorbar.app"
            print("Agent MonitorBar self-check passed (\(bundleID))")
            return
        }

        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.agentmonitorbar.app"
        let toggleNotification = Notification.Name("\(bundleID).togglePanel")
        let runningOthers = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !runningOthers.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(
                toggleNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            return
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate(toggleNotificationName: toggleNotification)
        Self.delegateStorage = delegate
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let toggleNotificationName: Notification.Name
    private var statusItem: NSStatusItem?
    private let panelController = MenuPanelController()
    private let backendManager = EmbeddedBackendManager()
    private lazy var store = MonitorStore(client: MonitorClient(), backendManager: self.backendManager)
    private var keyMonitor: Any?
    private var statusGate = ChangeGate<StatusBarSignature>()
    private var icons: [StatusBarSignature.Icon: NSImage] = [:]
    private let titleFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
    private let attentionFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .bold)

    init(toggleNotificationName: Notification.Name) {
        self.toggleNotificationName = toggleNotificationName
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        self.setupMainMenu()
        self.setupStatusItem()
        self.bindStore()
        self.registerSingleInstanceNotification()
        self.installShortcutMonitor()
        self.store.start()
        self.updateStatusBarDisplay()
    }

    func applicationWillTerminate(_ notification: Notification) {
        self.store.stop()
        if let keyMonitor = self.keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        self.togglePanel()
        return false
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(self.statusButtonClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            self.panelController.attachStatusButton(button)
        }
        self.statusItem = item
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "切换任务监控面板", action: #selector(self.togglePanelAction), keyEquivalent: "m")
        appMenu.addItem(withTitle: "立即刷新", action: #selector(self.refreshNowAction), keyEquivalent: "r")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 Agent MonitorBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func bindStore() {
        self.panelController.onVisibilityChanged = { [weak self] visible in
            self?.store.isPanelVisible = visible
        }
        self.store.onClosePanel = { [weak self] in
            self?.panelController.close()
        }
        self.store.onStatusDisplayChanged = { [weak self] in
            self?.updateStatusBarDisplay()
        }
        self.store.onLayoutSizeMayChange = { [weak self] in
            guard let self, self.panelController.isShown else { return }
            self.panelController.relayoutIfNeeded()
        }
    }

    private func registerSingleInstanceNotification() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(self.handleToggleNotification),
            name: self.toggleNotificationName,
            object: nil
        )
    }

    @objc private func handleToggleNotification(_ notification: Notification) {
        self.togglePanel()
    }

    private func installShortcutMonitor() {
        self.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "r" {
                self.store.refreshNow()
                return nil
            }
            return event
        }
    }

    private func updateStatusBarDisplay() {
        guard let button = self.statusItem?.button else { return }
        let state = self.store.statusSignature
        guard self.statusGate.accept(state) else { return }
        if self.icons[state.icon] == nil {
            self.icons[state.icon] = StatusBarBadgeRenderer.makeIcon(for: state.icon)
        }
        button.image = self.icons[state.icon]
        button.setAccessibilityLabel(state.accessibilityDescription)
        button.attributedTitle = StatusBarBadgeRenderer.attributedTitle(
            for: state,
            baseFont: self.titleFont,
            emphasisFont: self.attentionFont
        )
        button.toolTip = state.tooltip
    }

    @objc private func statusButtonClicked(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            self.showContextMenu()
            return
        }
        self.togglePanel()
    }

    @objc private func togglePanelAction() {
        self.togglePanel()
    }

    @objc private func refreshNowAction() {
        self.store.refreshNow()
    }

    @objc private func openMonitorWallAction() {
        self.store.openMonitorWall()
    }

    @objc private func toggleLaunchAtLoginAction() {
        self.store.setLaunchAtLogin(!self.store.launchAtLogin)
    }

    private func showContextMenu() {
        self.panelController.close()
        let menu = NSMenu()
        menu.addItem(withTitle: "打开任务监控面板", action: #selector(self.togglePanelAction), keyEquivalent: "")
        menu.addItem(withTitle: "立即刷新", action: #selector(self.refreshNowAction), keyEquivalent: "r")
        menu.addItem(withTitle: "在浏览器中打开监控大屏", action: #selector(self.openMonitorWallAction), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        let loginItem = NSMenuItem(
            title: "开机自动启动",
            action: #selector(self.toggleLaunchAtLoginAction),
            keyEquivalent: ""
        )
        loginItem.state = self.store.launchAtLogin ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "退出 Agent MonitorBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        for item in menu.items {
            if item.action != #selector(NSApplication.terminate(_:)) {
                item.target = self
            }
        }
        self.statusItem?.menu = menu
        self.statusItem?.button?.performClick(nil)
        self.statusItem?.menu = nil
    }

    private func togglePanel() {
        self.panelController.toggle(rootView: self.makeRootView())
    }

    private func makeRootView() -> MenuPanelRootView {
        MenuPanelRootView(
            store: self.store,
            onClosePanel: { [weak self] in
                self?.panelController.close()
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        )
    }
}
