import AppKit
import SwiftUI

// MARK: - Panel palette

private extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16 & 255) / 255,
                  green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

private struct PanelPalette {
    let dark: Bool
    var surface: Color { Color(rgb: dark ? 0x191A22 : 0xFFFFFF) }
    var footer: Color { Color(rgb: dark ? 0x1F202A : 0xF8F9FC) }
    var rule: Color { Color(rgb: dark ? 0x333440 : 0xE7E9F1) }
    var track: Color { Color(rgb: dark ? 0x383A49 : 0xE9EBF4) }
    var ink: Color { Color(rgb: dark ? 0xF6F7FC : 0x16192A) }
    var secondary: Color { Color(rgb: dark ? 0xC1C4D3 : 0x4D5369) }
    var muted: Color { Color(rgb: dark ? 0xABAEC1 : 0x60677C) }
    var accent: Color { Color(rgb: dark ? 0xADA6FF : 0x5045CF) }
    var action: Color { Color(rgb: dark ? 0x6055DF : 0x5549DE) }
    var success: Color { Color(rgb: dark ? 0x59DEB0 : 0x047558) }
    var unreadDot: Color { Color(rgb: dark ? 0xFF5E75 : 0xEB2346) }
    var unreadFill: Color { Color(rgb: dark ? 0xD32446 : 0xCB193D) }
    var warning: Color { Color(rgb: dark ? 0xFFC179 : 0xA24C08) }
    var editor: Color { Color(rgb: dark ? 0xFFA87E : 0xC45120) }
    var designer: Color { Color(rgb: dark ? 0xFFA7D2 : 0xBC387B) }
    var research: Color { Color(rgb: dark ? 0x70CCFA : 0x126C99) }
    var progress: Color { Color(rgb: dark ? 0x9E95FF : 0x7066EF) }
    var pending: Color { Color(rgb: dark ? 0xF4A75B : 0xC76816) }
    var hover: Color { accent.opacity(dark ? 0.09 : 0.045) }
    var tintOpacity: Double { dark ? 0.16 : 0.095 }
}

private struct UnreadBadge: View {
    let palette: PanelPalette
    var count: Int? = nil

    var body: some View {
        Text(count.map { "\($0) 未读" } ?? "未读")
            .font(.system(size: 13, weight: .semibold)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(palette.unreadFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize()
    }
}

// MARK: - Static header artwork

/// A pair of fine ribbons at the centre, leaving the two text columns clear.
/// The curves are decorative, never a graph of the session data.
private struct SignalField: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(rgb: 0x181935), Color(rgb: 0x2A265E), Color(rgb: 0x1C1C40)],
                           startPoint: .leading, endPoint: .trailing)
            RadialGradient(colors: [Color(rgb: 0x704AFF).opacity(0.68), .clear],
                           center: UnitPoint(x: 0.59, y: 1.08), startRadius: 1, endRadius: 154)
            Canvas { context, size in
                let w = size.width, h = size.height
                let margin = max(0, 456 - w) / 4
                context.translateBy(x: margin, y: 0)
                context.scaleBy(x: max(0, 1 - 2 * margin / max(1, w)), y: 1)
                let cyan = Color(rgb: 0x52E8FF), violet = Color(rgb: 0xC695FF)
                let front = Gradient(colors: [cyan.opacity(0), cyan, Color(rgb: 0x99A6FF), violet, violet.opacity(0)])
                let back = Gradient(colors: [violet.opacity(0), violet, Color(rgb: 0x8668FF), cyan, cyan.opacity(0)])
                let start = CGPoint(x: 0.215 * w, y: 0)
                let end = CGPoint(x: 0.82 * w, y: 0)
                for index in 0...30 {
                    let f = CGFloat(index) / 30
                    var path = Path()
                    path.move(to: CGPoint(x: start.x, y: h * (0.70 - 0.57 * f)))
                    path.addCurve(to: CGPoint(x: 0.50 * w, y: h * (0.39 + 0.44 * f)),
                                  control1: CGPoint(x: 0.32 * w, y: h * (1.24 - 1.15 * f)),
                                  control2: CGPoint(x: 0.42 * w, y: h * (0.29 + 0.67 * f)))
                    path.addCurve(to: CGPoint(x: end.x, y: h * (0.73 - 0.46 * f)),
                                  control1: CGPoint(x: 0.62 * w, y: h * (0.53 + 0.10 * f)),
                                  control2: CGPoint(x: 0.65 * w, y: h * (1.23 - 1.16 * f)))
                    context.opacity = 0.10 + 0.26 * f
                    context.stroke(path, with: .linearGradient(back, startPoint: start, endPoint: end), lineWidth: 0.65)

                    path = Path()
                    path.move(to: CGPoint(x: start.x, y: h * (0.47 + f * 0.28)))
                    path.addCurve(to: CGPoint(x: 0.51 * w, y: h * (0.62 - 0.26 * f)),
                                  control1: CGPoint(x: w * 0.34, y: h * (0.05 + f * 0.94)),
                                  control2: CGPoint(x: w * 0.38, y: h * (0.99 - f * 0.17)))
                    path.addCurve(to: CGPoint(x: end.x, y: h * (0.46 + f * 0.47)),
                                  control1: CGPoint(x: w * 0.66, y: h * (0.18 - f * 0.27)),
                                  control2: CGPoint(x: w * 0.66, y: h * (0.15 + f * 0.59)))
                    context.opacity = 0.13 + 0.72 * pow(f, 3)
                    context.stroke(path, with: .linearGradient(front, startPoint: start, endPoint: end), lineWidth: 0.75)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct MenuPanelRootView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: MonitorStore
    let onClosePanel: () -> Void
    let onQuit: () -> Void

    @State private var collapsed = false

    private var palette: PanelPalette { PanelPalette(dark: colorScheme == .dark) }
    private var unread: Int { store.isOffline ? 0 : store.unreadCompletedSessions.count }
    private var hasActiveTasks: Bool { !store.runningSessions.isEmpty }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        VStack(spacing: 0) {
            header
            navigation
            priorityNotice
            ScrollView {
                VStack(spacing: 0) {
                    secondaryNotices
                    if hasActiveTasks {
                        if !collapsed { rows(store.runningSessions) }
                        historyHeader
                    }
                    if store.historySessions.isEmpty {
                        emptyHistory
                    } else {
                        rows(store.historySessions)
                    }
                }
            }
            .id(collapsed)
            .frame(maxHeight: listHeight + noticeAllowance)
            footer
        }
        .frame(minWidth: 0, idealWidth: 536, maxWidth: .infinity)
        .background(palette.surface)
        .onChange(of: collapsed) { _ in store.onLayoutSizeMayChange?() }
        .onChange(of: hasActiveTasks) { active in
            if !active { collapsed = false }
        }
        .onChange(of: store.launchAtLoginNotice) { _ in store.onLayoutSizeMayChange?() }
        // The NSPanel reuses its hosting view. Show active tasks again on the next open.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if notification.object is FloatingMenuPanel { collapsed = false }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8).allowsHitTesting(false))
    }

    // MARK: Overview

    private var statusColor: Color {
        if store.isOffline { return Color(rgb: 0xB9BED4) }
        if !store.attentionSessions.isEmpty { return Color(rgb: 0xFFBA69) }
        return Color(rgb: 0x55E4B7)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Circle().fill(statusColor)
                        .frame(width: 7, height: 7)
                        .background(Circle().fill(statusColor.opacity(0.15)).padding(-3))
                    Text("AGENT MONITORBAR").tracking(1.2)
                }
                .foregroundStyle(Color(rgb: 0xD4D6EF))
                .font(.system(size: 12, weight: .medium))
                Text("任务监控").font(.system(size: 24, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            if !store.isOffline && !store.runningSessions.isEmpty {
                let average = MonitorLogic.averageProgress(running: store.runningSessions)
                VStack(alignment: .trailing, spacing: 0) {
                    Text("平均进度")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(rgb: 0xDADBF1))
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(average)").font(.system(size: 33, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text("%").font(.system(size: 18, weight: .medium, design: .rounded))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("主会话平均进度 \(average)%")
                .help("正在执行的 Codex 与 Antigravity 主会话平均进度")
            } else {
                Label(store.isOffline ? "离线" : "待命中", systemImage: store.isOffline ? "wifi.slash" : "moon.zzz")
                    .font(.system(size: 14, weight: .medium))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .frame(height: 94)
        .background(SignalField())
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            if hasActiveTasks {
                Button { collapsed.toggle() } label: {
                    HStack(spacing: 7) {
                        Text("执行中")
                        countBadge(store.runningSessions.count)
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .fixedSize()
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(collapsed ? "展开" : "收起")执行中的 \(store.runningSessions.count) 个任务")
                .help(collapsed ? "展开正在执行的任务" : "收起执行列表，查看历史对话")
                if store.runningSessions.count > 3 && !collapsed {
                    Button { collapsed = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                            ViewThatFits(in: .horizontal) {
                                Text("历史对话 \(store.historySessions.count)")
                                Text("历史").fixedSize()
                            }
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondary)
                        .frame(height: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("收起执行列表，查看历史对话")
                    if unread > 0 { unreadLabel }
                }
            } else {
                historyTitle
            }
            Spacer(minLength: 0)
            RefreshControl(activity: store.syncActivity, palette: palette, offline: store.isOffline) {
                store.refreshNow()
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .frame(height: 46)
        .background(alignment: .bottom) { rule }
    }

    private var rule: some View { Rectangle().fill(palette.rule).frame(height: 1) }

    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 5)
            .frame(minWidth: 19, minHeight: 18)
            .background(palette.accent.opacity(palette.tintOpacity), in: RoundedRectangle(cornerRadius: 6))
    }

    private var unreadLabel: some View {
        UnreadBadge(palette: palette, count: unread)
    }

    private var historyTitle: some View {
        HStack(spacing: 7) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(palette.accent)
            Text("历史对话").foregroundStyle(palette.ink)
            countBadge(store.historySessions.count)
            if unread > 0 { unreadLabel }
        }
        .font(.system(size: 14, weight: .semibold))
        .fixedSize()
        .accessibilityAddTraits(.isHeader)
        .help("按最近活动时间显示最近 \(MonitorLogic.historyLimit) 条主对话（Codex + Antigravity）")
    }

    private var historyHeader: some View {
        GeometryReader { box in
            HStack(spacing: 8) {
                historyTitle
                Spacer(minLength: 0)
                if !store.historySessions.isEmpty {
                    HistoryColumns(width: box.size.width, duration: "耗时", activity: "最近活动")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(palette.muted)
            .frame(height: 40)
        }
        .padding(.horizontal, 20)
        .frame(height: 40)
        .background(palette.footer)
        .overlay(alignment: .top) { rule }
        .overlay(alignment: .bottom) { rule }
    }

    // MARK: Notices

    private var needsPermission: Bool {
        !store.isAccessibilityTrusted && (store.runningSessions.contains(where: \.isAgy)
            || store.historySessions.contains(where: \.isAgy))
    }

    // Reserve the toolbar and header, then fit whole history rows up to the panel height limit.
    private var listHeight: CGFloat {
        let available: CGFloat = 760 - 94 - 46 - 62
        let active = collapsed ? 0 : CGFloat(store.runningSessions.count) * SessionRow.runningHeight
        if active + 40 > available {
            return (available / SessionRow.runningHeight).rounded(.down) * SessionRow.runningHeight
        }
        let reserved = active + (hasActiveTasks ? 40 : 0)
        let visibleRows = ((available - reserved) / SessionRow.historyHeight).rounded(.down)
        return reserved + visibleRows * SessionRow.historyHeight
    }

    private var noticeAllowance: CGFloat {
        let hasMessage = store.launchAtLoginNotice != nil || store.navigationNotice != nil
            || needsPermission || (!store.isOffline && store.errorMessage != nil)
        return hasMessage ? 54 : 0
    }

    @ViewBuilder private var priorityNotice: some View {
        if store.isOffline {
            PanelNotice(icon: "wifi.slash", color: palette.warning, title: "未连接到本地监控服务",
                        detail: store.syncActivity.lastSyncedAt == nil ? "正在等待内置采集服务就绪，或请点击重连。" : "显示上次同步的任务，计时已暂停。",
                        action: "重连") { store.refreshNow() }
                .help(store.errorMessage ?? "请确认 \(store.hubOrigin) 已启动")
        } else if let first = store.attentionSessions.first {
            let count = store.attentionSessions.count
            PanelNotice(icon: "exclamationmark.bubble.fill", color: palette.warning,
                        title: "\(count) 个任务待确认", detail: "\(first.confirmationReasonLabel) · \(first.displayTitle)",
                        action: "去确认") { store.openSession(first) }
        }
    }

    @ViewBuilder private var secondaryNotices: some View {
        if !store.isOffline, let error = store.errorMessage {
            PanelNotice(icon: "exclamationmark.triangle", color: palette.warning, title: error)
        }
        if let notice = store.launchAtLoginNotice {
            PanelNotice(icon: "exclamationmark.triangle", color: palette.warning, title: notice)
        }
        if store.navigationNotice != nil || needsPermission {
            PanelNotice(icon: "accessibility", color: palette.accent,
                        title: store.navigationNotice ?? "开启辅助功能后，可点击任务直达对话。",
                        action: store.isAccessibilityTrusted ? nil : "去开启", buttonOnly: true) { store.promptAccessibilityPermission() }
        }
    }

    // MARK: Tasks

    private var emptyHistory: some View {
        Label("暂无历史对话", systemImage: "tray")
            .font(.system(size: 13))
            .foregroundStyle(palette.muted)
            .frame(maxWidth: .infinity, minHeight: hasActiveTasks ? 66 : 132)
    }

    private func rows(_ items: [MonitorSession]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { session in
                SessionRow(
                    session: session, clock: store.elapsedClock, palette: palette,
                    unread: !session.isRunning && store.isSessionUnreadCompleted(session),
                    onSelect: { store.openSession(session) },
                    onOpenInWall: { store.openSessionInMonitorWall(session) }
                )
                .overlay(alignment: .bottom) {
                    if session.id != items.last?.id { rule.padding(.horizontal, 20) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Toolbar

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            toolbar(compact: false)
            toolbar(compact: true)
        }
        .frame(height: 62)
        .background(palette.footer)
        .overlay(alignment: .top) { rule }
    }

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 9 : 14) {
            Button { store.openMonitorWall() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "rectangle.split.2x2")
                    Text(compact ? "监控大屏" : "打开监控大屏")
                    if !compact { Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)) }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(palette.action, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开监控大屏")
            Spacer(minLength: 0)
            Toggle(isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) })) {
                Text(compact ? "自启" : "开机自启").foregroundStyle(palette.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(palette.action)
            .accessibilityLabel("开机自启")
            .help("开机自动启动 MonitorBar")
            Rectangle().fill(palette.rule).frame(width: 1, height: 16)
            Button(action: onQuit) {
                HStack(spacing: 5) {
                    Image(systemName: "power").font(.system(size: 12, weight: .medium))
                    Text("退出")
                }
                .foregroundStyle(palette.secondary)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("退出 MonitorBar  ⌘Q")
        }
        .font(.system(size: 12.5, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, compact ? 14 : 20)
    }
}

private struct PanelNotice: View {
    let icon: String
    let color: Color
    let title: String
    var detail: String?
    var action: String?
    var buttonOnly = false
    var onSelect: () -> Void = {}

    @ViewBuilder var body: some View {
        if action != nil && !buttonOnly {
            Button(action: onSelect) { content }.buttonStyle(.plain)
        } else {
            content.help(title)
        }
    }

    private var content: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                if let detail { Text(detail).font(.system(size: 12)).lineLimit(1) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if let action {
                let label = HStack(spacing: 4) {
                    Text(action)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }
                .fixedSize()
                .font(.system(size: 12, weight: .semibold))
                if buttonOnly {
                    Button(action: onSelect) { label.padding(.vertical, 6).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                } else {
                    label
                }
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(color.opacity(0.075))
        .contentShape(Rectangle())
    }
}

// Clock changes stay local to these labels. Polling does not redraw the list.
private struct RefreshControl: View {
    @ObservedObject var activity: SyncActivity
    let palette: PanelPalette
    let offline: Bool
    let refresh: () -> Void
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        Button(action: refresh) {
            HStack(spacing: 9) {
                if let time = activity.lastSyncedAt {
                    ViewThatFits(in: .horizontal) {
                        Text("\(offline ? "上次同步" : "同步") \(Self.formatter.string(from: time))")
                        Text(Self.formatter.string(from: time))
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .font(.system(size: 12)).monospacedDigit()
                }
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.secondary)
                    .opacity(activity.isRefreshing ? 0.55 : 1)
            }
            .foregroundStyle(palette.muted)
            .frame(minHeight: 34)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(activity.isRefreshing)
        .accessibilityLabel("立即刷新任务状态")
        .accessibilityValue(activity.lastSyncedAt.map { "上次同步 \(Self.formatter.string(from: $0))" } ?? "等待同步")
        .help("立即刷新任务状态  ⌘R")
    }
}

private struct ElapsedLabel: View {
    let session: MonitorSession
    @ObservedObject var clock: ElapsedClock
    var body: some View {
        let seconds = MonitorLogic.liveElapsedSeconds(for: session, now: clock.now)
        HStack(spacing: 4) {
            Image(systemName: "timer").font(.system(size: 11.5))
            Text(String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60))
                .monospacedDigit()
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("已执行 \(MonitorLogic.formatDuration(seconds))")
    }
}

// MARK: - Task list

private struct SessionRow: View {
    static let runningHeight: CGFloat = 102
    static let historyHeight: CGFloat = 39
    let session: MonitorSession
    let clock: ElapsedClock
    let palette: PanelPalette
    let unread: Bool
    let onSelect: () -> Void
    let onOpenInWall: () -> Void
    @State private var hovered = false
    @State private var wallHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var attention: Bool { session.requiresHumanConfirmation }
    private var progress: Int { min(100, max(0, session.progress)) }
    private var role: String { session.role.isEmpty ? "智能体" : session.role }
    private var project: String {
        let prefix = "Project/"
        return session.target.hasPrefix(prefix) ? String(session.target.dropFirst(prefix.count)) : session.target
    }
    private var color: Color { attention ? palette.warning : palette.accent }
    private var background: Color {
        if attention { return palette.warning.opacity(hovered ? 0.11 : 0.04) }
        if unread { return palette.unreadDot.opacity((palette.dark ? 0.11 : 0.05) + (hovered ? 0.05 : 0)) }
        return hovered ? palette.hover : palette.surface
    }
    private var help: String {
        let hint = session.isAgy ? "点击直达 Antigravity 对话，右侧图标可在监控大屏查看" : "点击切到 Codex 或在监控大屏打开完整会话"
        let status = attention ? session.confirmationDetailLabel : session.liveBeat
        let duration = session.isRunning ? "" : "耗时 \(MonitorLogic.formatDuration(session.elapsedSec))"
        return [session.title.isEmpty ? session.displayTitle : session.title,
                [role, session.engineDisplayName, session.model].filter { !$0.isEmpty }.joined(separator: " · "),
                session.target, session.cwd, duration, status, hint].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        ZStack(alignment: session.isRunning ? .bottomTrailing : .trailing) {
            Button(action: onSelect) {
                Group {
                    if session.isRunning { running } else { historyRow }
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help)
            if true {
                Button(action: onOpenInWall) {
                    Image(systemName: "waveform.path.ecg.rectangle")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(wallHovered ? palette.accent : palette.muted)
                        .frame(width: 30, height: 28)
                        .background(wallHovered ? palette.accent.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { wallHovered = $0 }
                .accessibilityLabel("在大屏中查看 \(session.displayTitle)")
                .help("在监控大屏中打开对话抽屉")
                .padding(.trailing, 13)
                .padding(.bottom, session.isRunning ? 7.5 : 0)
            }
        }
        .background(background)
        .onHover { hovered = $0 }
        .contextMenu {
            Button(session.isAgy ? "跳转到 Antigravity 对话" : "切换到 Codex / 打开会话", action: onSelect)
            Button("在监控大屏中查看对话抽屉", action: onOpenInWall)
        }
    }

    // Show only the emphasis text in short prose updates. Keep the original in the tooltip.
    private var activityText: String {
        if attention { return session.confirmationDetailLabel }
        let beat = session.liveBeat
        guard beat.contains("**") else { return beat }
        return beat.replacingOccurrences(of: #"\*\*([^*\n]+)\*\*"#, with: "$1", options: .regularExpression)
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                RoleMark(role: role, palette: palette)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(session.displayTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Spacer(minLength: 0)
                        Text("\(progress)%")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(color)
                            .fixedSize()
                    }
                    metadata
                }
            }
            .frame(height: 42)
            .padding(.top, 13)

            GeometryReader { box in
                Capsule().fill(palette.track)
                Capsule()
                    .fill(attention ? palette.pending : palette.progress)
                    .frame(width: box.size.width * CGFloat(progress) / 100)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: progress)
            }
            .frame(height: 3)
            .padding(.top, 10)
            .accessibilityHidden(true)

            HStack(spacing: 7) {
                if let stage = attention ? session.confirmationReasonLabel : session.currentStageName {
                    Text(stage)
                        .fontWeight(.medium)
                        .foregroundStyle(attention ? palette.warning : palette.secondary)
                        .layoutPriority(1)
                    if attention || !session.liveBeat.isEmpty {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .medium))
                    }
                }
                Text(activityText)
                Spacer(minLength: 2)
                ElapsedLabel(session: session, clock: clock)
                Rectangle().fill(palette.rule).frame(width: 1, height: 12)
                    .padding(.leading, 3).padding(.trailing, 27)
            }
            .frame(height: 26)
            .font(.system(size: 12))
            .foregroundStyle(palette.muted)
        }
        .lineLimit(1)
        .frame(height: Self.runningHeight, alignment: .top)
    }

    private var metadata: some View {
        ViewThatFits(in: .horizontal) {
            details(engine: true, model: session.model)
            details(engine: false, model: session.model.components(separatedBy: " (").first ?? "")
            details(engine: false, model: "")
        }
        .foregroundStyle(palette.muted)
        .font(.system(size: 12))
    }

    private func details(engine: Bool, model: String) -> some View {
        HStack(spacing: 6) {
            Text(role).foregroundStyle(palette.secondary)
            if engine {
                Text("·")
                Text(session.isAgy ? "AGY" : "Codex")
            }
            if session.isRunning && !model.isEmpty {
                Text("·")
                Text(model)
            }
            Spacer(minLength: 0)
            if !project.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "folder").font(.system(size: 11))
                    Text(project).truncationMode(.middle)
                }
                .layoutPriority(-1)
            }
        }
    }

    private var historyRow: some View {
        let timestamp = MonitorLogic.formatCompletionClock(session.historyTimestamp)
        let duration = MonitorLogic.formatDuration(session.elapsedSec, compact: true)
        return GeometryReader { box in
            HStack(spacing: 8) {
                RoleMark(role: role, palette: palette, compact: true)
                    .overlay(alignment: .leading) {
                        if unread {
                            Circle().fill(palette.unreadDot)
                                .frame(width: 8, height: 8)
                                .offset(x: -14)
                                .accessibilityHidden(true)
                        }
                    }
                Text(session.displayTitle)
                    .font(.system(size: 13.5, weight: unread ? .semibold : .medium))
                    .foregroundStyle(palette.ink)
                EngineChip(isAgy: session.isAgy, palette: palette)
                if !unread && session.status != "已完成" && !session.status.isEmpty {
                    Text(session.status)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.warning)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                if unread { UnreadBadge(palette: palette) }
                HistoryColumns(width: box.size.width, duration: duration, activity: timestamp)
                    .foregroundStyle(palette.muted)
                    .font(.system(size: 12)).monospacedDigit()
            }
            .lineLimit(1)
            .frame(height: Self.historyHeight)
        }
        .frame(height: Self.historyHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([session.displayTitle, role, project, session.status, unread ? "未读" : "",
                             "耗时 " + duration, timestamp].filter { !$0.isEmpty }.joined(separator: "，"))
    }
}

// Hide the same column for every row in a narrow panel, regardless of title length.
private struct HistoryColumns: View {
    let width: CGFloat
    let duration: String
    let activity: String

    var body: some View {
        HStack(spacing: 8) {
            if width >= 410 {
                Text(duration).frame(width: 68, alignment: .trailing)
            }
            Text(activity).frame(width: 58, alignment: .trailing)
        }
        .lineLimit(1)
        .padding(.trailing, 31)
        .fixedSize()
    }
}

private struct RoleMark: View {
    let role: String
    let palette: PanelPalette
    var compact = false
    private var mark: (String, Color) {
        switch role {
        case "架构师": return ("square.3.layers.3d", palette.accent)
        case "剪辑师": return ("film", palette.editor)
        case "视觉师", "设计师": return ("paintpalette", palette.designer)
        case "文档员", "考据员": return ("doc.text", palette.success)
        case "测试员": return ("checkmark.shield", palette.editor)
        case "调研员": return ("magnifyingglass", palette.research)
        case "策划师": return ("lightbulb", palette.research)
        default: return ("person.crop.square", palette.accent)
        }
    }

    var body: some View {
        let (symbol, tint) = mark
        Image(systemName: symbol)
            .font(.system(size: compact ? 13 : 18, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: compact ? 24 : 36, height: compact ? 24 : 36)
            .background(tint.opacity(palette.tintOpacity), in: RoundedRectangle(cornerRadius: compact ? 7 : 11, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct EngineChip: View {
    let isAgy: Bool
    let palette: PanelPalette

    private var tint: Color { isAgy ? palette.accent : palette.success }

    var body: some View {
        Text(isAgy ? "AGY" : "Codex")
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .frame(height: 17)
            .background(tint.opacity(palette.tintOpacity), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .fixedSize()
    }
}
