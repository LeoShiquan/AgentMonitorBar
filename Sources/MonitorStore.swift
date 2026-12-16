import AppKit
import Foundation
import ServiceManagement

@MainActor
final class MonitorStore: ObservableObject {
    @Published private(set) var runningSessions: [MonitorSession] = []
    @Published private(set) var historySessions: [MonitorSession] = []
    @Published private(set) var optimisticallySeenCompletions: [String: OptimisticSeenRecord] = [:]
    @Published private(set) var isOffline: Bool = false
    @Published private(set) var errorMessage: String?
    let elapsedClock = ElapsedClock()
    let syncActivity = SyncActivity()
    private(set) var lastSyncedAt: Date?
    private(set) var isRefreshing = false
    private(set) var backoff = PollingBackoff()
    @Published var launchAtLogin: Bool = false
    @Published var launchAtLoginNotice: String?
    @Published private(set) var isAccessibilityTrusted: Bool = AntigravityNavigator.isAccessibilityTrusted()
    @Published var navigationNotice: String?

    var isPanelVisible: Bool = false {
        didSet {
            guard oldValue != self.isPanelVisible else { return }
            self.updateClockTimerState()
            if self.isPanelVisible {
                AntigravityNavigator.cancelNavigation()
                self.syncAccessibilityState()
                self.syncActivity.update(refreshing: self.isRefreshing, syncedAt: self.lastSyncedAt)
                self.refreshNow()
            } else {
                self.syncActivity.update(refreshing: false, syncedAt: self.lastSyncedAt)
                self.scheduleNextPoll()
            }
        }
    }

    var onStatusDisplayChanged: (() -> Void)?
    var onLayoutSizeMayChange: (() -> Void)?
    var onClosePanel: (() -> Void)?

    private let client: any MonitorSessionFetching
    private let backendManager: EmbeddedBackendManager?
    @Published private(set) var activeHubOrigin: String
    private var pollTimer: Timer?
    private var followUpRefreshTimer: Timer?
    private var permissionWatchTimer: Timer?
    private var permissionWatchDeadline: Date?
    private var pendingNavigationSession: MonitorSession?
    private var pendingNavigationAt: Date?
    private var refreshTask: Task<Void, Never>?
    private var pendingFollowUpRefresh = false
    private var isScreenAsleep = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var knownAttentionIDs: Set<String> = []
    private var hasCompletedInitialSync = false
    private var stopped = false
    private var statusGate = ChangeGate<StatusBarSignature>()

    var statusSignature: StatusBarSignature {
        StatusBarSignature(
            running: self.runningSessions,
            history: self.historySessions,
            isOffline: self.isOffline,
            hubOrigin: self.hubOrigin,
            optimisticallySeen: self.optimisticallySeenCompletions
        )
    }

    var nextPollInterval: TimeInterval {
        self.backoff.interval(
            isOffline: self.isOffline,
            panelVisible: self.isPanelVisible,
            hasAttention: !self.attentionSessions.isEmpty,
            hasRunning: !self.runningSessions.isEmpty,
            hasUnreadCompleted: !self.unreadCompletedSessions.isEmpty
        )
    }

    init(
        client: any MonitorSessionFetching = MonitorClient(),
        backendManager: EmbeddedBackendManager? = nil
    ) {
        self.client = client
        self.backendManager = backendManager
        self.activeHubOrigin = client.hubOrigin
        self.syncLaunchAtLoginState()
    }

    var hubOrigin: String {
        self.activeHubOrigin
    }

    var attentionSessions: [MonitorSession] {
        MonitorLogic.attentionSessions(in: self.runningSessions)
    }

    var unreadCompletedSessions: [MonitorSession] {
        MonitorLogic.unreadCompletedSessions(
            in: self.historySessions,
            optimisticallySeen: self.optimisticallySeenCompletions
        )
    }

    func isSessionUnreadCompleted(_ session: MonitorSession) -> Bool {
        MonitorLogic.isEffectivelyUnread(
            session,
            optimisticallySeen: self.optimisticallySeenCompletions
        )
    }

    func markOptimisticallySeen(_ session: MonitorSession, now: TimeInterval = Date().timeIntervalSince1970) {
        guard session.isUnreadCompleted else { return }
        let previousLayout = self.layoutSignature
        let record = OptimisticSeenRecord(anchor: session.completionAnchorTimestamp, clickedAt: now)
        if self.optimisticallySeenCompletions[session.id] != record {
            self.optimisticallySeenCompletions[session.id] = record
        }
        self.publishStatusIfNeeded()
        if previousLayout != self.layoutSignature {
            self.onLayoutSizeMayChange?()
        }
    }

    func start() {
        self.stopped = false
        if self.workspaceObservers.isEmpty { self.installWorkspaceObservers() }
        let explicitOrigin = ProcessInfo.processInfo.environment["AGENT_MONITOR_ORIGIN"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if explicitOrigin.isEmpty, let backend = self.backendManager, let realClient = self.client as? MonitorClient {
            Task { @MainActor [weak self] in
                guard let self, !self.stopped else { return }
                if let endpoint = await backend.startIfNeeded() {
                    await realClient.configureEmbeddedEndpoint(endpoint)
                    self.activeHubOrigin = endpoint.origin
                }
                if !self.stopped {
                    self.refreshNow()
                }
            }
        } else {
            self.refreshNow()
        }
    }

    func stop() {
        AntigravityNavigator.cancelNavigation()
        self.stopped = true
        self.pendingFollowUpRefresh = false
        self.pollTimer?.invalidate()
        self.pollTimer = nil
        self.followUpRefreshTimer?.invalidate()
        self.followUpRefreshTimer = nil
        self.elapsedClock.setRunning(false)
        self.stopPermissionWatchTimer()
        self.refreshTask?.cancel()
        self.refreshTask = nil
        for token in self.workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        self.workspaceObservers.removeAll()
        self.backendManager?.stop()
    }

    @discardableResult
    func refreshNow(resetBackoff: Bool = true) -> Task<Void, Never>? {
        guard !self.stopped else { return nil }
        if resetBackoff { self.backoff.reset() }
        if self.isRefreshing {
            self.pendingFollowUpRefresh = true
            return self.refreshTask
        }
        self.pollTimer?.invalidate()
        self.pollTimer = nil
        self.isRefreshing = true
        if self.isPanelVisible {
            self.syncActivity.update(refreshing: true, syncedAt: self.lastSyncedAt)
        }
        self.refreshTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRefreshing = false
                if self.isPanelVisible {
                    self.syncActivity.update(refreshing: false, syncedAt: self.lastSyncedAt)
                }
                if !self.stopped && !Task.isCancelled {
                    if self.pendingFollowUpRefresh {
                        self.pendingFollowUpRefresh = false
                        self.refreshNow(resetBackoff: false)
                    } else {
                        self.scheduleNextPoll()
                    }
                }
            }
            do {
                let response = try await self.client.fetchSessions()
                let resolvedOrigin = await self.client.resolvedHubOrigin()
                guard !Task.isCancelled, !self.stopped else { return }
                if self.activeHubOrigin != resolvedOrigin { self.activeHubOrigin = resolvedOrigin }
                let previousLayout = self.layoutSignature
                if AntigravityNavigator.isAccessibilityTrusted() != self.isAccessibilityTrusted {
                    self.syncAccessibilityState()
                }
                let now = Date().timeIntervalSince1970
                let reconciledSeen = MonitorLogic.reconcileOptimisticallySeen(
                    self.optimisticallySeenCompletions,
                    sessions: response.sessions,
                    now: now
                )
                if self.optimisticallySeenCompletions != reconciledSeen {
                    self.optimisticallySeenCompletions = reconciledSeen
                }
                let partitioned = MonitorLogic.partitionSessions(response.sessions)
                let newlyTriggered = MonitorLogic.newlyTriggeredAttentionIDs(
                    previous: self.knownAttentionIDs,
                    current: partitioned.running,
                    isInitialSync: !self.hasCompletedInitialSync
                )
                self.knownAttentionIDs = Set(MonitorLogic.attentionSessions(in: partitioned.running).map(\.id))
                self.hasCompletedInitialSync = true
                if self.runningSessions != partitioned.running { self.runningSessions = partitioned.running }
                if self.historySessions != partitioned.history {
                    self.historySessions = partitioned.history
                }
                if self.isOffline { self.isOffline = false }
                let error = response.error.isEmpty ? nil : response.error
                if self.errorMessage != error { self.errorMessage = error }
                self.lastSyncedAt = Date()
                self.backoff.reset()
                self.updateClockTimerState()
                if !newlyTriggered.isEmpty { NSSound(named: NSSound.Name("Glass"))?.play() }
                self.publishStatusIfNeeded()
                if previousLayout != self.layoutSignature { self.onLayoutSizeMayChange?() }
            } catch {
                guard !Task.isCancelled, !self.stopped else { return }
                let previousLayout = self.layoutSignature
                self.backoff.recordFailure()
                if !self.isOffline { self.isOffline = true }
                if self.errorMessage != error.localizedDescription { self.errorMessage = error.localizedDescription }
                self.updateClockTimerState()
                self.publishStatusIfNeeded()
                if previousLayout != self.layoutSignature { self.onLayoutSizeMayChange?() }
            }
        }
        return self.refreshTask
    }

    private var layoutSignature: String {
        "\(self.runningSessions.count)-\(self.attentionSessions.count)-\(self.historySessions.count)-\(self.unreadCompletedSessions.count)-\(self.isOffline)-\(self.isAccessibilityTrusted)-\(self.navigationNotice ?? "")-\(self.errorMessage ?? "")"
    }

    private func publishStatusIfNeeded() {
        if self.statusGate.accept(self.statusSignature) { self.onStatusDisplayChanged?() }
    }

    func openSession(_ session: MonitorSession) {
        if session.isAgy {
            let searchQuery = session.agySearchQuery.isEmpty ? session.displayTitle : session.agySearchQuery
            var closedBeforeActivate = false
            let result = AntigravityNavigator.openConversation(
                conversationID: session.agyConversationID,
                title: searchQuery,
                beforeActivate: { [weak self] in
                    closedBeforeActivate = true
                    self?.onClosePanel?()
                }
            )
            switch result {
            case .launched:
                self.pendingNavigationSession = nil
                self.pendingNavigationAt = nil
                self.stopPermissionWatchTimer()
                self.isAccessibilityTrusted = true
                self.navigationNotice = nil
                if self.isSessionUnreadCompleted(session) {
                    self.markOptimisticallySeen(session)
                    Task { await self.client.markSessionSeen(id: session.id, anchor: session.completionAnchorTimestamp) }
                    self.scheduleFollowUpRefresh(delay: 1.2)
                }
                if !closedBeforeActivate {
                    self.onClosePanel?()
                }
            case .needsAccessibilityPermission:
                self.isAccessibilityTrusted = false
                self.pendingNavigationSession = session
                self.pendingNavigationAt = Date()
                self.navigationNotice = "需要开启辅助功能：正在准备系统授权，请在系统设置打开 Agent MonitorBar 开关后自动跳转"
                self.startPermissionWatchTimer()
                self.onLayoutSizeMayChange?()
            case .appNotFound:
                self.openSessionInMonitorWall(session)
            }
            return
        }
        if self.isSessionUnreadCompleted(session) {
            self.markOptimisticallySeen(session)
            Task { await self.client.markSessionSeen(id: session.id, anchor: session.completionAnchorTimestamp) }
        }
        let codexResult = CodexNavigator.openSession(session) { [weak self] in
            self?.onClosePanel?()
        }
        if codexResult == .fallbackToMonitorWall {
            self.openSessionInMonitorWall(session)
        }
    }

    func openSessionInMonitorWall(_ session: MonitorSession) {
        AntigravityNavigator.cancelNavigation()
        if self.isSessionUnreadCompleted(session) {
            self.markOptimisticallySeen(session)
            Task { await self.client.markSessionSeen(id: session.id, anchor: session.completionAnchorTimestamp) }
        }
        guard let url = MonitorLogic.deepLinkURL(hubOrigin: self.hubOrigin, sessionID: session.id) else {
            return
        }
        self.onClosePanel?()
        NSWorkspace.shared.open(url)
    }

    func openMonitorWall() {
        AntigravityNavigator.cancelNavigation()
        guard let url = MonitorLogic.deepLinkURL(hubOrigin: self.hubOrigin, sessionID: nil) else {
            return
        }
        self.onClosePanel?()
        NSWorkspace.shared.open(url)
    }

    func syncAccessibilityState() {
        let trusted = AntigravityNavigator.isAccessibilityTrusted()
        if self.isAccessibilityTrusted != trusted { self.isAccessibilityTrusted = trusted }
        if trusted, self.navigationNotice != nil { self.navigationNotice = nil }
    }

    func promptAccessibilityPermission() {
        if AntigravityNavigator.isAccessibilityTrusted() {
            self.syncAccessibilityState()
            return
        }
        if self.pendingNavigationSession != nil {
            self.pendingNavigationAt = Date()
        }
        self.onClosePanel?()
        AntigravityNavigator.resetStaleAccessibilityRecordAndPrompt()
        self.startPermissionWatchTimer()
    }

    private func startPermissionWatchTimer() {
        self.stopPermissionWatchTimer()
        self.permissionWatchDeadline = Date().addingTimeInterval(30)
        self.permissionWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkAccessibilityWatchTick()
            }
        }
    }

    private func stopPermissionWatchTimer() {
        self.permissionWatchTimer?.invalidate()
        self.permissionWatchTimer = nil
        self.permissionWatchDeadline = nil
    }

    private func checkAccessibilityWatchTick() {
        if AntigravityNavigator.isAccessibilityTrusted() {
            let pending = self.pendingNavigationSession
            let clickedAt = self.pendingNavigationAt
            self.stopPermissionWatchTimer()
            self.pendingNavigationSession = nil
            self.pendingNavigationAt = nil
            self.isAccessibilityTrusted = true
            self.navigationNotice = nil
            self.onLayoutSizeMayChange?()
            if let pending, let clickedAt,
               MonitorLogic.isPendingNavigationValid(
                   clickedAt: clickedAt.timeIntervalSince1970,
                   now: Date().timeIntervalSince1970,
                   timeout: 30
               ) {
                self.openSession(pending)
            }
            return
        }

        if let deadline = self.permissionWatchDeadline, Date() >= deadline {
            self.stopPermissionWatchTimer()
            self.pendingNavigationSession = nil
            self.pendingNavigationAt = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        self.launchAtLoginNotice = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            self.launchAtLoginNotice = "开机自启设置失败：\(error.localizedDescription)"
        }
        self.syncLaunchAtLoginState()
    }

    func syncLaunchAtLoginState() {
        let status = SMAppService.mainApp.status
        self.launchAtLogin = (status == .enabled)
    }

    private func scheduleNextPoll() {
        self.pollTimer?.invalidate()
        self.pollTimer = nil
        guard !self.stopped, !self.isScreenAsleep, !self.isRefreshing else { return }
        self.pollTimer = Timer.scheduledTimer(withTimeInterval: self.nextPollInterval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshNow(resetBackoff: false) }
        }
        self.pollTimer?.tolerance = 0.3
    }

    private func updateClockTimerState() {
        let shouldTick = !self.stopped && self.isPanelVisible && !self.isScreenAsleep
            && !self.isOffline && !self.runningSessions.isEmpty
        self.elapsedClock.setRunning(shouldTick, frozenAt: self.isOffline ? self.lastSyncedAt?.timeIntervalSince1970 : nil)
    }

    private func scheduleFollowUpRefresh(delay: TimeInterval) {
        guard !self.stopped, !self.isScreenAsleep else { return }
        self.followUpRefreshTimer?.invalidate()
        self.followUpRefreshTimer = Timer.scheduledTimer(withTimeInterval: max(0.3, delay), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.followUpRefreshTimer = nil
                self.refreshNow(resetBackoff: false)
            }
        }
        self.followUpRefreshTimer?.tolerance = 0.2
    }

    private func installWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let sleepToken = center.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScreenAsleep = true
                self.pollTimer?.invalidate()
                self.pollTimer = nil
                self.followUpRefreshTimer?.invalidate()
                self.followUpRefreshTimer = nil
                self.updateClockTimerState()
            }
        }
        let wakeToken = center.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScreenAsleep = false
                self.updateClockTimerState()
                self.refreshNow()
            }
        }
        let activateToken = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .bundleIdentifier
            guard bundleID == "com.google.antigravity" || bundleID == "com.google.antigravity.insiders" || bundleID == "com.openai.codex" || bundleID == "com.openai.codex.desktop" else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, !self.stopped, !self.isScreenAsleep, !self.isOffline else { return }
                if !self.unreadCompletedSessions.isEmpty || !self.attentionSessions.isEmpty {
                    self.scheduleFollowUpRefresh(delay: 0.8)
                }
            }
        }
        self.workspaceObservers = [sleepToken, wakeToken, activateToken]
    }
}
