import Foundation

/// Synchronous work on one serial queue is intentional: a cancelled AX IPC must
/// return and release its resources before the next navigation starts.
final class NavigationCoordinator: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.agentmonitorbar.navigation", qos: .userInitiated)
    private let lock = NSLock()
    private var generation: UInt64 = 0

    @discardableResult
    func submit(_ operation: @escaping @Sendable (NavigationTicket) -> Void) -> NavigationTicket {
        let ticket = self.invalidate()
        self.queue.async {
            guard ticket.isCurrent else { return }
            operation(ticket)
        }
        return ticket
    }

    @discardableResult
    func invalidate() -> NavigationTicket {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.generation &+= 1
        return NavigationTicket(coordinator: self, generation: self.generation)
    }

    fileprivate func isCurrent(_ generation: UInt64) -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.generation == generation
    }
}

struct NavigationTicket: Sendable {
    fileprivate let coordinator: NavigationCoordinator
    let generation: UInt64
    var isCurrent: Bool { self.coordinator.isCurrent(self.generation) }
}

/// One budget for ALL AX paths (cached link, windows, web areas, links, search).
/// Charge before each IPC, and charge page capacity before retrieving an array.
/// Time is monotonic; an in-flight IPC can only overrun by its messaging timeout.
final class NavigationBudget {
    private let now: () -> TimeInterval
    private let deadline: TimeInterval
    private(set) var remainingReads: Int
    private(set) var remainingPages: Int
    let pageSize: Int

    init(reads: Int = 10_000, pages: Int = 200, pageSize: Int = 64,
         duration: TimeInterval = 8, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        self.deadline = now() + max(0, duration)
        self.remainingReads = max(0, reads)
        self.remainingPages = max(0, pages)
        self.pageSize = max(1, pageSize)
    }

    var remainingTime: TimeInterval { max(0, self.deadline - self.now()) }
    var isValid: Bool { self.remainingTime > 0 && self.remainingReads > 0 }

    func reserveRead() -> Bool {
        guard self.isValid else { return false }
        self.remainingReads -= 1
        return true
    }

    func reservePage(requested: Int) -> Int {
        guard self.isValid, self.remainingPages > 0, requested > 0 else { return 0 }
        let count = min(requested, self.pageSize, max(0, self.remainingReads - 1))
        guard count > 0 else { return 0 }
        self.remainingPages -= 1
        self.remainingReads -= count + 1
        return count
    }
}

struct SearchInputEvidence {
    let role: String
    let inputLabels: [String]
    let containerLabels: [String]
    var containerIdentifiers: [String] = []

    var identifiesQuickSearch: Bool {
        guard ["AXTextField", "AXSearchField", "AXComboBox"].contains(self.role) else { return false }
        return self.identifiesConversationSearch || self.containerIdentifiers.contains {
            $0.lowercased().contains("quick-input-widget")
        }
    }

    var identifiesConversationSearch: Bool {
        guard ["AXTextField", "AXSearchField", "AXComboBox"].contains(self.role) else { return false }
        let labels = (self.inputLabels + self.containerLabels).map { $0.lowercased() }
        // A changed focus, a generic text field, or a generic 'Search' label is
        // insufficient. Require conversation-specific quick-switch semantics.
        let phrases = ["search conversations", "search for conversations", "search chats", "search for chats",
                       "search or start a new conversation", "search your conversations", "find conversation",
                       "搜索对话", "搜索会话", "查找对话", "查找会话", "切换对话", "切换会话"]
        return labels.contains { label in
            phrases.contains { label.contains($0) }
                || label.contains("conversation-search") || label.contains("conversation-switcher")
        }
    }
}

/// The same state machine is exercised by fake drivers and the real AX driver.
/// Every driver mutation independently revalidates focus, process and generation.
protocol QuickSearchDriving: AnyObject {
    associatedtype Input
    associatedtype Result
    var isActive: Bool { get }
    func focusedSearchInput() -> Input?
    func openSearch() -> Bool
    func waitForChange() -> Bool
    func setQuery(_ query: String, in input: Input) -> Bool
    func queryMatches(_ query: String, in input: Input) -> Bool
    func matchingResult(conversationID: String, query: String, in input: Input) -> Result?
    func press(_ result: Result, query: String, in input: Input) -> Bool
    func isSelected(_ result: Result, query: String, in input: Input) -> Bool
    func confirmSelection(_ result: Result, query: String, in input: Input) -> Bool
}

enum QuickSearchFlow {
    @discardableResult
    static func run<Driver: QuickSearchDriving>(_ driver: Driver, query: String, conversationID: String) -> Bool {
        guard !query.isEmpty, driver.isActive else { return false }
        var input = driver.focusedSearchInput()
        if input == nil {
            guard driver.isActive, driver.openSearch() else { return false }
            for _ in 0..<28 {
                guard driver.isActive else { return false }
                input = driver.focusedSearchInput()
                if input != nil { break }
                guard driver.waitForChange() else { return false }
            }
        }
        guard let input, driver.isActive, driver.setQuery(query, in: input), driver.isActive else { return false }
        // Do not infer result readiness from elapsed time. The value must be
        // exactly equal, and a matching result must actually exist in this UI.
        for _ in 0..<20 {
            guard driver.isActive, driver.queryMatches(query, in: input), driver.isActive else { return false }
            if let result = driver.matchingResult(conversationID: conversationID, query: query, in: input) {
                guard driver.isActive, driver.queryMatches(query, in: input), driver.isActive else { return false }
                if driver.press(result, query: query, in: input) { return driver.isActive }
                guard driver.isActive, driver.queryMatches(query, in: input),
                      driver.isSelected(result, query: query, in: input), driver.isActive else { return false }
                return driver.confirmSelection(result, query: query, in: input)
            }
            guard driver.waitForChange() else { return false }
        }
        return false
    }
}

enum QuickSearchTextMatcher {
    static func normalize(_ raw: String) -> String {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    static func matches(_ texts: [String], query: String) -> Bool {
        let lowerQuery = Self.normalize(query)
        guard !lowerQuery.isEmpty else { return false }
        let ellipsisChars = CharacterSet(charactersIn: ".…⋯ ")
        for raw in texts {
            let lower = Self.normalize(raw)
            guard !lower.isEmpty else { continue }
            if lower == lowerQuery || lower.hasPrefix("\(lowerQuery) ") {
                return true
            }
            if lowerQuery.count >= 60, lower.hasPrefix(lowerQuery) {
                return true
            }
            // Handle UI-truncated titles such as "Very Long Title… 项目名 1h" or "Very Long Title…"
            if let ellRange = lower.range(of: "…") ?? lower.range(of: "⋯") ?? lower.range(of: "...") {
                let prefix = String(lower[..<ellRange.lowerBound]).trimmingCharacters(in: ellipsisChars)
                if prefix.count >= 12, lowerQuery.hasPrefix(prefix) {
                    return true
                }
            }
        }
        return false
    }
}

enum CommandKSwitchOutcome: String, Equatable, Sendable {
    case confirmed
    case abortedInactive
    case abortedComposerFocused
    case pasteFailed
    case filterTimeout
    case confirmFailed
}

/// Shared seam for real AX Cmd+K quick-switching and deterministic unit tests.
/// Waits until Antigravity's debounced/async Base UI search list actually refreshes
/// its active highlight to match the pasted query before pressing Return.
protocol CommandKSwitchDriving: AnyObject {
    var isActive: Bool { get }
    var isComposerFocused: Bool { get }
    func pasteQuery() -> Bool
    func hasVerifiedInputField() -> Bool
    func inputValueMatchesQuery(_ query: String) -> Bool
    func activeHighlightTexts() -> [String]
    func waitForFilterPoll() -> Bool
    func confirmSelection() -> Bool
    func dismissSearchOverlay()
}

enum CommandKSwitchFlow {
    @discardableResult
    static func pasteAndConfirm<Driver: CommandKSwitchDriving>(
        _ driver: Driver,
        query: String,
        maxPolls: Int = 50,
        minUnverifiedPolls: Int = 2
    ) -> CommandKSwitchOutcome {
        guard !query.isEmpty, driver.isActive else { return .abortedInactive }
        guard !driver.isComposerFocused else { return .abortedComposerFocused }
        guard driver.pasteQuery() else {
            if !driver.isActive { return .abortedInactive }
            if driver.isComposerFocused { return .abortedComposerFocused }
            return .pasteFailed
        }

        let polls = max(1, maxPolls)
        for poll in 0..<polls {
            guard driver.isActive else { return .abortedInactive }
            guard !driver.isComposerFocused else { return .abortedComposerFocused }

            let hasInput = driver.hasVerifiedInputField()
            let inputReady = hasInput
                ? driver.inputValueMatchesQuery(query)
                : (poll >= max(0, minUnverifiedPolls))

            if inputReady, QuickSearchTextMatcher.matches(driver.activeHighlightTexts(), query: query) {
                guard driver.isActive else { return .abortedInactive }
                guard !driver.isComposerFocused else { return .abortedComposerFocused }
                if hasInput, !driver.inputValueMatchesQuery(query) {
                    // Input changed between highlight read and confirm; keep polling.
                } else {
                    return driver.confirmSelection() ? .confirmed : .confirmFailed
                }
            }

            if poll + 1 < polls {
                guard driver.waitForFilterPoll() else { return .abortedInactive }
            }
        }

        if driver.isActive, !driver.isComposerFocused {
            driver.dismissSearchOverlay()
        }
        return .filterTimeout
    }
}

enum KeyboardFocusRecoveryOutcome: String, Equatable, Sendable {
    case alreadyFocused
    case recovered
    case clearedButElementNil
    case abortedNotFrontmost
    case abortedCancelled
    case bounceFailed
}

/// Shared seam for both real AX navigation and deterministic unit tests.
/// Detects macOS WindowServer keyThief focus hijacking (target app is frontmost,
/// yet kAXFocusedUIElementAttribute returns nil because an accessory/notification
/// panel still owns keyboard focus) and triggers a single guarded frontmost bounce.
protocol KeyboardFocusRecovering: AnyObject {
    var isTargetFrontmost: Bool { get }
    var isTicketAndBudgetValid: Bool { get }
    func hasTargetFocusedUIElement() -> Bool
    func bounceFrontmostToClearKeyThief() -> Bool
    func waitBrieflyForFocus() -> Bool
}

enum KeyboardFocusRecovery {
    @discardableResult
    static func ensureKeyboardFocusIfNeeded<Driver: KeyboardFocusRecovering>(
        _ driver: Driver,
        maxVerifyPolls: Int = 20
    ) -> KeyboardFocusRecoveryOutcome {
        guard driver.isTicketAndBudgetValid else { return .abortedCancelled }
        guard driver.isTargetFrontmost else { return .abortedNotFrontmost }
        if driver.hasTargetFocusedUIElement() {
            return .alreadyFocused
        }
        guard driver.isTicketAndBudgetValid else { return .abortedCancelled }
        guard driver.isTargetFrontmost else { return .abortedNotFrontmost }
        guard driver.bounceFrontmostToClearKeyThief() else {
            if !driver.isTicketAndBudgetValid { return .abortedCancelled }
            if !driver.isTargetFrontmost { return .abortedNotFrontmost }
            return .bounceFailed
        }
        let polls = max(1, maxVerifyPolls)
        for step in 0..<polls {
            guard driver.isTicketAndBudgetValid else { return .abortedCancelled }
            if driver.isTargetFrontmost, driver.hasTargetFocusedUIElement() {
                return .recovered
            }
            if step + 1 < polls {
                guard driver.waitBrieflyForFocus() else { return .abortedCancelled }
            }
        }
        guard driver.isTicketAndBudgetValid else { return .abortedCancelled }
        guard driver.isTargetFrontmost else { return .abortedNotFrontmost }
        return driver.hasTargetFocusedUIElement() ? .recovered : .clearedButElementNil
    }
}

enum BoundedProcess {
    /// Only used on a background queue. A timeout stops the child we created;
    /// it never searches for or signals an existing application process.
    static func run(executable: URL, arguments: [String], timeout: TimeInterval) -> Bool {
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in exited.signal() }
        do { try child.run() } catch { return false }
        guard exited.wait(timeout: .now() + max(0, timeout)) == .success else {
            if child.isRunning { child.terminate() }
            return false
        }
        return child.terminationStatus == 0
    }
}
