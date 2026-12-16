import Foundation

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition() {
        fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
        exit(1)
    }
}

private actor StubClient: MonitorSessionFetching {
    let hubOrigin: String = "http://127.0.0.1:18865"
    private var responses: [Result<SessionsResponse, Error>]
    private(set) var seenCalls: [String] = []

    init(responses: [Result<SessionsResponse, Error>]) {
        self.responses = responses
    }

    func fetchSessions() async throws -> SessionsResponse {
        if self.responses.isEmpty {
            return SessionsResponse(sessions: [], error: "", syncedAt: Date().timeIntervalSince1970)
        }
        let next = self.responses.count > 1 ? self.responses.removeFirst() : self.responses[0]
        return try next.get()
    }

    func markSessionSeen(id: String, anchor: TimeInterval?) async {
        self.seenCalls.append(id)
    }

    func recordedSeen() -> [String] { self.seenCalls }
}

@main
struct SwiftTestsMain {
    @MainActor
    static func main() async {
        // 1. Dual-engine main session partitioning (Antigravity + Codex included, subagents excluded)
        let agyRun = MonitorSession(id: "agy-1", title: "AGY Active", engine: "agy", status: "运行中", isRunning: true, progress: 80, recentAt: 200)
        let codexRun = MonitorSession(id: "codex-1", title: "Codex Active", engine: "codex", status: "待人工确认", isRunning: true, progress: 60, recentAt: 190, needsAttention: true, attentionReason: "等待审批")
        let codexSub = MonitorSession(id: "codex-sub", title: "Codex Sub", engine: "codex", status: "运行中", isRunning: true, progress: 50, recentAt: 210, isSubagent: true, parentID: "codex-1")
        let agySub = MonitorSession(id: "agy-sub", title: "AGY Sub", engine: "agy", status: "已完成", isRunning: false, progress: 100, recentAt: 250, isSubagent: true, parentID: "agy-1")
        let agyDoneUnread = MonitorSession(id: "agy-2", title: "AGY Done", engine: "agy", status: "已完成", isRunning: false, progress: 100, recentAt: 180, hasUnreadCompletion: true, dbLastModifiedAt: 180)
        let codexDoneUnread = MonitorSession(id: "codex-2", title: "Codex Done", engine: "codex", status: "已完成", isRunning: false, progress: 100, recentAt: 175, hasUnreadCompletion: true, dbLastModifiedAt: 175)

        let partitioned = MonitorLogic.partitionSessions([agyRun, codexRun, codexSub, agySub, agyDoneUnread, codexDoneUnread])
        expect(partitioned.running.count == 2, "Should include both AGY & Codex main running sessions")
        expect(partitioned.running[0].id == "codex-1", "Attention session should sort first")
        expect(partitioned.running[1].id == "agy-1", "Second running session should be agy-1")
        expect(partitioned.history.count == 2, "Should include both AGY & Codex completed history without subagents")
        expect(MonitorLogic.averageProgress(running: partitioned.running) == 70, "Average progress should be 70%")

        // 2. StatusBarSignature & badges across states
        let sigAttention = StatusBarSignature(running: partitioned.running, history: partitioned.history, isOffline: false, hubOrigin: MonitorLogic.defaultHubOrigin)
        expect(sigAttention.icon == .attention, "Attention icon expected")
        expect(sigAttention.label == "任务 · 1 待确认 · 2 · 70%", "Unexpected attention label: \(sigAttention.label)")

        let sigUnread = StatusBarSignature(running: [], history: partitioned.history, isOffline: false, hubOrigin: MonitorLogic.defaultHubOrigin)
        expect(sigUnread.icon == .unreadCompleted, "Unread completed icon expected")
        expect(sigUnread.label == "任务 · 2 新完成", "Unexpected unread label: \(sigUnread.label)")

        let sigIdle = StatusBarSignature(running: [], history: [], isOffline: false, hubOrigin: MonitorLogic.defaultHubOrigin)
        expect(sigIdle.icon == .idle && sigIdle.label == "任务", "Idle signature mismatch")

        // 3. EmbeddedBackend ready handshake parser
        let readyJSON = #"{"event":"ready","origin":"http://127.0.0.1:18865","port":18865,"key":"abc123token"}"#.data(using: .utf8)!
        let parsed = EmbeddedBackendManager.parseReadyLine(readyJSON)
        expect(parsed?.origin == "http://127.0.0.1:18865" && parsed?.viewerKey == "abc123token", "EmbeddedBackend ready parser failed")

        let invalidReady = #"{"event":"error","origin":"http://evil.example.com"}"#.data(using: .utf8)!
        expect(EmbeddedBackendManager.parseReadyLine(invalidReady) == nil, "Invalid ready payload must be rejected")

        // 4. Loopback origin validation
        expect(MonitorLogic.validatedHubOrigin("http://127.0.0.1:18865/foo") == "http://127.0.0.1:18865", "Loopback normalization failed")
        expect(MonitorLogic.validatedHubOrigin("https://remote.example.com") == MonitorLogic.defaultHubOrigin, "Remote host must fall back to loopback")

        // 5. MonitorStore optimistic seen + offline backoff
        let stub = StubClient(responses: [
            .success(SessionsResponse(sessions: [agyRun, codexDoneUnread], error: "", syncedAt: 1000)),
            .failure(MonitorClientError.offline("offline")),
        ])
        let store = MonitorStore(client: stub)
        if let t1 = store.refreshNow() { await t1.value }
        expect(store.runningSessions.count == 1 && store.historySessions.count == 1, "Store should populate both lists")
        expect(store.unreadCompletedSessions.count == 1, "Codex completed session should be unread")
        store.markOptimisticallySeen(codexDoneUnread)
        expect(store.unreadCompletedSessions.isEmpty, "Optimistic seen should clear unread immediately")

        if let t2 = store.refreshNow(resetBackoff: false) { await t2.value }
        expect(store.isOffline, "Store should transition to offline on failure")
        expect(store.nextPollInterval == 5.0, "First offline backoff should be 5s")

        // 6. Duration formatting & timezone-safe clock formatting
        expect(MonitorLogic.formatDuration(45) == "45秒", "Seconds formatting failed")
        expect(MonitorLogic.formatDuration(134, compact: true) == "2分14秒", "Minutes formatting failed")
        expect(MonitorLogic.formatDuration(4320, compact: true) == "1小时12分", "Hours formatting failed")
        let clockStr = MonitorLogic.formatCompletionClock(Date().timeIntervalSince1970)
        expect(clockStr.contains(":"), "Clock formatting should contain colon")

        // 7. Quick search query sanitization
        expect(MonitorLogic.sanitizeQuickSearchQuery("核心同步引擎重构…") == "核心同步引擎重构", "Trailing ellipsis must be stripped")

        print("All Agent MonitorBar SwiftTests passed (TZ=\(TimeZone.current.identifier)).")
    }
}
