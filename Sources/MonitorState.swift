import AppKit
import Foundation

struct PollingBackoff: Equatable {
    private(set) var consecutiveFailures = 0

    mutating func recordFailure() { self.consecutiveFailures = min(4, self.consecutiveFailures + 1) }
    mutating func reset() { self.consecutiveFailures = 0 }

    func interval(
        isOffline: Bool,
        panelVisible: Bool,
        hasAttention: Bool,
        hasRunning: Bool,
        hasUnreadCompleted: Bool = false
    ) -> TimeInterval {
        if isOffline {
            return [5.0, 15.0, 30.0, 60.0][max(0, self.consecutiveFailures - 1)]
        }
        if panelVisible { return 2 }
        if hasAttention || hasUnreadCompleted { return 3 }
        return hasRunning ? 5 : 15
    }
}

/// Everything rendered by the menu bar, including accessibility and tooltip.
/// Elapsed time and other panel-only fields deliberately do not participate.
struct StatusBarSignature: Equatable {
    enum Icon: String { case attention, unreadCompleted, offline, running, idle }
    let icon: Icon
    let label: String
    let accessibilityDescription: String
    let tooltip: String
    let attentionCount: Int
    let unreadCompletedCount: Int

    init(
        running: [MonitorSession],
        history: [MonitorSession],
        isOffline: Bool,
        hubOrigin: String,
        optimisticallySeen: [String: OptimisticSeenRecord] = [:],
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        let attention = MonitorLogic.attentionSessions(in: running)
        let unread = MonitorLogic.unreadCompletedSessions(
            in: history,
            optimisticallySeen: optimisticallySeen,
            now: now
        )
        self.attentionCount = isOffline ? 0 : attention.count
        self.unreadCompletedCount = isOffline ? 0 : unread.count
        self.label = MonitorLogic.statusBarLabel(
            running: running,
            unreadCompletedCount: self.unreadCompletedCount,
            isOffline: isOffline
        )
        if isOffline {
            self.icon = .offline
            self.accessibilityDescription = "任务监控离线"
            self.tooltip = "Agent MonitorBar（未连接 \(hubOrigin)）"
        } else {
            if !attention.isEmpty {
                self.icon = .attention
                self.accessibilityDescription = "有 \(attention.count) 个任务等待人工确认"
            } else if !running.isEmpty {
                self.icon = .running
                self.accessibilityDescription = unread.isEmpty
                    ? "正在执行 \(running.count) 个任务"
                    : "正在执行 \(running.count) 个任务，有 \(unread.count) 个新完成待查看"
            } else if !unread.isEmpty {
                self.icon = .unreadCompleted
                self.accessibilityDescription = "有 \(unread.count) 个新完成任务待查看"
            } else {
                self.icon = .idle
                self.accessibilityDescription = "任务监控待命中"
            }
            var lines = ["Agent MonitorBar"]
            if !attention.isEmpty {
                lines.append("⚠️ 待人工确认（\(attention.count)）：")
                lines += attention.prefix(3).map { "  • \($0.displayTitle)（\($0.confirmationReasonLabel)）" }
            }
            if !unread.isEmpty {
                lines.append("✅ 新完成未查看（\(unread.count)）：")
                lines += unread.prefix(3).map { "  • \($0.displayTitle)" }
            }
            lines.append("执行中：\(running.count) · 历史对话：\(history.count)")
            lines.append("左键打开面板，右键显示快捷菜单")
            self.tooltip = lines.joined(separator: "\n")
        }
    }
}

struct ChangeGate<Value: Equatable> {
    private(set) var value: Value?
    mutating func accept(_ next: Value) -> Bool {
        guard self.value != next else { return false }
        self.value = next
        return true
    }
}

/// Renders a high-contrast colored squircle task-board badge for the macOS menu bar
/// so MonitorBar stands out immediately next to monochrome system/quota percentages.
enum StatusBarBadgeRenderer {
    static let badgeSize = NSSize(width: 18, height: 16)

    static func makeIcon(for kind: StatusBarSignature.Icon) -> NSImage {
        let img = NSImage(size: Self.badgeSize, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current else { return false }
            let cg = ctx.cgContext
            let badgeRect = CGRect(x: 1.0, y: 1.0, width: 16.0, height: 14.0)
            let radius: CGFloat = 4.0
            let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: radius, yRadius: radius)

            let topColor: NSColor
            let bottomColor: NSColor
            switch kind {
            case .running:
                topColor = NSColor(srgbRed: 0.06, green: 0.82, blue: 0.96, alpha: 1.0)
                bottomColor = NSColor(srgbRed: 0.01, green: 0.50, blue: 0.82, alpha: 1.0)
            case .idle:
                topColor = NSColor(srgbRed: 0.42, green: 0.49, blue: 0.98, alpha: 1.0)
                bottomColor = NSColor(srgbRed: 0.27, green: 0.31, blue: 0.85, alpha: 1.0)
            case .attention:
                topColor = NSColor(srgbRed: 1.00, green: 0.58, blue: 0.16, alpha: 1.0)
                bottomColor = NSColor(srgbRed: 0.90, green: 0.34, blue: 0.04, alpha: 1.0)
            case .unreadCompleted:
                topColor = NSColor(srgbRed: 0.18, green: 0.82, blue: 0.54, alpha: 1.0)
                bottomColor = NSColor(srgbRed: 0.04, green: 0.58, blue: 0.36, alpha: 1.0)
            case .offline:
                topColor = NSColor(srgbRed: 0.36, green: 0.41, blue: 0.49, alpha: 1.0)
                bottomColor = NSColor(srgbRed: 0.23, green: 0.27, blue: 0.34, alpha: 1.0)
            }

            NSGradient(starting: topColor, ending: bottomColor)?.draw(in: badgePath, angle: -90)

            // Crisp dual rim: outer dark stroke for light wallpapers, inner highlight for dark wallpapers
            NSColor(calibratedWhite: 0.0, alpha: 0.28).setStroke()
            badgePath.lineWidth = 0.7
            badgePath.stroke()

            let innerRect = badgeRect.insetBy(dx: 0.65, dy: 0.65)
            let innerPath = NSBezierPath(
                roundedRect: innerRect,
                xRadius: max(1, radius - 0.5),
                yRadius: max(1, radius - 0.5)
            )
            if kind == .offline {
                NSColor(srgbRed: 1.0, green: 0.56, blue: 0.24, alpha: 0.80).setStroke()
                innerPath.lineWidth = 0.9
            } else {
                NSColor(calibratedWhite: 1.0, alpha: 0.36).setStroke()
                innerPath.lineWidth = 0.7
            }
            innerPath.stroke()

            cg.setStrokeColor(NSColor.white.cgColor)
            cg.setFillColor(NSColor.white.cgColor)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)

            switch kind {
            case .running:
                // Top checklist item + bottom active ▶ task row
                cg.fillEllipse(in: CGRect(x: 3.7, y: 9.7, width: 2.1, height: 2.1))
                cg.setLineWidth(1.75)
                cg.move(to: CGPoint(x: 7.5, y: 10.75))
                cg.addLine(to: CGPoint(x: 14.0, y: 10.75))
                cg.strokePath()

                let play = CGMutablePath()
                play.move(to: CGPoint(x: 3.8, y: 7.3))
                play.addLine(to: CGPoint(x: 6.7, y: 5.5))
                play.addLine(to: CGPoint(x: 3.8, y: 3.7))
                play.closeSubpath()
                cg.addPath(play)
                cg.fillPath()

                cg.setLineWidth(1.75)
                cg.move(to: CGPoint(x: 8.2, y: 5.5))
                cg.addLine(to: CGPoint(x: 14.0, y: 5.5))
                cg.strokePath()

            case .idle:
                // Two clean task-board checklist rows (✓ + line, • + line)
                cg.setLineWidth(1.55)
                cg.move(to: CGPoint(x: 3.7, y: 10.5))
                cg.addLine(to: CGPoint(x: 4.8, y: 9.4))
                cg.addLine(to: CGPoint(x: 6.6, y: 11.6))
                cg.strokePath()

                cg.setLineWidth(1.65)
                cg.move(to: CGPoint(x: 8.3, y: 10.5))
                cg.addLine(to: CGPoint(x: 14.0, y: 10.5))
                cg.strokePath()

                cg.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.88).cgColor)
                cg.fillEllipse(in: CGRect(x: 4.1, y: 4.6, width: 2.0, height: 2.0))
                cg.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.88).cgColor)
                cg.move(to: CGPoint(x: 8.3, y: 5.6))
                cg.addLine(to: CGPoint(x: 13.2, y: 5.6))
                cg.strokePath()

            case .attention:
                cg.setLineWidth(2.2)
                cg.move(to: CGPoint(x: 9.0, y: 11.7))
                cg.addLine(to: CGPoint(x: 9.0, y: 7.2))
                cg.strokePath()
                cg.fillEllipse(in: CGRect(x: 7.8, y: 3.5, width: 2.4, height: 2.4))

            case .unreadCompleted:
                cg.setLineWidth(2.15)
                cg.move(to: CGPoint(x: 4.8, y: 7.8))
                cg.addLine(to: CGPoint(x: 7.8, y: 4.9))
                cg.addLine(to: CGPoint(x: 13.3, y: 10.9))
                cg.strokePath()

            case .offline:
                cg.setLineWidth(1.9)
                cg.move(to: CGPoint(x: 5.5, y: 4.8))
                cg.addLine(to: CGPoint(x: 12.5, y: 11.2))
                cg.move(to: CGPoint(x: 12.5, y: 4.8))
                cg.addLine(to: CGPoint(x: 5.5, y: 11.2))
                cg.strokePath()
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    static func attributedTitle(
        for state: StatusBarSignature,
        baseFont: NSFont,
        emphasisFont: NSFont
    ) -> NSAttributedString {
        let text = state.label.isEmpty ? "" : " \(state.label)"
        let title = NSMutableAttributedString(string: text, attributes: [.font: baseFont])
        if state.icon == .attention {
            let range = (text as NSString).range(of: "\(state.attentionCount) 待确认")
            if range.location != NSNotFound {
                title.addAttributes([.foregroundColor: NSColor.systemOrange, .font: emphasisFont], range: range)
            }
        } else if state.unreadCompletedCount > 0 {
            let range = (text as NSString).range(of: "\(state.unreadCompletedCount) 新完成")
            if range.location != NSNotFound {
                title.addAttributes([.foregroundColor: NSColor.systemGreen, .font: emphasisFont], range: range)
            }
        } else if state.icon == .offline {
            let range = (text as NSString).range(of: "离线")
            if range.location != NSNotFound {
                title.addAttributes([.foregroundColor: NSColor.systemOrange, .font: emphasisFont], range: range)
            }
        }
        return title
    }
}
