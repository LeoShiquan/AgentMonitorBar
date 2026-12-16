import AppKit
@preconcurrency import ApplicationServices
import Foundation
import os

enum AntigravityNavigationResult: Equatable, Sendable {
    case launched
    case needsAccessibilityPermission
    case appNotFound
}

enum AntigravityNavigator {
    private static let bundleIDs = ["com.google.antigravity", "com.google.antigravity.insiders"]
    private static let coordinator = NavigationCoordinator()
    private static let cache = AXNavigationCache()
    private static let logger = Logger(subsystem: "io.github.agentmonitorbar.app", category: "navigator")
    @MainActor private static var hasAutoPrompted = false
    @MainActor private static var permissionTask: Task<Void, Never>?

    static func isAccessibilityTrusted() -> Bool { AXIsProcessTrusted() }
    static func cancelNavigation() { self.coordinator.invalidate() }

    @MainActor @discardableResult
    static func requestAccessibilityPermission() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    @MainActor
    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    private static func performResetAndPrompt() {
        guard self.permissionTask == nil else { return }
        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.agentmonitorbar.app"
        self.permissionTask = Task {
            _ = await Task.detached(priority: .userInitiated) {
                BoundedProcess.run(executable: URL(fileURLWithPath: "/usr/bin/tccutil"),
                                   arguments: ["reset", "Accessibility", bundleID], timeout: 2)
            }.value
            self.permissionTask = nil
            _ = self.requestAccessibilityPermission()
            self.openAccessibilitySettings()
        }
    }

    @MainActor
    static func resetStaleAccessibilityRecordAndPrompt() {
        self.hasAutoPrompted = false
        self.performResetAndPrompt()
    }

    @MainActor
    static func isAntigravityAvailable() -> Bool {
        self.findRunningAntigravity() != nil || self.findInstalledBundleURL() != nil
    }

    @MainActor
    static func openConversation(
        conversationID: String?,
        title: String,
        beforeActivate: (() -> Void)? = nil
    ) -> AntigravityNavigationResult {
        // Even a request without an ID, or one requiring permission, cancels the
        // previous navigation. No accessibility IPC runs on the main thread.
        self.coordinator.invalidate()
        guard self.isAntigravityAvailable() else { return .appNotFound }
        guard self.isAccessibilityTrusted() else {
            if !self.hasAutoPrompted {
                self.hasAutoPrompted = true
                self.performResetAndPrompt()
            }
            return .needsAccessibilityPermission
        }
        // Close MonitorBar's own non-activating panel BEFORE activating Antigravity
        // and starting the background AX worker so our own keyThief is released first.
        beforeActivate?()
        let pid: pid_t?
        let cold: Bool
        if let running = self.findRunningAntigravity() {
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: running) }
            running.unhide()
            running.activate(options: [.activateAllWindows])
            pid = running.processIdentifier
            cold = false
        } else if let url = self.findInstalledBundleURL() {
            self.sendFocusDeepLink(to: url)
            pid = nil
            cold = true
        } else {
            return .appNotFound
        }
        let id = conversationID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty else { return .launched }
        let query = MonitorLogic.sanitizeQuickSearchQuery(title)
        self.coordinator.submit { ticket in
            self.navigate(initialPID: pid, cold: cold, conversationID: id, query: query, ticket: ticket)
        }
        return .launched
    }

    @MainActor
    private static func findRunningAntigravity() -> NSRunningApplication? {
        for id in self.bundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .first(where: { !$0.isTerminated && $0.activationPolicy == .regular }) { return app }
        }
        return nil
    }

    @MainActor
    private static func findInstalledBundleURL() -> URL? {
        self.bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    @MainActor
    private static func sendFocusDeepLink(to url: URL) {
        guard let focus = URL(string: "antigravity://focus") else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([focus], withApplicationAt: url, configuration: config, completionHandler: nil)
    }

    private static func navigate(initialPID: pid_t?, cold: Bool, conversationID: String,
                                 query: String, ticket: NavigationTicket) {
        let budget = NavigationBudget()
        var pid = initialPID
        for _ in 0..<30 where pid == nil {
            guard ticket.isCurrent, budget.isValid else { return }
            pid = DispatchQueue.main.sync { self.findRunningAntigravity()?.processIdentifier }
            guard ticket.isCurrent, budget.isValid else { return }
            if pid == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        guard let pid, pid > 0, ticket.isCurrent, budget.isValid else { return }
        let driver = AXNavigationSession(pid: pid, ticket: ticket, budget: budget, cache: self.cache)
        // Wait for our explicit activation, but never re-activate after a user
        // switches away during a scan or while the search UI is opening.
        for _ in 0..<20 {
            guard ticket.isCurrent, budget.isValid else { return }
            if driver.isActive { break }
            Thread.sleep(forTimeInterval: 0.025)
        }
        guard driver.isActive else { return }
        let firstAccess = self.cache.markInitialized(pid)
        var didEnableAX = false
        if firstAccess || cold {
            driver.enableAccessibility()
            didEnableAX = true
        }
        guard driver.isActive else { return }
        // The old main-thread window query now uses the same timed AX reader.
        if !driver.hasWindow() {
            DispatchQueue.main.sync {
                guard ticket.isCurrent, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let url = self.findRunningAntigravity()?.bundleURL else { return }
                self.sendFocusDeepLink(to: url)
            }
        }
        guard driver.isActive else { return }
        // If a previous Cmd+K search overlay was left open on screen, dismiss it first
        // so direct sidebar AXLink pressing is unobstructed and cleanly switches panes.
        if driver.focusedSearchInput() != nil {
            driver.dismissOpenSearchOverlay()
        }
        guard driver.isActive else { return }
        if let cached = self.cache.link(pid: pid, id: conversationID) {
            if driver.pressConversation(cached, id: conversationID) {
                self.logger.notice("navigation pressed cached sidebar link directly")
                return
            }
            self.cache.remove(pid: pid, id: conversationID)
        }
        var attempt = 0
        while driver.isActive {
            let scan = driver.findConversation(conversationID, logDiagnostics: attempt == 0)
            guard driver.isActive else { return }
            if let link = scan.link, driver.pressConversation(link, id: conversationID) {
                self.cache.store(link, pid: pid, id: conversationID)
                self.logger.notice("navigation pressed sidebar link directly (attempt=\(attempt, privacy: .public))")
                return
            }
            if !scan.populated && !didEnableAX {
                driver.enableAccessibility()
                didEnableAX = true
            }
            let status: AxLinkScanStatus = scan.populated ? .treeReadyLinkMissing : .treeNotReady
            guard budget.remainingReads > 800,
                  MonitorLogic.shouldRetrySidebarScan(status: status, attempt: attempt,
                      isColdLaunch: cold, isFirstAccessForPID: firstAccess || didEnableAX) else { break }
            guard driver.waitForChange() else { return }
            attempt += 1
        }
        guard driver.isActive, !query.isEmpty else { return }
        let selected = driver.quickSwitchViaCommandK(query: query)
        self.logger.notice(
            "navigation search finished: selected=\(selected, privacy: .public) queryLen=\(query.count, privacy: .public) readsLeft=\(budget.remainingReads, privacy: .public)"
        )
    }
}

/// Accessed exclusively on NavigationCoordinator's serial queue.
private final class AXNavigationCache: @unchecked Sendable {
    private var initialized: Set<pid_t> = []
    private var links: [String: AXUIElement] = [:]
    private var sidebarWebAreas: [pid_t: AXUIElement] = [:]

    func markInitialized(_ pid: pid_t) -> Bool {
        if self.initialized.count >= 16, !self.initialized.contains(pid) { self.initialized.removeAll() }
        return self.initialized.insert(pid).inserted
    }
    func link(pid: pid_t, id: String) -> AXUIElement? { self.links["\(pid):\(id)"] }
    func remove(pid: pid_t, id: String) { self.links.removeValue(forKey: "\(pid):\(id)") }
    func store(_ link: AXUIElement, pid: pid_t, id: String) {
        if self.links.count >= 32 { self.links.removeAll() }
        self.links["\(pid):\(id)"] = link
    }
    func storeSidebarWebArea(_ webArea: AXUIElement, for pid: pid_t) {
        if self.sidebarWebAreas.count >= 16, self.sidebarWebAreas[pid] == nil {
            self.sidebarWebAreas.removeAll()
        }
        self.sidebarWebAreas[pid] = webArea
    }
    func prioritizedWebAreas(_ webAreas: [AXUIElement], for pid: pid_t) -> [AXUIElement] {
        guard webAreas.count > 1,
              let preferred = self.sidebarWebAreas[pid],
              let idx = webAreas.firstIndex(where: { CFEqual($0, preferred) }),
              idx > 0 else {
            return webAreas
        }
        var reordered = [webAreas[idx]]
        reordered.reserveCapacity(webAreas.count)
        for (i, area) in webAreas.enumerated() where i != idx {
            reordered.append(area)
        }
        return reordered
    }
}

@MainActor
private struct PasteboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]
    let expectedChangeCount: Int

    static func captureAndWrite(_ query: String) -> PasteboardSnapshot {
        let pb = NSPasteboard.general
        let savedItems: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
        pb.clearContents()
        pb.setString(query, forType: .string)
        return PasteboardSnapshot(items: savedItems, expectedChangeCount: pb.changeCount)
    }

    func restoreIfUnchanged() {
        let pb = NSPasteboard.general
        guard pb.changeCount == self.expectedChangeCount else { return }
        pb.clearContents()
        guard !self.items.isEmpty else { return }
        let restored: [NSPasteboardItem] = self.items.compactMap { dict in
            guard !dict.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        if !restored.isEmpty {
            pb.writeObjects(restored)
        }
    }
}

private final class AXNavigationSession: QuickSearchDriving, KeyboardFocusRecovering {
    struct Input {
        let field: AXUIElement
        let scope: AXUIElement
        let popupRoot: AXUIElement
        let conversationSpecific: Bool
    }
    struct Result {
        let element: AXUIElement
        let conversationID: String
        let byURL: Bool
        let isFirstFilteredRow: Bool
    }
    private let pid: pid_t
    private let ticket: NavigationTicket
    private let budget: NavigationBudget
    private let cache: AXNavigationCache
    private let app: AXUIElement
    private var preOpenFocus: AXUIElement?
    private var lastRejectedFocus: AXUIElement?
    private(set) var didOpenSearchInSession = false
    private let candidateRoles: Set<String> = ["AXLink", "AXButton", "AXRow", "AXMenuItem", "AXCell"]
    private let leafRoles: Set<String> = ["AXStaticText", "AXImage", "AXScrollBar", "AXSplitter", "AXValueIndicator"]
    private let nonContainerShellRoles: Set<String> = [
        "AXStaticText", "AXImage", "AXButton", "AXLink", "AXCheckBox", "AXRadioButton",
        "AXMenuItem", "AXScrollBar", "AXTextField", "AXTextArea", "AXCell", "AXHeading",
        "AXValueIndicator", "AXSplitter",
    ]

    init(pid: pid_t, ticket: NavigationTicket, budget: NavigationBudget, cache: AXNavigationCache) {
        self.pid = pid
        self.ticket = ticket
        self.budget = budget
        self.cache = cache
        self.app = AXUIElementCreateApplication(pid)
    }
    private var alive: Bool { self.ticket.isCurrent && self.budget.isValid }
    var isActive: Bool {
        guard self.alive else { return false }
        let pid = self.pid
        let front = DispatchQueue.main.sync {
            guard let app = NSWorkspace.shared.frontmostApplication else { return false }
            return app.processIdentifier == pid
                && ["com.google.antigravity", "com.google.antigravity.insiders"].contains(app.bundleIdentifier ?? "")
        }
        return front && self.alive
    }

    private static let diagLogger = Logger(subsystem: "io.github.agentmonitorbar.app", category: "navigator")

    private func prepare(_ element: AXUIElement) -> Bool {
        guard self.alive else { return false }
        // Chromium/Electron first-time DOM accessibility serialization routinely takes
        // 150-450ms; 1.5s bounds hangs without prematurely aborting valid IPCs.
        let timeout = Float(max(0.25, min(1.5, self.budget.remainingTime)))
        _ = AXUIElementSetMessagingTimeout(element, timeout)
        return self.alive
    }
    private func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        guard self.budget.reserveRead(), self.prepare(element) else { return nil }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard self.alive, status == .success else { return nil }
        return value
    }
    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        self.read(element, attribute) as? String
    }
    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = self.read(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    private func url(_ element: AXUIElement) -> String? {
        guard let value = self.read(element, "AXURL") else { return nil }
        return (value as? String) ?? (value as? URL)?.absoluteString
    }
    private func values(_ element: AXUIElement, _ attribute: String, limit: Int = 128)
        -> (elements: [AXUIElement], complete: Bool) {
        guard self.budget.reserveRead(), self.prepare(element) else { return ([], false) }
        var count: CFIndex = 0
        let status = AXUIElementGetAttributeValueCount(element, attribute as CFString, &count)
        guard self.alive, status == .success, count >= 0 else { return ([], false) }
        var result: [AXUIElement] = []
        var offset = 0
        let bound = min(count, max(0, limit))
        while offset < bound {
            guard self.alive else { return (result, false) }
            let capacity = self.budget.reservePage(requested: bound - offset)
            guard capacity > 0, self.prepare(element) else { return (result, false) }
            var page: CFArray?
            let error = AXUIElementCopyAttributeValues(element, attribute as CFString, offset, capacity, &page)
            guard self.alive, error == .success, let page else { return (result, false) }
            let array = page as [AnyObject]
            guard !array.isEmpty, array.count <= capacity else { return (result, false) }
            for item in array {
                guard self.alive else { return (result, false) }
                if CFGetTypeID(item) == AXUIElementGetTypeID() { result.append(item as! AXUIElement) }
            }
            offset += array.count
        }
        return (result, offset == count)
    }
    private func belongsToTargetProcess(_ element: AXUIElement) -> Bool {
        guard self.budget.reserveRead(), self.prepare(element) else { return false }
        var owner: pid_t = 0
        let status = AXUIElementGetPid(element, &owner)
        guard self.alive, status == .success, owner > 0 else { return false }
        if owner == self.pid { return true }
        // Electron WebArea nodes may report a helper/renderer PID belonging to the same app bundle.
        return DispatchQueue.main.sync {
            guard let running = NSRunningApplication(processIdentifier: owner) else { return false }
            if let bid = running.bundleIdentifier, bid.hasPrefix("com.google.antigravity") { return true }
            return running.executableURL?.path.contains("Antigravity.app") == true
        }
    }
    private func mutate(_ element: AXUIElement, attribute: String, value: CFTypeRef) -> Bool {
        guard self.belongsToTargetProcess(element), self.prepare(element), self.isActive else { return false }
        let result = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        return self.isActive && result == .success
    }
    private func pressElement(_ element: AXUIElement) -> Bool {
        guard self.belongsToTargetProcess(element), self.prepare(element), self.isActive else { return false }
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return self.isActive && result == .success
    }
    func enableAccessibility() {
        guard self.prepare(self.app), self.isActive else { return }
        // Set both independently: Electron uses AXManualAccessibility while Chromium uses
        // AXEnhancedUserInterface; failure on the first must NEVER skip the second.
        let r1 = AXUIElementSetAttributeValue(self.app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let r2 = AXUIElementSetAttributeValue(self.app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        Self.diagLogger.notice("enableAccessibility: manual=\(r1.rawValue, privacy: .public) enhanced=\(r2.rawValue, privacy: .public)")
    }
    private func roots() -> [AXUIElement] {
        var result: [AXUIElement] = []
        if let focused = self.element(self.app, kAXFocusedWindowAttribute) { result.append(focused) }
        for window in self.values(self.app, kAXWindowsAttribute, limit: 4).elements {
            if !result.contains(where: { CFEqual($0, window) }) { result.append(window) }
        }
        return result
    }
    func hasWindow() -> Bool { !self.roots().isEmpty }

    func pressConversation(_ link: AXUIElement, id: String) -> Bool {
        guard self.isActive, let url = self.url(link),
              MonitorLogic.matchesAgyConversationURL(url, conversationID: id), self.isActive else { return false }
        return self.pressElement(link)
    }

    private func directElements(_ element: AXUIElement, _ attribute: String, maxCount: Int = 500) -> [AXUIElement]? {
        guard self.budget.reserveRead(), self.prepare(element) else { return nil }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard self.alive, status == .success, let array = value as? [AnyObject] else { return nil }
        var out: [AXUIElement] = []
        out.reserveCapacity(min(array.count, maxCount))
        for item in array.prefix(maxCount) {
            if CFGetTypeID(item) == AXUIElementGetTypeID() {
                out.append(item as! AXUIElement)
            }
        }
        return out
    }

    private func searchPredicateLinks(in root: AXUIElement, limit: Int = 500) -> [AXUIElement]? {
        guard self.budget.reserveRead(), self.prepare(root) else { return nil }
        let predicate: [String: Any] = [
            "AXSearchKey": "AXLinkSearchKey",
            "AXDirection": "AXDirectionNext",
            "AXResultsLimit": limit,
        ]
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            root,
            "AXUIElementsForSearchPredicate" as CFString,
            predicate as CFDictionary,
            &value
        )
        guard self.alive, status == .success, let array = value as? [AnyObject] else { return nil }
        var out: [AXUIElement] = []
        out.reserveCapacity(min(array.count, limit))
        for item in array.prefix(limit) {
            if CFGetTypeID(item) == AXUIElementGetTypeID() {
                out.append(item as! AXUIElement)
            }
        }
        return out
    }

    private func collectWebAreas(in window: AXUIElement) -> [AXUIElement] {
        var webAreas: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var head = 0
        var inspected = 0
        while head < queue.count, self.alive {
            let (node, depth) = queue[head]; head += 1
            let role = self.string(node, kAXRoleAttribute)
            if role == "AXWebArea" {
                webAreas.append(node)
                continue
            }
            if let role, self.nonContainerShellRoles.contains(role) {
                continue
            }
            if inspected >= 240 || depth >= 16 {
                continue
            }
            inspected += 1
            if let children = self.directElements(node, kAXChildrenAttribute, maxCount: 64) {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return webAreas
    }

    func findConversation(_ id: String, logDiagnostics: Bool = false) -> (link: AXUIElement?, populated: Bool) {
        let windows = self.roots()
        if windows.isEmpty {
            if logDiagnostics { Self.diagLogger.notice("AX scan: windows=0") }
            return (nil, false)
        }
        var populated = false
        var fallbackWebAreas: [AXUIElement] = []
        var bestSidebarArea: AXUIElement?
        var bestCPathCount = 0
        var totalWebAreas = 0
        var totalLinks = 0

        for window in windows {
            guard self.alive else { return (nil, populated) }
            let webAreas = self.collectWebAreas(in: window)
            totalWebAreas += webAreas.count
            if webAreas.isEmpty {
                continue
            }
            for webArea in self.cache.prioritizedWebAreas(webAreas, for: self.pid) {
                guard self.alive else { return (nil, populated) }
                let resolvedLinks = self.directElements(webArea, "AXLinkUIElements", maxCount: 500)
                    ?? self.searchPredicateLinks(in: webArea, limit: 500)
                guard let links = resolvedLinks else {
                    fallbackWebAreas.append(webArea)
                    continue
                }
                totalLinks += links.count
                if !links.isEmpty {
                    populated = true
                } else if let children = self.directElements(webArea, kAXChildrenAttribute, maxCount: 4), !children.isEmpty {
                    populated = true
                }
                var cPaths = 0
                for link in links {
                    guard self.alive else { return (nil, populated) }
                    if let url = self.url(link) {
                        if url.contains("/c/") { cPaths += 1 }
                        if url.contains(id), MonitorLogic.matchesAgyConversationURL(url, conversationID: id) {
                            self.cache.storeSidebarWebArea(webArea, for: self.pid)
                            return (link, true)
                        }
                    }
                }
                if cPaths > bestCPathCount {
                    bestCPathCount = cPaths
                    bestSidebarArea = webArea
                }
            }
        }
        if let bestSidebarArea {
            self.cache.storeSidebarWebArea(bestSidebarArea, for: self.pid)
        }

        // Preorder stack fallback inside WebAreas when AXLinkUIElements/predicate is unavailable
        var stack = Array(fallbackWebAreas.reversed())
        var visited = 0
        while let node = stack.popLast(), visited < 450, self.alive {
            visited += 1
            let role = self.string(node, kAXRoleAttribute)
            if let role, self.leafRoles.contains(role) { continue }
            if role == nil || self.candidateRoles.contains(role ?? "") {
                if let url = self.url(node), url.contains(id),
                   MonitorLogic.matchesAgyConversationURL(url, conversationID: id) {
                    return (node, true)
                }
            }
            if let children = self.directElements(node, kAXChildrenAttribute, maxCount: 48), !children.isEmpty {
                populated = true
                for child in children.reversed() {
                    stack.append(child)
                }
            }
        }
        if logDiagnostics {
            Self.diagLogger.notice(
                "AX scan miss: windows=\(windows.count, privacy: .public) webAreas=\(totalWebAreas, privacy: .public) links=\(totalLinks, privacy: .public) cPaths=\(bestCPathCount, privacy: .public) populated=\(populated, privacy: .public)"
            )
        }
        return (nil, populated)
    }

    func waitForChange() -> Bool {
        guard self.isActive else { return false }
        Thread.sleep(forTimeInterval: min(0.035, self.budget.remainingTime))
        return self.isActive
    }

    private let searchFieldRoles: Set<String> = ["AXTextField", "AXSearchField", "AXComboBox"]

    private func searchPredicateTextFields(in root: AXUIElement, limit: Int = 24) -> [AXUIElement]? {
        guard self.budget.reserveRead(), self.prepare(root) else { return nil }
        let predicate: [String: Any] = [
            "AXSearchKey": "AXTextFieldSearchKey",
            "AXDirection": "AXDirectionNext",
            "AXResultsLimit": limit,
        ]
        var value: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            root,
            "AXUIElementsForSearchPredicate" as CFString,
            predicate as CFDictionary,
            &value
        )
        guard self.alive, status == .success, let array = value as? [AnyObject] else { return nil }
        var out: [AXUIElement] = []
        out.reserveCapacity(min(array.count, limit))
        for item in array.prefix(limit) {
            if CFGetTypeID(item) == AXUIElementGetTypeID() {
                out.append(item as! AXUIElement)
            }
        }
        return out
    }

    private func findSearchFieldsInSubtree(_ root: AXUIElement, maxNodes: Int = 60, maxDepth: Int = 5) -> [AXUIElement] {
        var found: [AXUIElement] = []
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var head = 0
        while head < queue.count, head < maxNodes, self.alive {
            let (node, depth) = queue[head]; head += 1
            let role = self.string(node, kAXRoleAttribute) ?? ""
            if self.searchFieldRoles.contains(role) {
                found.append(node)
                continue
            }
            if depth >= maxDepth || self.leafRoles.contains(role) || role == "AXTextArea" {
                continue
            }
            if let children = self.directElements(node, kAXChildrenAttribute, maxCount: 24) {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return found
    }

    private func buildVerifiedSearchInput(from candidateField: AXUIElement, focusRoleHint: String) -> Input? {
        guard self.belongsToTargetProcess(candidateField),
              let fieldRole = self.string(candidateField, kAXRoleAttribute),
              self.searchFieldRoles.contains(fieldRole) else { return nil }
        let inputLabels = self.labels(candidateField) + [
            self.string(candidateField, kAXPlaceholderValueAttribute) ?? "",
            self.string(candidateField, kAXRoleDescriptionAttribute) ?? "",
        ]
        var allContainerLabels: [String] = []
        var allIdentifiers: [String] = []
        var explicitScope: AXUIElement?
        var webAreaScope: AXUIElement?
        var popupGroupScope: AXUIElement?
        var parent = self.element(candidateField, kAXParentAttribute)
        for depth in 0..<12 {
            guard self.alive, let node = parent else { break }
            let role = self.string(node, kAXRoleAttribute) ?? ""
            if role == "AXApplication" { break }
            if role == "AXWindow" {
                if webAreaScope == nil { webAreaScope = node }
                break
            }
            if role == "AXWebArea", webAreaScope == nil {
                webAreaScope = node
            }
            let subrole = self.string(node, kAXSubroleAttribute) ?? ""
            let nodeLabels = self.labels(node)
            let identifier = self.string(node, kAXIdentifierAttribute)?.lowercased() ?? ""
            allContainerLabels.append(contentsOf: nodeLabels)
            if !identifier.isEmpty { allIdentifiers.append(identifier) }

            if explicitScope == nil, (
                ["AXDialog", "AXSheet", "AXPopover"].contains(role)
                || subrole == "AXDialog"
                || subrole == "AXApplicationDialog"
                || identifier.contains("quick-input-widget")
                || identifier.contains("conversation-switcher")
            ) {
                explicitScope = node
            }
            if popupGroupScope == nil, depth >= 1, depth <= 6, role == "AXGroup",
               let children = self.directElements(node, kAXChildrenAttribute, maxCount: 8),
               children.count >= 2 {
                popupGroupScope = node
            }
            if depth <= 2, let siblings = self.directElements(node, kAXChildrenAttribute, maxCount: 6) {
                for sib in siblings where !CFEqual(sib, candidateField) {
                    allContainerLabels.append(contentsOf: self.labels(sib))
                }
            }
            parent = self.element(node, kAXParentAttribute)
        }

        let evidence = SearchInputEvidence(
            role: fieldRole,
            inputLabels: inputLabels,
            containerLabels: allContainerLabels,
            containerIdentifiers: allIdentifiers
        )
        guard evidence.identifiesQuickSearch, self.isActive else { return nil }
        let resolvedScope = explicitScope ?? webAreaScope ?? popupGroupScope ?? candidateField
        let resolvedPopup = explicitScope ?? popupGroupScope ?? resolvedScope
        Self.diagLogger.notice(
            "cmdk input resolved: focusRole=\(focusRoleHint, privacy: .public) fieldRole=\(fieldRole, privacy: .public) convSpecific=\(evidence.identifiesConversationSearch, privacy: .public)"
        )
        return Input(
            field: candidateField,
            scope: resolvedScope,
            popupRoot: resolvedPopup,
            conversationSpecific: evidence.identifiesConversationSearch
        )
    }

    func focusedSearchInput() -> Input? {
        guard self.isActive, let focus = self.element(self.app, kAXFocusedUIElementAttribute) else {
            return nil
        }
        // Fast 1-read short-circuit while waiting for Cmd+K overlay to render:
        // if focus has not moved off the pre-Cmd+K element yet, do NOT crawl the DOM tree.
        if self.didOpenSearchInSession, let pre = self.preOpenFocus, CFEqual(focus, pre) {
            return nil
        }
        // Memoize the last non-search focus element so repeated polls cost 1 read instead of hundreds.
        if let rejected = self.lastRejectedFocus, CFEqual(focus, rejected) {
            return nil
        }
        guard self.belongsToTargetProcess(focus) else { return nil }
        let focusRole = self.string(focus, kAXRoleAttribute) ?? ""
        // Never interact when focus is inside the multiline chat composer or on a sidebar /c/ link.
        if focusRole == "AXTextArea" {
            self.lastRejectedFocus = focus
            return nil
        }
        if focusRole == "AXLink", let url = self.url(focus), url.contains("/c/") {
            self.lastRejectedFocus = focus
            return nil
        }

        // Case 1: Focus is directly on the search field (AXComboBox / AXTextField / AXSearchField).
        if self.searchFieldRoles.contains(focusRole),
           let direct = self.buildVerifiedSearchInput(from: focus, focusRoleHint: focusRole) {
            self.lastRejectedFocus = nil
            return direct
        }

        // Case 2: Antigravity Hub's cmdk switcher uses aria-activedescendant, causing
        // macOS kAXFocusedUIElementAttribute to point to the highlighted list item
        // (e.g. AXStaticText / AXRow / AXGroup) while keyboard input goes to the
        // <input role="combobox" placeholder="搜索对话..."> inside the same compact popup.
        var ancestor = self.element(focus, kAXParentAttribute)
        var enclosingWebArea: AXUIElement?
        for depth in 0..<8 {
            guard self.alive, let node = ancestor else { break }
            let role = self.string(node, kAXRoleAttribute) ?? ""
            if role == "AXApplication" || role == "AXWindow" { break }
            if role == "AXWebArea" {
                enclosingWebArea = node
                break
            }
            if depth >= 1 {
                if let predicateFields = self.searchPredicateTextFields(in: node, limit: 8) {
                    for candidate in predicateFields {
                        if let resolved = self.buildVerifiedSearchInput(from: candidate, focusRoleHint: focusRole) {
                            self.lastRejectedFocus = nil
                            return resolved
                        }
                    }
                }
                for candidate in self.findSearchFieldsInSubtree(node, maxNodes: 48, maxDepth: 4) {
                    if let resolved = self.buildVerifiedSearchInput(from: candidate, focusRoleHint: focusRole) {
                        self.lastRejectedFocus = nil
                        return resolved
                    }
                }
            }
            ancestor = self.element(node, kAXParentAttribute)
        }
        if let webArea = enclosingWebArea,
           let fields = self.searchPredicateTextFields(in: webArea, limit: 16) {
            for candidate in fields {
                if let resolved = self.buildVerifiedSearchInput(from: candidate, focusRoleHint: focusRole) {
                    self.lastRejectedFocus = nil
                    return resolved
                }
            }
        }

        self.lastRejectedFocus = focus
        return nil
    }
    private func labels(_ node: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXValueAttribute].compactMap { self.string(node, $0) }
    }
    private func inputIsCurrent(_ input: Input) -> Bool {
        guard self.isActive else { return false }
        if let latestFocus = self.element(self.app, kAXFocusedUIElementAttribute),
           self.string(latestFocus, kAXRoleAttribute) == "AXTextArea" {
            return false
        }
        guard let role = self.string(input.field, kAXRoleAttribute),
              self.searchFieldRoles.contains(role) else { return false }
        return self.belongsToScope(input.field, input.scope) && self.isActive
    }
    func openSearch() -> Bool {
        self.preOpenFocus = self.element(self.app, kAXFocusedUIElementAttribute)
        self.lastRejectedFocus = nil
        let posted = self.postKey(40, flags: .maskCommand, useHIDWhenVerifiedFrontmost: true, validate: { self.isActive })
        if posted {
            self.didOpenSearchInSession = true
        }
        return posted
    }
    func dismissOpenSearchOverlay() {
        self.lastRejectedFocus = nil
        _ = self.postKey(53, flags: [], useHIDWhenVerifiedFrontmost: true, validate: { self.isActive })
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 0.035)
            guard self.alive else { return }
            self.lastRejectedFocus = nil
            if self.focusedSearchInput() == nil {
                Thread.sleep(forTimeInterval: 0.045)
                return
            }
        }
    }

    var isTicketAndBudgetValid: Bool { self.alive }
    var isTargetFrontmost: Bool { self.isActive }

    func hasTargetFocusedUIElement() -> Bool {
        self.element(self.app, kAXFocusedUIElementAttribute) != nil
    }

    func waitBrieflyForFocus() -> Bool {
        guard self.alive else { return false }
        Thread.sleep(forTimeInterval: min(0.01, self.budget.remainingTime))
        return self.alive
    }

    func bounceFrontmostToClearKeyThief() -> Bool {
        guard self.isActive else { return false }
        let targetPID = self.pid
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let ticket = self.ticket

        // Only bounce when Antigravity is already frontmost. Activating MonitorBar
        // (a windowless accessory app) triggers WindowServer SetFrontProcessWithInfo,
        // which clears any leaked keyThief (e.g. Stats / Notification Center) in ~1ms.
        let initiated: Bool = DispatchQueue.main.sync {
            guard ticket.isCurrent,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
                return false
            }
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        guard initiated else { return false }

        for _ in 0..<16 {
            let frontPID = DispatchQueue.main.sync {
                NSWorkspace.shared.frontmostApplication?.processIdentifier
            }
            if frontPID == selfPID {
                break
            }
            if let frontPID, frontPID != targetPID {
                // User switched to an unrelated app mid-bounce; never steal focus back.
                return false
            }
            Thread.sleep(forTimeInterval: 0.005)
        }

        // Always hand frontmost right back to Antigravity unless another app took it,
        // so MonitorBar is never left stranded as frontmost even if cancelled mid-bounce.
        let handedBack: Bool = DispatchQueue.main.sync {
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard frontPID == selfPID || frontPID == targetPID else {
                return false
            }
            guard let running = NSRunningApplication(processIdentifier: targetPID),
                  !running.isTerminated else {
                return false
            }
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: running) }
            running.unhide()
            running.activate(options: [.activateAllWindows])
            return true
        }
        guard handedBack else { return false }

        for _ in 0..<30 {
            guard self.alive else { return false }
            let frontPID = DispatchQueue.main.sync {
                NSWorkspace.shared.frontmostApplication?.processIdentifier
            }
            if frontPID == targetPID {
                return true
            }
            if let frontPID, frontPID != selfPID {
                return false
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return self.isActive
    }

    /// Verified Cmd+K quick-switcher flow for conversations outside the currently
    /// expanded sidebar project. Preserves generation cancellation, frontmost and
    /// non-composer guards, lossless multi-UTI pasteboard restoration, and waits
    /// until Antigravity's debounced/async search list actually highlights a
    /// matching row before pressing Return (preventing premature jumps to the
    /// unfiltered top conversation).
    func quickSwitchViaCommandK(query: String) -> Bool {
        guard !query.isEmpty, self.isActive else { return false }

        // If Antigravity is frontmost but kAXFocusedUIElementAttribute is nil, another
        // floating/menu-bar panel (e.g. Stats / Notification Center) likely holds
        // WindowServer's keyThief and would swallow HID Cmd+K events. Clear it first.
        let focusOutcome = KeyboardFocusRecovery.ensureKeyboardFocusIfNeeded(self)
        if focusOutcome != .alreadyFocused {
            self.lastRejectedFocus = nil
            Self.diagLogger.notice("cmdk keyfocus recovery: outcome=\(focusOutcome.rawValue, privacy: .public)")
        }
        guard focusOutcome != .abortedCancelled,
              focusOutcome != .abortedNotFrontmost,
              self.isActive else {
            return false
        }

        let snapshot = DispatchQueue.main.sync { PasteboardSnapshot.captureAndWrite(query) }
        defer {
            DispatchQueue.main.sync { snapshot.restoreIfUnchanged() }
        }

        var verifiedInput = self.focusedSearchInput()
        if verifiedInput == nil {
            let beforeFocus = self.element(self.app, kAXFocusedUIElementAttribute)
            let beforeRole = beforeFocus.flatMap { self.string($0, kAXRoleAttribute) }

            guard self.postKey(40, flags: .maskCommand, useHIDWhenVerifiedFrontmost: true, validate: { self.isActive }) else {
                return false
            }

            let afterFocus = self.waitForFocusTransitionAfterCommandK(previousFocus: beforeFocus)
            let afterRole = afterFocus.flatMap { self.string($0, kAXRoleAttribute) }

            guard let confirmedFocus = afterFocus,
                  afterRole != "AXTextArea",
                  beforeFocus.map({ !CFEqual(confirmedFocus, $0) }) ?? true,
                  self.isActive else {
                Self.diagLogger.notice("cmdk focus transition failed: beforeRole=\(beforeRole ?? "nil", privacy: .public) afterRole=\(afterRole ?? "nil", privacy: .public)")
                return false
            }

            self.lastRejectedFocus = nil
            verifiedInput = self.focusedSearchInput()
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        let driver = CommandKSessionDriver(session: self, initialInput: verifiedInput)
        let outcome = CommandKSwitchFlow.pasteAndConfirm(driver, query: query, maxPolls: 50, minUnverifiedPolls: 2)
        let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
        Self.diagLogger.notice(
            "cmdk switch outcome=\(outcome.rawValue, privacy: .public) hasInput=\(driver.hasInputField, privacy: .public) polls=\(driver.pollCount, privacy: .public) elapsedMs=\(elapsedMs, privacy: .public)"
        )
        return outcome == .confirmed
    }

    fileprivate func isComposerCurrentlyFocused() -> Bool {
        guard let cur = self.element(self.app, kAXFocusedUIElementAttribute) else { return false }
        return self.string(cur, kAXRoleAttribute) == "AXTextArea"
    }

    fileprivate func isNonComposerFrontmost() -> Bool {
        self.isActive && !self.isComposerCurrentlyFocused()
    }

    fileprivate func performCommandKPaste() -> Bool {
        _ = self.postKey(0, flags: .maskCommand, useHIDWhenVerifiedFrontmost: true, validate: { self.isNonComposerFrontmost() })
        Thread.sleep(forTimeInterval: 0.015)
        return self.postKey(9, flags: .maskCommand, useHIDWhenVerifiedFrontmost: true, validate: { self.isNonComposerFrontmost() })
    }

    fileprivate func inputFieldMatchesNormalizedQuery(_ query: String, in input: Input) -> Bool {
        guard self.isNonComposerFrontmost(),
              let current = self.string(input.field, kAXValueAttribute) else { return false }
        return QuickSearchTextMatcher.normalize(current) == QuickSearchTextMatcher.normalize(query)
    }

    fileprivate func currentCommandKHighlightTexts(input: Input?) -> [String] {
        guard self.isActive else { return [] }
        let nonResultRoles: Set<String> = [
            "AXTextField", "AXSearchField", "AXComboBox", "AXTextArea", "AXWebArea", "AXWindow", "AXApplication",
        ]
        if let focus = self.element(self.app, kAXFocusedUIElementAttribute) {
            let isInputField = input.map { CFEqual(focus, $0.field) } ?? false
            if !isInputField {
                let role = self.string(focus, kAXRoleAttribute) ?? ""
                if !nonResultRoles.contains(role) {
                    if role == "AXStaticText" {
                        let direct = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
                            .compactMap { self.string(focus, $0)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        if !direct.isEmpty { return direct }
                    }
                    let extracted = self.extractRowText(focus)
                    if !extracted.isEmpty { return extracted }
                }
            }
        }
        // Fallback if focus rests directly on the search input rather than aria-activedescendant:
        // inspect the popup container for a selected result row (excluding the search input itself).
        guard let input else { return [] }
        var queue: [(AXUIElement, Int)] = [(input.popupRoot, 0)]
        var head = 0
        while head < queue.count, head < 64, self.alive {
            let (node, depth) = queue[head]; head += 1
            if CFEqual(node, input.field) { continue }
            let role = self.string(node, kAXRoleAttribute) ?? ""
            if !nonResultRoles.contains(role),
               (self.read(node, kAXSelectedAttribute) as? Bool) == true {
                let texts = role == "AXStaticText"
                    ? [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
                        .compactMap { self.string(node, $0)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    : self.extractRowText(node)
                if !texts.isEmpty { return texts }
            }
            if depth < 5, role != "AXStaticText",
               let children = self.directElements(node, kAXChildrenAttribute, maxCount: 24) {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return []
    }

    fileprivate func waitForCommandKFilterPoll() -> Bool {
        guard self.isActive else { return false }
        Thread.sleep(forTimeInterval: min(0.025, self.budget.remainingTime))
        return self.isActive
    }

    fileprivate func confirmCommandKSelection() -> Bool {
        let confirmed = self.postKey(36, flags: [], useHIDWhenVerifiedFrontmost: true, validate: { self.isNonComposerFrontmost() })
        if confirmed {
            Thread.sleep(forTimeInterval: 0.075)
        }
        return confirmed
    }

    private func waitForFocusTransitionAfterCommandK(previousFocus: AXUIElement?) -> AXUIElement? {
        Thread.sleep(forTimeInterval: 0.025)
        var latest: AXUIElement?
        for step in 0..<26 {
            guard self.isActive else { return nil }
            if let focused = self.element(self.app, kAXFocusedUIElementAttribute) {
                latest = focused
                let role = self.string(focused, kAXRoleAttribute) ?? ""
                if let previousFocus {
                    if !CFEqual(focused, previousFocus) && role != "AXTextArea" {
                        return focused
                    }
                } else if step >= 2 && role != "AXTextArea" && role != "AXWebArea" && role != "AXWindow" {
                    return focused
                }
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return latest
    }
    func setQuery(_ query: String, in input: Input) -> Bool {
        guard self.inputIsCurrent(input) else { return false }
        // Use lossless multi-UTI pasteboard snapshot + Cmd+A + Cmd+V so Chromium/React
        // controlled <input placeholder="搜索对话..."> reliably fires onChange filtering.
        let snapshot = DispatchQueue.main.sync { PasteboardSnapshot.captureAndWrite(query) }
        defer {
            DispatchQueue.main.sync { snapshot.restoreIfUnchanged() }
        }
        guard self.inputIsCurrent(input),
              self.postKey(0, flags: .maskCommand, useHIDWhenVerifiedFrontmost: true, validate: { self.inputIsCurrent(input) }) else { return false }
        Thread.sleep(forTimeInterval: 0.015)
        guard self.inputIsCurrent(input),
              self.postKey(9, flags: .maskCommand, useHIDWhenVerifiedFrontmost: true, validate: { self.inputIsCurrent(input) }) else { return false }
        let matched = self.waitForQuery(query, input: input, maxPolls: 12)
        let currentLen = (self.string(input.field, kAXValueAttribute) ?? "").count
        Self.diagLogger.notice("cmdk setQuery: matched=\(matched, privacy: .public) valLen=\(currentLen, privacy: .public) expectedLen=\(query.count, privacy: .public)")
        if matched {
            Thread.sleep(forTimeInterval: 0.085)
        }
        return matched
    }
    private func waitForQuery(_ query: String, input: Input, maxPolls: Int = 10) -> Bool {
        for _ in 0..<max(1, maxPolls) {
            guard self.inputIsCurrent(input) else { return false }
            if let current = self.string(input.field, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
               current == query {
                return self.isActive
            }
            guard self.waitForChange() else { return false }
        }
        return false
    }
    func queryMatches(_ query: String, in input: Input) -> Bool {
        guard self.inputIsCurrent(input),
              let current = self.string(input.field, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
              current == query else { return false }
        return self.isActive
    }
    private func collectStaticTexts(in root: AXUIElement, depth: Int = 0, out: inout [String]) {
        guard depth <= 3, out.count < 16, self.alive else { return }
        let role = self.string(root, kAXRoleAttribute) ?? ""
        if role == "AXStaticText" {
            if let val = (self.string(root, kAXValueAttribute) ?? self.string(root, kAXTitleAttribute))?
                .trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                out.append(val)
            }
            return
        }
        if let children = self.directElements(root, kAXChildrenAttribute, maxCount: 12) {
            for child in children {
                self.collectStaticTexts(in: child, depth: depth + 1, out: &out)
            }
        }
    }
    private func extractRowText(_ node: AXUIElement) -> [String] {
        var texts = self.labels(node).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var leafPieces: [String] = []
        self.collectStaticTexts(in: node, depth: 0, out: &leafPieces)
        texts.append(contentsOf: leafPieces)
        if leafPieces.count >= 2 {
            // Reassemble highlight-split <mark>/<span> fragments (e.g. "Agy" + "会话任务...")
            texts.append(leafPieces.joined())
            texts.append(leafPieces.joined(separator: " "))
        }
        return texts
    }
    private func textMatchesQuery(_ texts: [String], query: String) -> Bool {
        QuickSearchTextMatcher.matches(texts, query: query)
    }
    private func resultMatches(_ result: Result, query: String) -> Bool {
        if result.byURL {
            guard let url = self.url(result.element) else { return false }
            return MonitorLogic.matchesAgyConversationURL(url, conversationID: result.conversationID)
        }
        if CFEqual(result.element, self.app) { return false }
        return self.textMatchesQuery(self.extractRowText(result.element), query: query)
    }
    private func belongsToScope(_ node: AXUIElement, _ scope: AXUIElement) -> Bool {
        var current: AXUIElement? = node
        for _ in 0..<16 {
            guard self.alive, let element = current else { return false }
            if CFEqual(element, scope) { return true }
            current = self.element(element, kAXParentAttribute)
        }
        return false
    }
    func matchingResult(conversationID: String, query: String, in input: Input) -> Result? {
        guard self.queryMatches(query, in: input) else { return nil }
        // 0) Fast path for cmdk aria-activedescendant: check the currently highlighted element/row first!
        if input.conversationSpecific,
           let activeFocus = self.element(self.app, kAXFocusedUIElementAttribute),
           !CFEqual(activeFocus, input.field) {
            var cursor: AXUIElement? = activeFocus
            for _ in 0..<4 {
                guard self.alive, let candidate = cursor else { break }
                let role = self.string(candidate, kAXRoleAttribute) ?? ""
                if role == "AXWebArea" || role == "AXWindow" || role == "AXApplication" { break }
                if !CFEqual(candidate, input.popupRoot),
                   self.belongsToScope(candidate, input.scope),
                   self.textMatchesQuery(self.extractRowText(candidate), query: query) {
                    Self.diagLogger.notice("cmdk matched active-descendant row (role=\(role, privacy: .public))")
                    return Result(element: candidate, conversationID: conversationID, byURL: false, isFirstFilteredRow: true)
                }
                cursor = self.element(candidate, kAXParentAttribute)
            }
        }
        // 1) Direct URL match inside scope via search predicate
        if let links = self.searchPredicateLinks(in: input.scope, limit: 300) {
            for link in links {
                guard self.alive else { return nil }
                if let url = self.url(link), url.contains(conversationID),
                   MonitorLogic.matchesAgyConversationURL(url, conversationID: conversationID) {
                    return Result(element: link, conversationID: conversationID, byURL: true, isFirstFilteredRow: false)
                }
            }
        }
        // 2) Scan popup container rows for exact/prefix title match
        var queue = [input.popupRoot]
        if !CFEqual(input.popupRoot, input.scope) {
            queue.append(input.scope)
        }
        var head = 0
        var rowMatches: [Result] = []
        let rowRoles: Set<String> = ["AXLink", "AXButton", "AXRow", "AXMenuItem", "AXCell", "AXGroup"]
        while head < queue.count, head < 280, self.alive {
            let node = queue[head]; head += 1
            if CFEqual(node, input.field) { continue }
            let role = self.string(node, kAXRoleAttribute) ?? ""
            if self.leafRoles.contains(role) { continue }
            if self.candidateRoles.contains(role),
               let url = self.url(node), url.contains(conversationID),
               MonitorLogic.matchesAgyConversationURL(url, conversationID: conversationID) {
                return Result(element: node, conversationID: conversationID, byURL: true, isFirstFilteredRow: false)
            }
            if input.conversationSpecific, rowRoles.contains(role) {
                let texts = self.extractRowText(node)
                if self.textMatchesQuery(texts, query: query) {
                    rowMatches.append(
                        Result(element: node, conversationID: conversationID, byURL: false, isFirstFilteredRow: rowMatches.isEmpty)
                    )
                    if self.candidateRoles.contains(role) {
                        return rowMatches[0]
                    }
                }
            }
            if let children = self.directElements(node, kAXChildrenAttribute, maxCount: 40) {
                queue.append(contentsOf: children)
            }
        }
        return rowMatches.first
    }
    func press(_ result: Result, query: String, in input: Input) -> Bool {
        guard self.queryMatches(query, in: input), self.belongsToScope(result.element, input.scope),
              self.resultMatches(result, query: query), self.queryMatches(query, in: input) else { return false }
        let role = self.string(result.element, kAXRoleAttribute) ?? ""
        guard self.candidateRoles.contains(role) else { return false }
        return self.pressElement(result.element)
    }
    func isSelected(_ result: Result, query: String, in input: Input) -> Bool {
        guard self.queryMatches(query, in: input), self.belongsToScope(result.element, input.scope),
              self.resultMatches(result, query: query) else { return false }
        if (self.read(result.element, kAXSelectedAttribute) as? Bool) == true {
            return self.isActive
        }
        return input.conversationSpecific && result.isFirstFilteredRow && self.isActive
    }
    func confirmSelection(_ result: Result, query: String, in input: Input) -> Bool {
        self.postKey(36, flags: [], useHIDWhenVerifiedFrontmost: true, validate: {
            self.queryMatches(query, in: input) && self.isSelected(result, query: query, in: input)
        })
    }
    private func postKey(_ code: CGKeyCode, flags: CGEventFlags, text: String? = nil,
                         useHIDWhenVerifiedFrontmost: Bool = false,
                         validate: () -> Bool) -> Bool {
        let stateID: CGEventSourceStateID = useHIDWhenVerifiedFrontmost ? .hidSystemState : .privateState
        guard let source = CGEventSource(stateID: stateID),
              let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
        down.flags = flags; up.flags = flags
        if let text {
            let utf16 = Array(text.utf16)
            utf16.withUnsafeBufferPointer { buffer in
                if let address = buffer.baseAddress {
                    down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: address)
                    up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: address)
                }
            }
        }
        guard validate(), self.isActive else { return false }
        if useHIDWhenVerifiedFrontmost {
            down.post(tap: .cghidEventTap)
            guard self.isActive else { return false }
            up.post(tap: .cghidEventTap)
        } else {
            down.postToPid(self.pid)
            guard self.isActive else { return false }
            up.postToPid(self.pid)
        }
        return self.isActive
    }
}

private final class CommandKSessionDriver: CommandKSwitchDriving {
    private let session: AXNavigationSession
    private var input: AXNavigationSession.Input?
    private var didRetryInputLookup = false
    private(set) var pollCount = 0

    init(session: AXNavigationSession, initialInput: AXNavigationSession.Input?) {
        self.session = session
        self.input = initialInput
    }

    var hasInputField: Bool { self.input != nil }
    var isActive: Bool { self.session.isActive }
    var isComposerFocused: Bool { self.session.isComposerCurrentlyFocused() }

    func pasteQuery() -> Bool {
        self.session.performCommandKPaste()
    }

    func hasVerifiedInputField() -> Bool {
        if self.input == nil, !self.didRetryInputLookup {
            self.didRetryInputLookup = true
            self.input = self.session.focusedSearchInput()
        }
        return self.input != nil
    }

    func inputValueMatchesQuery(_ query: String) -> Bool {
        guard let input = self.input else { return false }
        return self.session.inputFieldMatchesNormalizedQuery(query, in: input)
    }

    func activeHighlightTexts() -> [String] {
        self.session.currentCommandKHighlightTexts(input: self.input)
    }

    func waitForFilterPoll() -> Bool {
        self.pollCount += 1
        return self.session.waitForCommandKFilterPoll()
    }

    func confirmSelection() -> Bool {
        self.session.confirmCommandKSelection()
    }

    func dismissSearchOverlay() {
        self.session.dismissOpenSearchOverlay()
    }
}
