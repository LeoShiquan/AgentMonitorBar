import Foundation
import Combine

/// Only elapsed labels observe this object; the store/root view never forwards
/// its one-second publisher. A stopped clock keeps the last accepted snapshot.
@MainActor
final class ElapsedClock: ObservableObject {
    @Published private(set) var now: TimeInterval
    private var timer: Timer?
    var isTicking: Bool { self.timer != nil }

    init(now: TimeInterval = Date().timeIntervalSince1970) { self.now = now }

    func setRunning(_ running: Bool, frozenAt: TimeInterval? = nil) {
        if running {
            if self.timer == nil {
                self.tick(at: Date().timeIntervalSince1970)
                self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.isTicking else { return }
                        self.tick(at: Date().timeIntervalSince1970)
                    }
                }
                self.timer?.tolerance = 0.15
            }
        } else {
            self.timer?.invalidate()
            self.timer = nil
            if let frozenAt { self.tick(at: frozenAt) }
        }
    }

    func tick(at timestamp: TimeInterval) {
        if self.now != timestamp { self.now = timestamp }
    }
}

/// Refresh progress and the footer clock also stay outside the panel's root
/// publisher. Background polls do not publish these panel-only values.
@MainActor
final class SyncActivity: ObservableObject {
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastSyncedAt: Date?

    func update(refreshing: Bool, syncedAt: Date?) {
        if self.isRefreshing != refreshing { self.isRefreshing = refreshing }
        if self.lastSyncedAt != syncedAt { self.lastSyncedAt = syncedAt }
    }
}
