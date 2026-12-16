import Foundation

struct MonitorSession: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let shortTitle: String
    let dbTitle: String
    let rawTitle: String
    let engine: String
    let role: String
    let roleIcon: String
    let model: String
    let target: String
    let cwd: String
    let status: String
    let isRunning: Bool
    let progress: Int
    let stages: [String]
    let activeStage: Int
    let liveBeat: String
    let elapsedSec: Int
    let startedAt: TimeInterval
    let endedAt: TimeInterval
    let recentAt: TimeInterval
    let elapsedSyncedAt: TimeInterval
    let stepCount: Int
    let toolCount: Int
    let warning: String
    let needsAttention: Bool
    let attentionReason: String
    let attentionDetail: String
    let hasUnreadCompletion: Bool
    let lastUserViewAt: TimeInterval
    let dbLastModifiedAt: TimeInterval
    let isSubagent: Bool
    let parentID: String

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case shortTitle = "short_title"
        case dbTitle = "db_title"
        case rawTitle = "raw_title"
        case engine
        case role
        case roleIcon = "role_icon"
        case model
        case target
        case cwd
        case status
        case isRunning = "is_running"
        case progress
        case stages
        case activeStage = "active_stage"
        case liveBeat = "live_beat"
        case elapsedSec = "elapsed_sec"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case recentAt = "recent_at"
        case elapsedSyncedAt = "elapsed_synced_at"
        case stepCount = "step_count"
        case toolCount = "tool_count"
        case warning
        case needsAttention = "needs_attention"
        case attentionReason = "attention_reason"
        case attentionDetail = "attention_detail"
        case hasUnreadCompletion = "has_unread_completion"
        case lastUserViewAt = "last_user_view_at"
        case dbLastModifiedAt = "db_last_modified_at"
        case isSubagent = "is_subagent"
        case parentID = "parent_id"
    }

    init(
        id: String,
        title: String = "",
        shortTitle: String = "",
        dbTitle: String = "",
        rawTitle: String = "",
        engine: String = "agy",
        role: String = "架构师",
        roleIcon: String = "🛠️",
        model: String = "",
        target: String = "",
        cwd: String = "",
        status: String = "",
        isRunning: Bool = false,
        progress: Int = 0,
        stages: [String] = [],
        activeStage: Int = 0,
        liveBeat: String = "",
        elapsedSec: Int = 0,
        startedAt: TimeInterval = 0,
        endedAt: TimeInterval = 0,
        recentAt: TimeInterval = 0,
        elapsedSyncedAt: TimeInterval = 0,
        stepCount: Int = 0,
        toolCount: Int = 0,
        warning: String = "",
        needsAttention: Bool = false,
        attentionReason: String = "",
        attentionDetail: String = "",
        hasUnreadCompletion: Bool = false,
        lastUserViewAt: TimeInterval = 0,
        dbLastModifiedAt: TimeInterval = 0,
        isSubagent: Bool = false,
        parentID: String = ""
    ) {
        self.id = id
        self.title = title
        self.shortTitle = shortTitle
        self.dbTitle = dbTitle
        self.rawTitle = rawTitle
        self.engine = engine
        self.role = role
        self.roleIcon = roleIcon
        self.model = model
        self.target = target
        self.cwd = cwd
        self.status = status
        self.isRunning = isRunning
        self.progress = progress
        self.stages = stages
        self.activeStage = activeStage
        self.liveBeat = liveBeat
        self.elapsedSec = elapsedSec
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.recentAt = recentAt
        self.elapsedSyncedAt = elapsedSyncedAt
        self.stepCount = stepCount
        self.toolCount = toolCount
        self.warning = warning
        self.needsAttention = needsAttention
        self.attentionReason = attentionReason
        self.attentionDetail = attentionDetail
        self.hasUnreadCompletion = hasUnreadCompletion
        self.lastUserViewAt = lastUserViewAt
        self.dbLastModifiedAt = dbLastModifiedAt
        self.isSubagent = isSubagent
        self.parentID = parentID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.shortTitle = try container.decodeIfPresent(String.self, forKey: .shortTitle) ?? ""
        self.dbTitle = try container.decodeIfPresent(String.self, forKey: .dbTitle) ?? ""
        self.rawTitle = try container.decodeIfPresent(String.self, forKey: .rawTitle) ?? ""
        self.engine = try container.decodeIfPresent(String.self, forKey: .engine) ?? "codex"
        self.role = try container.decodeIfPresent(String.self, forKey: .role) ?? "架构师"
        self.roleIcon = try container.decodeIfPresent(String.self, forKey: .roleIcon) ?? "🛠️"
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        self.target = try container.decodeIfPresent(String.self, forKey: .target) ?? ""
        self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        self.isRunning = try container.decodeIfPresent(Bool.self, forKey: .isRunning) ?? false
        self.progress = try container.decodeIfPresent(Int.self, forKey: .progress) ?? 0
        self.stages = try container.decodeIfPresent([String].self, forKey: .stages) ?? []
        self.activeStage = try container.decodeIfPresent(Int.self, forKey: .activeStage) ?? 0
        self.liveBeat = try container.decodeIfPresent(String.self, forKey: .liveBeat) ?? ""
        self.elapsedSec = try container.decodeIfPresent(Int.self, forKey: .elapsedSec) ?? 0
        self.startedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .startedAt) ?? 0
        self.endedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .endedAt) ?? 0
        self.recentAt = try container.decodeIfPresent(TimeInterval.self, forKey: .recentAt) ?? 0
        self.elapsedSyncedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .elapsedSyncedAt) ?? 0
        self.stepCount = try container.decodeIfPresent(Int.self, forKey: .stepCount) ?? 0
        self.toolCount = try container.decodeIfPresent(Int.self, forKey: .toolCount) ?? 0
        self.warning = try container.decodeIfPresent(String.self, forKey: .warning) ?? ""
        self.needsAttention = try container.decodeIfPresent(Bool.self, forKey: .needsAttention) ?? false
        self.attentionReason = try container.decodeIfPresent(String.self, forKey: .attentionReason) ?? ""
        self.attentionDetail = try container.decodeIfPresent(String.self, forKey: .attentionDetail) ?? ""
        self.hasUnreadCompletion = try container.decodeIfPresent(Bool.self, forKey: .hasUnreadCompletion) ?? false
        self.lastUserViewAt = try container.decodeIfPresent(TimeInterval.self, forKey: .lastUserViewAt) ?? 0
        self.dbLastModifiedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .dbLastModifiedAt) ?? 0
        self.isSubagent = try container.decodeIfPresent(Bool.self, forKey: .isSubagent) ?? false
        self.parentID = try container.decodeIfPresent(String.self, forKey: .parentID) ?? ""
    }

    var displayTitle: String {
        let trimmedShort = self.shortTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedShort.isEmpty { return trimmedShort }
        let trimmedTitle = self.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        return self.id
    }

    var currentStageName: String? {
        guard self.activeStage >= 0, self.activeStage < self.stages.count else { return nil }
        let name = self.stages[self.activeStage].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    var completionTimestamp: TimeInterval {
        max(self.endedAt, self.recentAt)
    }

    var historyTimestamp: TimeInterval {
        recentAt > 0 ? recentAt : endedAt
    }

    var isAgy: Bool {
        self.engine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "agy"
    }

    var isCodex: Bool {
        !self.isAgy
    }

    var isMainSession: Bool {
        !self.isSubagent
            && self.parentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isMainAgySession: Bool {
        self.isAgy && self.isMainSession
    }

    var engineDisplayName: String {
        self.isAgy ? "✦ AGY" : "⌘ Codex"
    }

    var agyConversationID: String? {
        MonitorLogic.agyConversationID(from: self.id)
    }

    var agySearchQuery: String {
        MonitorLogic.quickSearchQuery(for: self)
    }

    var requiresHumanConfirmation: Bool {
        self.isRunning && (self.needsAttention || self.status == "待人工确认")
    }

    var isUnreadCompleted: Bool {
        !self.isRunning && self.status == "已完成" && self.hasUnreadCompletion
    }

    var completionAnchorTimestamp: TimeInterval {
        self.dbLastModifiedAt > 0 ? self.dbLastModifiedAt : self.completionTimestamp
    }

    var confirmationReasonLabel: String {
        let trimmed = self.attentionReason.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "待人工确认" : trimmed
    }

    var confirmationDetailLabel: String {
        let trimmed = self.attentionDetail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let beat = self.liveBeat.trimmingCharacters(in: .whitespacesAndNewlines)
        if !beat.isEmpty { return beat }
        return "点击前往对话窗口确认"
    }
}

struct SessionsResponse: Codable, Sendable {
    let sessions: [MonitorSession]
    let error: String
    let syncedAt: TimeInterval

    enum CodingKeys: String, CodingKey {
        case sessions
        case error
        case syncedAt = "synced_at"
    }

    init(sessions: [MonitorSession] = [], error: String = "", syncedAt: TimeInterval = 0) {
        self.sessions = sessions
        self.error = error
        self.syncedAt = syncedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sessions = try container.decodeIfPresent([MonitorSession].self, forKey: .sessions) ?? []
        self.error = try container.decodeIfPresent(String.self, forKey: .error) ?? ""
        self.syncedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .syncedAt) ?? 0
    }
}

struct OptimisticSeenRecord: Equatable, Sendable {
    let anchor: TimeInterval
    let clickedAt: TimeInterval
}

enum AxLinkScanStatus: Equatable, Sendable {
    case pressed
    case treeReadyLinkMissing
    case treeNotReady
}

enum MonitorLogic {
    static let defaultHubOrigin = "http://127.0.0.1:18865"
    static let fallbackHubOrigin = "http://localhost:18865"

    static func validatedHubOrigin(_ raw: String?) -> String {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "http",
              let host = components.host?.lowercased(), host == "127.0.0.1" || host == "localhost" else {
            return Self.defaultHubOrigin
        }
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.string ?? Self.defaultHubOrigin
    }

    static func candidateHubOrigins(explicit raw: String?) -> [String] {
        if let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [Self.validatedHubOrigin(raw)]
        }
        return [Self.defaultHubOrigin, Self.fallbackHubOrigin]
    }

    static func extractViewerKey(fromHTML html: String) -> String? {
        let pattern = #"window\.VIEWER_KEY\s*=\s*["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              match.numberOfRanges > 1,
              let keyRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let key = String(html[keyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    static let historyLimit = 10

    static func partitionSessions(
        _ sessions: [MonitorSession]
    ) -> (running: [MonitorSession], history: [MonitorSession]) {
        let mainSessions = sessions.filter(\.isMainSession)
        let running = mainSessions
            .filter { $0.isRunning }
            .sorted { lhs, rhs in
                if lhs.requiresHumanConfirmation != rhs.requiresHumanConfirmation {
                    return lhs.requiresHumanConfirmation && !rhs.requiresHumanConfirmation
                }
                if lhs.recentAt != rhs.recentAt {
                    return lhs.recentAt > rhs.recentAt
                }
                return lhs.id > rhs.id
            }

        // Reading a conversation must not move it. Match the catalogue's last-activity order.
        let history = mainSessions
            .filter { !$0.isRunning }
            .sorted { lhs, rhs in
                if lhs.historyTimestamp != rhs.historyTimestamp {
                    return lhs.historyTimestamp > rhs.historyTimestamp
                }
                return lhs.id > rhs.id
            }
            .prefix(Self.historyLimit)

        return (running, Array(history))
    }

    static func isEffectivelyUnread(
        _ session: MonitorSession,
        optimisticallySeen: [String: OptimisticSeenRecord] = [:],
        now: TimeInterval = Date().timeIntervalSince1970,
        ttl: TimeInterval = 20
    ) -> Bool {
        guard session.isUnreadCompleted else { return false }
        guard let record = optimisticallySeen[session.id] else { return true }
        let elapsed = now - record.clickedAt
        guard elapsed >= 0, elapsed <= ttl else { return true }
        return session.completionAnchorTimestamp > record.anchor + 0.5
    }

    static func unreadCompletedSessions(
        in history: [MonitorSession],
        optimisticallySeen: [String: OptimisticSeenRecord] = [:],
        now: TimeInterval = Date().timeIntervalSince1970,
        ttl: TimeInterval = 20
    ) -> [MonitorSession] {
        history.filter {
            Self.isEffectivelyUnread($0, optimisticallySeen: optimisticallySeen, now: now, ttl: ttl)
        }
    }

    static func reconcileOptimisticallySeen(
        _ current: [String: OptimisticSeenRecord],
        sessions: [MonitorSession],
        now: TimeInterval = Date().timeIntervalSince1970,
        ttl: TimeInterval = 20
    ) -> [String: OptimisticSeenRecord] {
        guard !current.isEmpty else { return [:] }
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        var kept: [String: OptimisticSeenRecord] = [:]
        for (id, record) in current {
            let elapsed = now - record.clickedAt
            guard elapsed >= 0, elapsed <= ttl else { continue }
            guard let session = byID[id], session.isUnreadCompleted else { continue }
            if session.completionAnchorTimestamp > record.anchor + 0.5 {
                continue
            }
            kept[id] = record
        }
        return kept
    }

    static func liveElapsedSeconds(for session: MonitorSession, now: TimeInterval) -> Int {
        let base = max(0, session.elapsedSec)
        guard session.isRunning, session.elapsedSyncedAt > 0 else {
            return base
        }
        let delta = max(0, Int(floor(now - session.elapsedSyncedAt)))
        return base + delta
    }

    static func formatDuration(_ seconds: Int, compact: Bool = false) -> String {
        let sec = max(0, seconds)
        if sec < 60 {
            return "\(sec)秒"
        }
        if sec < 3600 {
            let m = sec / 60
            let s = sec % 60
            if compact && m >= 10 && s == 0 {
                return "\(m)分钟"
            }
            return String(format: "%d分%02d秒", m, s)
        }
        let h = sec / 3600
        let m = (sec % 3600) / 60
        let s = sec % 60
        if h >= 24 {
            let d = h / 24
            let remH = h % 24
            if compact {
                return "\(d)天\(remH)小时"
            }
            return String(format: "%d天%d小时%02d分", d, remH, m)
        }
        if compact {
            return String(format: "%d小时%02d分", h, m)
        }
        return String(format: "%d小时%02d分%02d秒", h, m, s)
    }

    static func averageProgress(running: [MonitorSession]) -> Int {
        guard !running.isEmpty else { return 100 }
        let total = running.reduce(0) { partial, session in
            partial + max(0, min(100, session.progress))
        }
        return Int((Double(total) / Double(running.count)).rounded())
    }

    static func attentionSessions(in running: [MonitorSession]) -> [MonitorSession] {
        running.filter(\.requiresHumanConfirmation)
    }

    static func newlyTriggeredAttentionIDs(
        previous: Set<String>,
        current: [MonitorSession],
        isInitialSync: Bool
    ) -> Set<String> {
        guard !isInitialSync else { return [] }
        let currentIDs = Set(Self.attentionSessions(in: current).map(\.id))
        return currentIDs.subtracting(previous)
    }

    static func statusBarLabel(
        running: [MonitorSession],
        unreadCompletedCount: Int = 0,
        isOffline: Bool
    ) -> String {
        if isOffline {
            return "任务 · 离线"
        }
        let unread = max(0, unreadCompletedCount)
        guard !running.isEmpty else {
            return unread > 0 ? "任务 · \(unread) 新完成" : "任务"
        }
        let attentionCount = Self.attentionSessions(in: running).count
        let avg = Self.averageProgress(running: running)
        if attentionCount > 0 {
            if running.count == attentionCount {
                return "任务 · \(attentionCount) 待确认 · \(avg)%"
            }
            return "任务 · \(attentionCount) 待确认 · \(running.count) · \(avg)%"
        }
        if unread > 0 {
            return "任务 \(running.count) · \(avg)% · \(unread) 新完成"
        }
        return "任务 \(running.count) · \(avg)%"
    }

    static func deepLinkURL(hubOrigin: String, sessionID: String?) -> URL? {
        let origin = Self.validatedHubOrigin(hubOrigin)
        guard var components = URLComponents(string: origin) else {
            return nil
        }
        components.path = "/monitor/"
        if let rawID = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty {
            components.queryItems = [URLQueryItem(name: "open", value: rawID)]
            components.fragment = rawID
        } else {
            components.queryItems = nil
            components.fragment = nil
        }
        return components.url
    }

    static func agyConversationID(from sessionID: String) -> String? {
        let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4, trimmed.lowercased().hasPrefix("agy-") else {
            return nil
        }
        let convID = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        return convID.isEmpty ? nil : convID
    }

    static func matchesAgyConversationURL(_ rawURL: String, conversationID: String) -> Bool {
        let convID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !convID.isEmpty, !trimmedURL.isEmpty,
              let components = URLComponents(string: trimmedURL) else {
            return false
        }
        let rawPath = components.path
        let normalizedPath: String
        if rawPath.count > 1, rawPath.hasSuffix("/") {
            normalizedPath = String(rawPath.dropLast())
        } else {
            normalizedPath = rawPath
        }
        let exactPath = "/c/\(convID)"
        return normalizedPath == exactPath || normalizedPath.hasPrefix("\(exactPath)/")
    }

    static func formatCompletionClock(
        _ timestamp: TimeInterval, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        guard timestamp > 0, timestamp.isFinite else { return "" }
        let date = Date(timeIntervalSince1970: timestamp)
        return CompletionClockCache.shared.string(from: date, now: now, calendar: calendar)
    }

    static func shouldRetrySidebarScan(
        status: AxLinkScanStatus,
        attempt: Int,
        isColdLaunch: Bool,
        isFirstAccessForPID: Bool
    ) -> Bool {
        switch status {
        case .pressed:
            return false
        case .treeReadyLinkMissing:
            if isColdLaunch || isFirstAccessForPID {
                return attempt < 4
            }
            // 热态下无障碍树已就绪，侧边栏缺失时直接进入 ⌘K，不做无效重复全树扫描
            return false
        case .treeNotReady:
            let maxAttempts = isColdLaunch ? 45 : 25
            return attempt < maxAttempts
        }
    }

    static func sidebarRetryDelayNanoseconds(status: AxLinkScanStatus) -> UInt64 {
        switch status {
        case .pressed:
            return 0
        case .treeReadyLinkMissing:
            return 25_000_000
        case .treeNotReady:
            return 35_000_000
        }
    }

    static func isPendingNavigationValid(
        clickedAt: TimeInterval,
        now: TimeInterval,
        timeout: TimeInterval = 30
    ) -> Bool {
        guard clickedAt > 0, timeout > 0 else { return false }
        let elapsed = now - clickedAt
        return elapsed >= 0 && elapsed <= timeout
    }

    static func sanitizeQuickSearchQuery(_ raw: String, maxLength: Int = 64) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var cleaned = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        while !cleaned.isEmpty {
            if cleaned.hasSuffix("…") || cleaned.hasSuffix("⋯") {
                cleaned = String(cleaned.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if cleaned.hasSuffix("..") {
                while cleaned.hasSuffix(".") {
                    cleaned.removeLast()
                }
                cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        if maxLength > 0, cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    static func quickSearchQuery(for session: MonitorSession) -> String {
        let candidates = [session.rawTitle, session.dbTitle, session.title, session.shortTitle]
        for candidate in candidates {
            let sanitized = Self.sanitizeQuickSearchQuery(candidate)
            if !sanitized.isEmpty {
                return sanitized
            }
        }
        return ""
    }
}

/// DateFormatter is mutable. Serialize configuration/use and keep a small cache
/// keyed by the same Calendar (including time zone) used for the day comparison.
private final class CompletionClockCache: @unchecked Sendable {
    static let shared = CompletionClockCache()
    private let lock = NSLock()
    private var formatters: [Calendar: (DateFormatter, DateFormatter)] = [:]

    func string(from date: Date, now: Date, calendar: Calendar) -> String {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.formatters[calendar] == nil {
            if self.formatters.count >= 8 { self.formatters.removeAll() }
            let pair = (DateFormatter(), DateFormatter())
            for formatter in [pair.0, pair.1] {
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
            }
            pair.0.dateFormat = "HH:mm"
            pair.1.dateFormat = "MM/dd HH:mm"
            self.formatters[calendar] = pair
        }
        guard let pair = self.formatters[calendar] else { return "" }
        return (calendar.isDate(date, inSameDayAs: now) ? pair.0 : pair.1).string(from: date)
    }
}
