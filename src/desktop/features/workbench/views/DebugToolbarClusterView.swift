import Foundation
import MinkDesignSystem
import SwiftUI

/// Unified Debug toolbar cluster covering all 8 Pencil variants (`e0QWm`,
/// `z5LOA`/`bgpzU`, `GXaTP`/`efIqy`): Paused, Running, Starting, Stepping,
/// Stopping, Attached, Unavailable, and Historical (#116, #117, #122, #126,
/// #259, #490).
/// Width-based layout for the debug toolbar (#868).
public struct DebugToolbarLayout: Equatable, Sendable {
    /// Below this width Restart and Hot Reload move to the overflow menu.
    public static let compactWidthThreshold: CGFloat = 920
    /// Below this compact width the thread selector also moves to overflow.
    public static let inlineThreadSelectorMinWidth: CGFloat = 820

    public let isCompact: Bool
    public let showsInlineThreadSelector: Bool
    public let usesShortThreadLabel: Bool

    public init(availableWidth: CGFloat, hasThreadSelector: Bool) {
        let width = availableWidth.isFinite ? availableWidth : .greatestFiniteMagnitude
        self.isCompact = width <= Self.compactWidthThreshold
        self.usesShortThreadLabel = isCompact
        self.showsInlineThreadSelector = hasThreadSelector
            && (!isCompact || width >= Self.inlineThreadSelectorMinWidth)
    }
}

@MainActor
public struct DebugToolbarClusterView: View {
    @Bindable private var controller: DebugController
    public let onApplyCodeChanges: (() -> Void)?
    public let onOpenDebuggerSettings: (() -> Void)?
    public let onOpenAttachDialog: (() -> Void)?
    public let onStartDebugging: (() -> Void)?

    @State private var isSessionSwitcherOpen = false
    @State private var isHotReloadMenuOpen = false
    @State private var isThreadMenuOpen = false
    @State private var isOverflowMenuOpen = false

    public init(
        controller: DebugController,
        onApplyCodeChanges: (() -> Void)? = nil,
        onOpenDebuggerSettings: (() -> Void)? = nil,
        onOpenAttachDialog: (() -> Void)? = nil,
        onStartDebugging: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onApplyCodeChanges = onApplyCodeChanges
        self.onOpenDebuggerSettings = onOpenDebuggerSettings
        self.onOpenAttachDialog = onOpenAttachDialog
        self.onStartDebugging = onStartDebugging
    }

    private var displayState: DebugToolbarDisplayState {
        controller.toolbarDisplayState
    }

    private var activeSession: DebugSessionSnapshot? {
        controller.activeSession
    }

    private var isAttachedSession: Bool {
        activeSession?.ownership == .attached
    }

    private var isTransitionInFlight: Bool {
        displayState == .starting || displayState == .stepping || displayState == .stopping
    }

    private var hasUnseenBackgroundStop: Bool {
        controller.sessions.contains { session in
            session.sessionId != controller.activeSessionID && session.hasUnseenBackgroundStop
        }
    }

    private var unseenBackgroundStopCount: Int {
        controller.sessions.filter { session in
            session.sessionId != controller.activeSessionID && session.hasUnseenBackgroundStop
        }.count
    }

    private var showsPauseInsteadOfContinue: Bool {
        guard !controller.isHistoricalMode, let session = activeSession else { return false }
        return session.stage == .running || displayState == .running || displayState == .attached
    }

    private var canContinue: Bool { controller.canContinueDebugging }

    private var canPause: Bool { controller.canPause }

    private var canDisconnect: Bool {
        if !isAttachedSession { return controller.canStopDebugging }
        guard let session = activeSession, !session.stage.isTerminal else { return false }
        return controller.canDetachSession(sessionID: session.sessionId)
    }

    private var canRestart: Bool { controller.canRestartDebugging }

    private var canStepExecution: Bool {
        !isTransitionInFlight && controller.canStepExecution
    }

    private var canShowNextStatement: Bool {
        if controller.isHistoricalMode {
            return controller.activeHistoricalSnapshot != nil
        }
        guard !isTransitionInFlight, let session = activeSession else { return false }
        return session.stage == .paused
    }

    private var canStepBackward: Bool {
        !isTransitionInFlight && controller.canStepBackward
    }

    private var canStepForward: Bool {
        guard !isTransitionInFlight else { return false }
        return controller.isHistoricalMode
    }

    private var canApplyHotReload: Bool {
        guard !isTransitionInFlight, !controller.isHistoricalMode else { return false }
        return controller.canApplyHotReload
    }

    private var restartHelpText: String {
        isAttachedSession
            ? "Restart (⇧⌘F5) — Disabled for attached sessions. Detach and attach again instead."
            : "Restart Debugging (⇧⌘F5)"
    }

    // MARK: - Action helpers (invoked by controls & tests)

    public func performPrimaryExecutionAction() {
        if showsPauseInsteadOfContinue {
            controller.pauseExecution()
        } else {
            controller.continueExecution()
        }
    }

    public func performDisconnectAction() {
        if isAttachedSession {
            controller.detachActiveSession()
        } else {
            controller.stopActiveSession()
        }
    }

    public func performHotReloadAction() {
        if let onApplyCodeChanges {
            onApplyCodeChanges()
        } else {
            controller.applyCodeChanges(updatedFiles: [])
        }
    }

    public func performOpenDebuggerSettings() {
        onOpenDebuggerSettings?()
    }

    public func performStatusPillAction() {
        if displayState == .unavailable {
            controller.presentUnavailableDiagnostic()
        }
    }

    // MARK: - Body

    /// The layout for the width given, or a narrower one when a long session or
    /// thread name would still spill past it.
    public var body: some View {
        GeometryReader { proxy in
            ViewThatFits(in: .horizontal) {
                toolbarRow(width: proxy.size.width)
                toolbarRow(width: min(proxy.size.width, DebugToolbarLayout.compactWidthThreshold))
                // Narrow frames `XMmt9`/`baDkN`: the session shows by name alone.
                toolbarRow(width: DebugToolbarLayout.compactWidthThreshold, shortSession: true)
                toolbarRow(width: DebugToolbarLayout.inlineThreadSelectorMinWidth - 1, shortSession: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    private func toolbarRow(width: CGFloat, shortSession: Bool = false) -> some View {
        let layout = DebugToolbarLayout(availableWidth: width, hasThreadSelector: showsThreadSelector)
        return HStack(spacing: 8) {
            cluster(layout: layout, shortSession: shortSession)
            if layout.showsInlineThreadSelector {
                threadSelector(isCompact: layout.usesShortThreadLabel)
            }
            if layout.isCompact {
                overflowMenuButton(layout: layout)
            }
        }
    }

    private func cluster(layout: DebugToolbarLayout, shortSession: Bool) -> some View {
        HStack(spacing: 6) {
            sessionSwitcherMenu(isShort: shortSession)
            toolbarDivider
            statusPill
            toolbarDivider
            executionCluster(isCompact: layout.isCompact)
            toolbarDivider
            steppingCluster
            toolbarDivider
            historicalStepCluster
            if !layout.isCompact {
                toolbarDivider
                hotReloadCluster
            }
        }
        .padding(.horizontal, 10)
        .frame(height: MinkMetrics.toolbarPillHeight + 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.toolbarPillBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debug toolbar")
        .accessibilityIdentifier("debug.toolbar.cluster")
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(MinkPalette.toolGroupDivider.color)
            .frame(width: 1, height: 16)
            .accessibilityHidden(true)
    }

    // MARK: - Thread Selector (#123, #881)

    /// Only for a paused live session whose threads are loaded for this stop.
    var showsThreadSelector: Bool {
        !controller.isHistoricalMode && !isTransitionInFlight
            && activeSession?.stage == .paused && !controller.threads.isEmpty
    }

    private var selectedThread: Int64? {
        controller.selectedThreadID ?? activeSession?.activeThreadId
    }

    static func threadLabel(id: Int64, name: String?) -> String {
        // netcoredbg sends the literal "<No name>" for an unnamed thread.
        guard let name, !name.isEmpty, name != "<No name>" else { return "#\(id)" }
        return "#\(id) · \(name)"
    }

    var threadSelectorTitle: String {
        guard let id = selectedThread else { return "Select Thread" }
        return Self.threadLabel(id: id, name: controller.threads.first { $0.id == id }?.name)
    }

    /// Caps a long name; a narrow window truncates it further.
    var threadSelectorShortTitle: String {
        let title = threadSelectorTitle
        return title.count > 28 ? "\(title.prefix(27))…" : title
    }

    /// Narrow layout shows only the thread id, e.g. `#12` (#868).
    var threadSelectorCompactTitle: String {
        guard let id = selectedThread else { return "Select Thread" }
        return "#\(id)"
    }

    /// The flat pill of design `L4biU`. Reads and writes the controller's selection,
    /// so the Threads window stays in step.
    private func threadSelector(isCompact: Bool) -> some View {
        let displayedTitle = isCompact ? threadSelectorCompactTitle : threadSelectorShortTitle
        return Button {
            isThreadMenuOpen.toggle()
        } label: {
            HStack(spacing: 6) {
                MinkIcon(.gitFork, size: 12, tint: MinkPalette.sub.color)
                    .accessibilityHidden(true)
                Text(displayedTitle)
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                MinkIcon(.chevronDown, size: 12, tint: MinkPalette.sub.color)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.toolbarPillBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(threadSelectorTitle)
        .accessibilityLabel("Thread")
        .accessibilityValue(isCompact ? threadSelectorCompactTitle : threadSelectorTitle)
        .accessibilityIdentifier("debug.toolbar.threadSelector")
        .popover(isPresented: $isThreadMenuOpen, arrowEdge: .bottom) {
            threadSelectorPopover
        }
    }

    private var threadSelectorPopover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(controller.threads) { thread in
                    let isSelected = selectedThread == thread.id
                    Button {
                        isThreadMenuOpen = false
                        controller.selectThread(thread.id)
                    } label: {
                        HStack(spacing: 6) {
                            MinkIcon(.check, size: 12, tint: MinkPalette.ink.color)
                                .opacity(isSelected ? 1 : 0)
                                .accessibilityHidden(true)
                            Text(Self.threadLabel(id: thread.id, name: thread.name))
                                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                                .foregroundStyle(MinkPalette.ink.color)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(6)
        }
        .frame(width: 260)
        .frame(maxHeight: 320)
        .fixedSize(horizontal: false, vertical: controller.threads.count <= 12)
    }

    // MARK: - Session Switcher (#126)

    private func sessionSwitcherMenu(isShort: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                isSessionSwitcherOpen.toggle()
            } label: {
                sessionSwitcherLabel(isShort: isShort)
            }
            .buttonStyle(.plain)
            .help(sessionSwitcherHelpText)
            .accessibilityLabel(sessionSwitcherAccessibilityLabel)
            .accessibilityIdentifier("debug.toolbar.sessionSwitcher")
            .popover(isPresented: $isSessionSwitcherOpen, arrowEdge: .bottom) {
                sessionSwitcherPopoverContent
            }

            if hasUnseenBackgroundStop {
                unseenBackgroundStopBadge
            }
        }
    }

    private var sessionSwitcherPopoverContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ACTIVE SESSIONS")
                .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                .padding(.horizontal, 8)
                .padding(.top, 4)

            if controller.liveSessions.isEmpty {
                Text("No active debug sessions")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 2) {
                    ForEach(controller.liveSessions, id: \.sessionId) { session in
                        let isSelected = session.sessionId == controller.activeSessionID
                        Button {
                            isSessionSwitcherOpen = false
                            controller.selectSession(sessionID: session.sessionId)
                        } label: {
                            HStack(spacing: 8) {
                                MinkIcon(
                                    stageIcon(for: session.stage),
                                    size: 12,
                                    appliesBakedRotation: false,
                                    tint: stageColor(for: session.stage)
                                )
                                .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(sessionDisplayName(session))
                                        .font(MinkTypography.font(size: 12, weight: isSelected ? .semibold : .medium, family: .ui))
                                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                                        .lineLimit(1)
                                    Text(sessionPopoverDetail(session))
                                        .font(MinkTypography.font(size: 10.5, weight: .regular, family: .monospaced))
                                        .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                if session.hasUnseenBackgroundStop && !isSelected {
                                    Circle()
                                        .fill(MinkPalette.paused.color)
                                        .frame(width: 7, height: 7)
                                }
                                if isSelected {
                                    MinkIcon(.check, size: 12, appliesBakedRotation: false, tint: MinkPalette.link.color)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(isSelected ? MinkPalette.selection.color : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().overlay(MinkPalette.popoverSeparator.color)

            Button {
                isSessionSwitcherOpen = false
                if let onStartDebugging {
                    onStartDebugging()
                } else {
                    controller.requestStartDebugging()
                }
            } label: {
                popoverActionRow(icon: .play, title: "Start Debugging", shortcut: "F5")
            }
            .buttonStyle(.plain)

            Button {
                isSessionSwitcherOpen = false
                if let onOpenAttachDialog {
                    onOpenAttachDialog()
                } else {
                    controller.openAttachProcessDialog()
                }
            } label: {
                popoverActionRow(icon: .link, title: "Attach to Process…", shortcut: "⌥⌘P")
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .frame(width: 290, alignment: .leading)
        .background(MinkPalette.popoverSurface.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.toolbar.sessionSwitcher.popover")
    }

    private func sessionPopoverDetail(_ session: DebugSessionSnapshot) -> String {
        var parts: [String] = []
        if let pid = session.pid {
            parts.append("PID \(pid)")
        }
        parts.append(session.ownership == .attached ? "Attached" : "Launched")
        parts.append(session.stage.displayName)
        return parts.joined(separator: " · ")
    }

    private func popoverActionRow(icon: MinkIconName, title: String, shortcut: String? = nil) -> some View {
        HStack(spacing: 8) {
            MinkIcon(icon, size: 12, appliesBakedRotation: false, tint: MinkPalette.popoverTextPrimary.color)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(title)
                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.popoverTextPrimary.color)
            Spacer(minLength: 8)
            if let shortcut {
                Text(shortcut)
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.popoverTextSecondary.color)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var unseenBackgroundStopBadge: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(MinkPalette.paused.color)
                .frame(width: 7, height: 7)
            Text("\(unseenBackgroundStopCount)")
                .font(MinkTypography.font(size: 10, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.pausedBadge.color)
                .monospacedDigit()
        }
        .padding(.horizontal, 5)
        .frame(height: 18)
        .background(
            Capsule(style: .continuous)
                .fill(MinkPalette.paused.color.opacity(0.16))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(MinkPalette.paused.color.opacity(0.35), lineWidth: 1)
        )
        .help("\(unseenBackgroundStopCount) background session(s) paused")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Unseen background stop (\(unseenBackgroundStopCount))")
        .accessibilityIdentifier("debug.toolbar.sessionSwitcher.unseenBadge")
    }

    private func sessionSwitcherLabel(isShort: Bool) -> some View {
        HStack(spacing: 6) {
            if let session = activeSession {
                MinkIcon(
                    stageIcon(for: session.stage),
                    size: 12,
                    appliesBakedRotation: false,
                    tint: stageColor(for: session.stage)
                )
                .accessibilityHidden(true)

                Text(sessionDisplayName(session))
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 150, alignment: .leading)

                if !isShort, let pid = controller.toolbarSessionPID {
                    Text("PID \(String(pid))")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.sub.color)
                        .monospacedDigit()
                        .lineLimit(1)
                }

                if !isShort {
                    ownershipPill(session.ownership)
                }
            } else {
                MinkIcon(.bug, size: 12, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .accessibilityHidden(true)
                Text("No session")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
            }

            MinkIcon(.chevronDown, size: 11, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.controlFace.color.opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
        )
    }

    private func ownershipPill(_ ownership: DebugSessionOwnership) -> some View {
        let isAttached = ownership == .attached
        let tint = isAttached ? MinkPalette.link.color : MinkPalette.iconDebug.color
        return HStack(spacing: 3) {
            MinkIcon(
                isAttached ? .link : .bug,
                size: 10,
                appliesBakedRotation: false,
                tint: tint
            )
            .accessibilityHidden(true)
            Text(isAttached ? "Attached" : "Launched")
                .font(MinkTypography.font(size: 10, weight: .semibold, family: .ui))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 5)
        .frame(height: 17)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(tint.opacity(0.14))
        )
    }

    private func sessionDisplayName(_ session: DebugSessionSnapshot) -> String {
        if !session.projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return session.projectName
        }
        return session.processName.isEmpty ? "Session \(session.sessionId)" : session.processName
    }

    private var sessionSwitcherAccessibilityLabel: String {
        guard let session = activeSession else {
            return "Debug session switcher, no active session"
        }
        let name = sessionDisplayName(session)
        let pidText = controller.toolbarSessionPID.map { ", PID \(String($0))" } ?? ""
        let ownership = session.ownership == .attached ? "Attached" : "Launched"
        return "Debug session: \(name)\(pidText), \(ownership), \(session.stage.displayName)"
    }

    private var sessionSwitcherHelpText: String {
        if hasUnseenBackgroundStop {
            return "Switch debug session (\(unseenBackgroundStopCount) background session paused)"
        }
        return "Switch active debug session"
    }

    // MARK: - Explicit Status Pill (All 8 variants)

    private var statusPill: some View {
        let style = statusStyle(for: displayState)
        let content = HStack(spacing: 5) {
            if style.showsSpinner {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
            } else {
                MinkIcon(style.icon, size: 11.5, appliesBakedRotation: false, tint: style.foreground)
                    .accessibilityHidden(true)
            }
            Text(displayState.title)
                .font(MinkTypography.font(size: 11, weight: .semibold, family: .ui))
                .foregroundStyle(style.foreground)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(
            Capsule(style: .continuous)
                .fill(style.background)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(style.border, lineWidth: 1)
        )

        return Group {
            if displayState == .unavailable {
                Button(action: performStatusPillAction) {
                    content.contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Debugger unavailable — click for diagnostic details")
            } else {
                content
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Debugger status: \(displayState.title)")
        .accessibilityIdentifier("debug.toolbar.statusPill")
    }

    private struct StatusPillStyle {
        let icon: MinkIconName
        let foreground: Color
        let background: Color
        let border: Color
        let showsSpinner: Bool
    }

    private func statusStyle(for state: DebugToolbarDisplayState) -> StatusPillStyle {
        switch state {
        case .paused:
            return StatusPillStyle(
                icon: .pause,
                foreground: MinkPalette.pausedBadge.color,
                background: MinkPalette.paused.color.opacity(0.16),
                border: MinkPalette.paused.color.opacity(0.35),
                showsSpinner: false
            )
        case .running:
            return StatusPillStyle(
                icon: .play,
                foreground: MinkPalette.running.color,
                background: MinkPalette.running.color.opacity(0.15),
                border: MinkPalette.running.color.opacity(0.32),
                showsSpinner: false
            )
        case .starting:
            return StatusPillStyle(
                icon: .loader,
                foreground: MinkPalette.running.color,
                background: MinkPalette.running.color.opacity(0.14),
                border: MinkPalette.running.color.opacity(0.30),
                showsSpinner: true
            )
        case .stepping:
            return StatusPillStyle(
                icon: .loader,
                foreground: MinkPalette.pausedBadge.color,
                background: MinkPalette.paused.color.opacity(0.16),
                border: MinkPalette.paused.color.opacity(0.35),
                showsSpinner: true
            )
        case .stopping:
            return StatusPillStyle(
                icon: .loader,
                foreground: MinkPalette.stop.color,
                background: MinkPalette.stop.color.opacity(0.15),
                border: MinkPalette.stop.color.opacity(0.32),
                showsSpinner: true
            )
        case .attached:
            return StatusPillStyle(
                icon: .link,
                foreground: MinkPalette.pass.color,
                background: MinkPalette.pass.color.opacity(0.15),
                border: MinkPalette.pass.color.opacity(0.32),
                showsSpinner: false
            )
        case .unavailable:
            return StatusPillStyle(
                icon: .triangleAlert,
                foreground: MinkPalette.fail.color,
                background: MinkPalette.fail.color.opacity(0.15),
                border: MinkPalette.fail.color.opacity(0.32),
                showsSpinner: false
            )
        case .historical:
            return StatusPillStyle(
                icon: .history,
                foreground: MinkPalette.pausedBadge.color,
                background: MinkPalette.warn.color.opacity(0.18),
                border: MinkPalette.warn.color.opacity(0.38),
                showsSpinner: false
            )
        }
    }

    // MARK: - Execution Cluster (Continue / Break All, Stop / Detach, Restart)

    private func executionCluster(isCompact: Bool) -> some View {
        HStack(spacing: 3) {
            if showsPauseInsteadOfContinue {
                toolbarIconButton(
                    icon: .pause,
                    tint: MinkPalette.running.color,
                    label: "Break All",
                    help: "Break All (⌃⌘.)",
                    identifier: "debug.toolbar.pause",
                    isEnabled: canPause,
                    showsSpinner: isTransitionInFlight
                ) {
                    controller.pauseExecution()
                }
            } else {
                toolbarIconButton(
                    icon: .play,
                    tint: MinkPalette.pass.color,
                    label: "Continue",
                    help: controller.isHistoricalMode
                        ? "Continue (F5) — Return to live debugging first"
                        : "Continue (F5)",
                    identifier: "debug.toolbar.continue",
                    isEnabled: canContinue,
                    showsSpinner: isTransitionInFlight
                ) {
                    controller.continueExecution()
                }
            }

            if isAttachedSession {
                toolbarIconButton(
                    icon: .link,
                    tint: MinkPalette.stop.color,
                    label: "Detach",
                    help: "Detach from Process",
                    identifier: "debug.toolbar.detach",
                    isEnabled: canDisconnect
                ) {
                    controller.detachActiveSession()
                }
            } else {
                toolbarIconButton(
                    icon: .square,
                    tint: MinkPalette.stop.color,
                    label: "Stop Debugging",
                    help: "Stop Debugging (Shift+F5)",
                    identifier: "debug.toolbar.stop",
                    isEnabled: canDisconnect
                ) {
                    controller.stopActiveSession()
                }
            }

            if !isCompact {
                toolbarIconButton(
                    icon: .rotateCcw,
                    tint: MinkPalette.pass.color,
                    label: "Restart",
                    help: restartHelpText,
                    identifier: "debug.toolbar.restart",
                    isEnabled: canRestart
                ) {
                    controller.restartActiveSession()
                }
            }
        }
    }

    // MARK: - Stepping Cluster

    private var steppingCluster: some View {
        HStack(spacing: 3) {
            toolbarIconButton(
                icon: .arrowDownToLine,
                tint: MinkPalette.ink.color,
                label: "Step Into",
                help: "Step Into (F11)",
                identifier: "debug.toolbar.stepInto",
                isEnabled: canStepExecution
            ) {
                controller.stepInto()
            }

            toolbarIconButton(
                icon: .arrowRight,
                tint: MinkPalette.ink.color,
                label: "Step Over",
                help: "Step Over (F10)",
                identifier: "debug.toolbar.stepOver",
                isEnabled: canStepExecution
            ) {
                controller.stepOver()
            }

            toolbarIconButton(
                icon: .arrowUpFromLine,
                tint: MinkPalette.ink.color,
                label: "Step Out",
                help: "Step Out (Shift+F11)",
                identifier: "debug.toolbar.stepOut",
                isEnabled: canStepExecution
            ) {
                controller.stepOut()
            }

            toolbarIconButton(
                icon: .locateFixed,
                tint: MinkPalette.pausedBadge.color,
                label: "Show Next Statement",
                help: "Show Next Statement",
                identifier: "debug.toolbar.showNextStatement",
                isEnabled: canShowNextStatement
            ) {
                controller.showNextStatement()
            }
        }
    }

    // MARK: - Historical Step Backward / Forward (#490)

    private var historicalStepCluster: some View {
        HStack(spacing: 3) {
            toolbarIconButton(
                icon: .chevronLeft,
                tint: MinkPalette.ink.color,
                label: "Step Backward",
                help: "Step Backward to Previous Snapshot (⌥[)",
                identifier: "debug.toolbar.stepBackward",
                isEnabled: canStepBackward
            ) {
                controller.stepBackward()
            }

            toolbarIconButton(
                icon: .chevronRight,
                tint: MinkPalette.ink.color,
                label: "Step Forward",
                help: "Step Forward to Next Snapshot (⌥])",
                identifier: "debug.toolbar.stepForward",
                isEnabled: canStepForward
            ) {
                controller.stepForward()
            }
        }
    }

    // MARK: - Hot Reload (#259)

    private var hotReloadCluster: some View {
        HStack(spacing: 1) {
            Button {
                performHotReloadAction()
            } label: {
                MinkIcon(
                    .localFireDepartment,
                    size: 14,
                    appliesBakedRotation: false,
                    tint: canApplyHotReload ? MinkPalette.hotReload.color : MinkPalette.sub.color
                )
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canApplyHotReload)
            .opacity(canApplyHotReload ? 1 : 0.42)
            .help("Apply Code Changes (⌥F10)")
            .accessibilityLabel("Apply Code Changes")
            .accessibilityIdentifier("debug.toolbar.hotReload")

            Button {
                isHotReloadMenuOpen.toggle()
            } label: {
                MinkIcon(.chevronDown, size: 10, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .frame(width: 14, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Hot Reload options")
            .accessibilityLabel("Hot Reload options")
            .accessibilityIdentifier("debug.toolbar.hotReloadMenu")
            .popover(isPresented: $isHotReloadMenuOpen, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        isHotReloadMenuOpen = false
                        performHotReloadAction()
                    } label: {
                        popoverActionRow(icon: .localFireDepartment, title: "Apply Code Changes", shortcut: "⌥F10")
                    }
                    .buttonStyle(.plain)
                    .disabled(!canApplyHotReload)
                    .opacity(canApplyHotReload ? 1 : 0.45)

                    Button {
                        controller.hotReloadOnFileSave.toggle()
                    } label: {
                        HStack(spacing: 8) {
                            MinkIcon(
                                controller.hotReloadOnFileSave ? .check : .circle,
                                size: 12,
                                appliesBakedRotation: false,
                                tint: controller.hotReloadOnFileSave ? MinkPalette.link.color : MinkPalette.popoverTextSecondary.color
                            )
                            .frame(width: 14)
                            .accessibilityHidden(true)
                            Text("Hot Reload on File Save")
                                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                                .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Divider().overlay(MinkPalette.popoverSeparator.color)

                    Button {
                        isHotReloadMenuOpen = false
                        performOpenDebuggerSettings()
                    } label: {
                        popoverActionRow(icon: .settings, title: "Debugger Settings…")
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .frame(width: 240, alignment: .leading)
                .background(MinkPalette.popoverSurface.color)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("debug.toolbar.hotReloadMenu.popover")
            }
        }
    }

    // MARK: - Narrow Overflow Menu (#868)

    private func overflowMenuButton(layout: DebugToolbarLayout) -> some View {
        Button {
            isOverflowMenuOpen.toggle()
        } label: {
            MinkIcon(.ellipsis, size: 14, appliesBakedRotation: false, tint: MinkPalette.ink.color)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("More debug commands")
        .accessibilityLabel("More debug commands")
        .accessibilityIdentifier("debug.toolbar.overflow")
        .popover(isPresented: $isOverflowMenuOpen, arrowEdge: .bottom) {
            overflowMenuContent(layout: layout)
        }
    }

    private func overflowMenuContent(layout: DebugToolbarLayout) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                isOverflowMenuOpen = false
                controller.restartActiveSession()
            } label: {
                popoverActionRow(icon: .rotateCcw, title: "Restart", shortcut: "⇧⌘F5")
            }
            .buttonStyle(.plain)
            .disabled(!canRestart)
            .opacity(canRestart ? 1 : 0.45)
            .help(restartHelpText)
            .accessibilityLabel("Restart")
            .accessibilityIdentifier("debug.toolbar.overflow.restart")

            Divider().overlay(MinkPalette.popoverSeparator.color)

            Button {
                isOverflowMenuOpen = false
                performHotReloadAction()
            } label: {
                popoverActionRow(icon: .localFireDepartment, title: "Apply Code Changes", shortcut: "⌥F10")
            }
            .buttonStyle(.plain)
            .disabled(!canApplyHotReload)
            .opacity(canApplyHotReload ? 1 : 0.45)
            .help("Apply Code Changes (⌥F10)")
            .accessibilityLabel("Apply Code Changes")
            .accessibilityIdentifier("debug.toolbar.overflow.hotReload")

            Button {
                controller.hotReloadOnFileSave.toggle()
            } label: {
                HStack(spacing: 8) {
                    MinkIcon(
                        controller.hotReloadOnFileSave ? .check : .circle,
                        size: 12,
                        appliesBakedRotation: false,
                        tint: controller.hotReloadOnFileSave ? MinkPalette.link.color : MinkPalette.popoverTextSecondary.color
                    )
                    .frame(width: 14)
                    .accessibilityHidden(true)
                    Text("Hot Reload on File Save")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hot Reload on File Save")
            .accessibilityIdentifier("debug.toolbar.overflow.hotReloadOnSave")

            Divider().overlay(MinkPalette.popoverSeparator.color)

            Button {
                isOverflowMenuOpen = false
                performOpenDebuggerSettings()
            } label: {
                popoverActionRow(icon: .settings, title: "Debugger Settings…")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Debugger Settings")
            .accessibilityIdentifier("debug.toolbar.overflow.settings")

            if !layout.showsInlineThreadSelector && showsThreadSelector {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                ForEach(controller.threads) { thread in
                    let label = Self.threadLabel(id: thread.id, name: thread.name)
                    Button {
                        isOverflowMenuOpen = false
                        controller.selectThread(thread.id)
                    } label: {
                        HStack(spacing: 8) {
                            MinkIcon(
                                selectedThread == thread.id ? .check : .circle,
                                size: 12,
                                appliesBakedRotation: false,
                                tint: selectedThread == thread.id ? MinkPalette.link.color : MinkPalette.popoverTextSecondary.color
                            )
                            .frame(width: 14)
                            .accessibilityHidden(true)
                            Text("Thread \(label)")
                                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                                .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Thread \(label)")
                    .accessibilityIdentifier("debug.toolbar.overflow.thread.\(thread.id)")
                }
            }
        }
        .padding(8)
        .frame(width: 220, alignment: .leading)
        .background(MinkPalette.popoverSurface.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.toolbar.overflow.popover")
    }

    // MARK: - Shared Icon Button

    private func toolbarIconButton(
        icon: MinkIconName,
        tint: Color,
        label: String,
        help: String,
        identifier: String,
        isEnabled: Bool,
        showsSpinner: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                if showsSpinner {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.72)
                        .accessibilityHidden(true)
                } else {
                    MinkIcon(
                        icon,
                        size: 13.5,
                        appliesBakedRotation: false,
                        tint: isEnabled ? tint : MinkPalette.sub.color
                    )
                    .accessibilityHidden(true)
                }
            }
            .frame(width: 26, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isEnabled ? MinkPalette.controlFace.color.opacity(0.55) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.42)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func stageIcon(for stage: DebugSessionStage) -> MinkIconName {
        switch stage {
        case .ready: return .circleDot
        case .starting: return .loader
        case .running: return .play
        case .paused: return .pause
        case .stopping: return .loader
        case .exited: return .circleCheck
        case .failed: return .circleX
        }
    }

    private func stageColor(for stage: DebugSessionStage) -> Color {
        switch stage {
        case .ready: return MinkPalette.sub.color
        case .starting, .running: return MinkPalette.running.color
        case .paused: return MinkPalette.paused.color
        case .stopping: return MinkPalette.stop.color
        case .exited: return MinkPalette.pass.color
        case .failed: return MinkPalette.fail.color
        }
    }
}
