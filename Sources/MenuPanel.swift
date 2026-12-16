import AppKit
import SwiftUI

final class FloatingMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class MenuPanelController: NSObject, NSWindowDelegate {
    static let hostingSizingOptions: NSHostingSizingOptions = [.intrinsicContentSize]
    private var panel: FloatingMenuPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var relayoutScheduled = false
    private weak var statusButton: NSStatusBarButton?
    var onVisibilityChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(self.screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func screenParametersChanged(_ notification: Notification) { self.relayoutIfNeeded() }

    var isShown: Bool {
        self.panel?.isVisible ?? false
    }

    func attachStatusButton(_ button: NSStatusBarButton?) {
        self.statusButton = button
    }

    func toggle<Content: View>(rootView: Content) {
        if self.isShown {
            self.close()
        } else {
            self.show(rootView: rootView)
        }
    }

    func show<Content: View>(rootView: Content) {
        let wrapped = AnyView(rootView)
        let panel: FloatingMenuPanel
        if let existing = self.panel {
            panel = existing
        } else {
            let hosting = NSHostingView(rootView: wrapped)
            hosting.translatesAutoresizingMaskIntoConstraints = true
            hosting.autoresizingMask = [.width, .height]
            hosting.sizingOptions = Self.hostingSizingOptions
            let created = FloatingMenuPanel(
                contentRect: NSRect(x: 0, y: 0, width: 536, height: 500),
                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.level = .statusBar
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = true
            created.hidesOnDeactivate = false
            created.delegate = self
            created.contentView = hosting
            self.panel = created
            self.hostingView = hosting
            panel = created
        }

        self.resizeAndPosition(panel: panel)
        panel.makeKeyAndOrderFront(nil)
        self.installMonitors()
        self.onVisibilityChanged?(true)
    }

    func relayoutIfNeeded() {
        guard self.isShown, !self.relayoutScheduled else { return }
        self.relayoutScheduled = true
        // Let SwiftUI apply the observed model changes, preserving the root's
        // scroll/hover state instead of rebuilding its hosting hierarchy.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.relayoutScheduled = false
            guard let panel = self.panel, panel.isVisible else { return }
            self.resizeAndPosition(panel: panel)
        }
    }

    func windowDidChangeScreen(_ notification: Notification) { self.relayoutIfNeeded() }
    func windowDidChangeScreenProfile(_ notification: Notification) { self.relayoutIfNeeded() }

    func close() {
        let wasShown = self.isShown
        self.removeMonitors()
        self.panel?.orderOut(nil)
        if wasShown {
            self.onVisibilityChanged?(false)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        self.close()
    }

    private func resizeAndPosition(panel: NSPanel) {
        let anchorFrame: CGRect
        let visibleFrame: CGRect
        if let button = self.statusButton, let buttonWindow = button.window {
            let rectInWindow = button.convert(button.bounds, to: nil)
            anchorFrame = buttonWindow.convertToScreen(rectInWindow)
            visibleFrame = buttonWindow.screen?.visibleFrame
                ?? NSScreen.main?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        } else {
            let screen = NSScreen.main ?? NSScreen.screens.first
            visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            anchorFrame = CGRect(x: visibleFrame.maxX - 180, y: visibleFrame.maxY, width: 40, height: 24)
        }

        Self.layoutPanel(panel, anchorFrame: anchorFrame, visibleFrame: visibleFrame)
    }

    static func layoutPanel(_ panel: NSPanel, anchorFrame: CGRect, visibleFrame: CGRect) {
        guard let contentView = panel.contentView else { return }
        let maxSize = MenuPlacement.constrainedSize(CGSize(width: 536, height: 760), visibleFrame: visibleFrame)
        let width = maxSize.width
        if contentView.frame.width != width {
            contentView.setFrameSize(CGSize(width: width, height: contentView.frame.height))
        }
        contentView.layoutSubtreeIfNeeded()
        let desired = CGSize(width: width, height: max(240, min(maxSize.height, contentView.fittingSize.height)))
        let frame = MenuPlacement.frame(desiredSize: desired, anchorFrame: anchorFrame, visibleFrame: visibleFrame)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        let expectedContentFrame = NSRect(origin: .zero, size: panel.contentRect(forFrameRect: frame).size)
        if contentView.frame != expectedContentFrame {
            contentView.frame = expectedContentFrame
            contentView.layoutSubtreeIfNeeded()
        }
    }

    private func installMonitors() {
        self.removeMonitors()
        self.localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                self?.close()
                return nil
            }
            return event
        }
        self.globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            let screenPoint = NSEvent.mouseLocation
            if panel.frame.contains(screenPoint) {
                return
            }
            if let button = self.statusButton, let buttonWindow = button.window {
                let rectInWindow = button.convert(button.bounds, to: nil)
                let buttonScreenRect = buttonWindow.convertToScreen(rectInWindow)
                if buttonScreenRect.contains(screenPoint) {
                    return
                }
            }
            self.close()
        }
    }

    private func removeMonitors() {
        if let localMonitor = self.localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor = self.globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }
}
