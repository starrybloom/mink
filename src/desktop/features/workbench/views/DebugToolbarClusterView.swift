import Foundation
import MinkDesignSystem
import SwiftUI

/// Unified Debug toolbar cluster covering all 8 Pencil variants (`e0QWm`,
/// `z5LOA`/`bgpzU`, `GXaTP`/`efIqy`): Paused, Running, Starting, Stepping,
/// Stopping, Attached, Unavailable, and Historical (#116, #117, #122, #126,
/// #259, #490).
@MainActor
public struct DebugToolbarClusterView: View {
    @Bindable private var controller: DebugController
    public let onApplyCodeChanges: (() -> Void)?
    public let onOpenDebuggerSettings: (() -> Void)?
    public let onOpenAttachDialog: (() -> Void)?
    public let onStartDebugging: (() -> Void)?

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

    private var canContinue: Bool {
        guard !isTransitionInFlight, !controller.isHistoricalMode else { return false }
        guard let session = activeSession else { return false }
        return session.stage == .paused && displayState.allowsContinue
    }

    private var canPause: Bool {
        guard !isTransitionInFlight, !controller.isHistoricalMode else { return false }
        guard let session = activeSession else { return false }
        return session.stage == .running && displayState.allowsPause
    }

    private var canDisconnect: Bool {
        guard let session = activeSession, !session.stage.isTerminal else { return false }
        return displayState != .stopping && displayState != .unavailable
    }

    private var canRestart: Bool {
        guard let session = activeSession, !session.stage.isTerminal else { return false }
        guard !isAttachedSession else { return false }
        return !isTransitionInFlight && displayState != .unavailable
    }

    private var canStepExecution: Bool {
        guard !isTransitionInFlight, !controller.isHistoricalMode else { return false }
        guard let session = activeSession else { return false }
        return session.stage == .paused && displayState.allowsStepping
    }

    private var canShowNextStatement: Bool {
        if controller.isHistoricalMode {
            return controller.activeHistoricalSnapshot != nil
        }
        guard !isTransitionInFlight, let session = activeSession else { return false }
        return session.stage == .paused
    }

    private var canStepBackward: Bool {
        guard let session = activeSession, !session.stage.isTerminal, !isTransitionInFlight else { return false }
        guard let nav = controller.historicalNavigationState, nav.totalSnapshots > 0 else { return false }
        if let activeIndex = nav.activeSnapshotIndex {
            return activeIndex > 0
        }
        return true
    }

    private var canStepForward: Bool {
        guard !isTransitionInFlight else { return false }
        return controller.isHistoricalMode
    }

    private var canApplyHotReload: Bool {
        guard !isTransitionInFlight, !controller.isHistoricalMode else { return false }
        guard let session = activeSession, !session.stage.isTerminal else { return false }
        return session.hotReloadSupported && (session.stage == .running || session.stage == .paused)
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

    // MARK: - Body

    public var body: some View {
        HStack(spacing: 6) {
            sessionSwitcherMenu
            toolbarDivider
            statusPill
            toolbarDivider
            executionCluster
            toolbarDivider
            steppingCluster
            toolbarDivider
            historicalStepCluster
            toolbarDivider
            hotReloadCluster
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

    // MARK: - Session Switcher (#126)

    private var sessionSwitcherMenu: some View {
        HStack(spacing: 4) {
            Menu {
                sessionSwitcherMenuItems
            } label: {
                sessionSwitcherLabel
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(sessionSwitcherHelpText)
            .accessibilityLabel(sessionSwitcherAccessibilityLabel)
            .accessibilityIdentifier("debug.toolbar.sessionSwitcher")

            if hasUnseenBackgroundStop {
                unseenBackgroundStopBadge
            }
        }
    }

    @ViewBuilder
    private var sessionSwitcherMenuItems: some View {
        if controller.sessions.isEmpty {
            Text("No active debug sessions")
        } else {
            Section("Active Sessions") {
                ForEach(controller.sessions, id: \.sessionId) { session in
                    Button {
                        controller.selectSession(sessionID: session.sessionId)
                    } label: {
                        HStack {
                            Text(sessionMenuRowLabel(session))
                            if session.sessionId == controller.activeSessionID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        }
        Divider()
        Button("Start Debugging (F5)") {
            if let onStartDebugging {
                onStartDebugging()
            } else {
                controller.startDebugging()
            }
        }
        Button("Attach to Process… (⌥⌘P)") {
            if let onOpenAttachDialog {
                onOpenAttachDialog()
            } else {
                controller.openAttachProcessDialog()
            }
        }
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

    private var sessionSwitcherLabel: some View {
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

                if let pid = session.pid {
                    Text("PID \(String(pid))")
                        .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.sub.color)
                        .monospacedDigit()
                        .lineLimit(1)
                }

                ownershipPill(session.ownership)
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

    private func sessionMenuRowLabel(_ session: DebugSessionSnapshot) -> String {
        let name = sessionDisplayName(session)
        let pidText = session.pid.map { " · PID \(String($0))" } ?? ""
        let ownershipText = session.ownership == .attached ? "Attached" : "Launched"
        let unseenText = (session.hasUnseenBackgroundStop && session.sessionId != controller.activeSessionID)
            ? " • Unseen stop"
            : ""
        return "\(name)\(pidText) [\(ownershipText) · \(session.stage.displayName)]\(unseenText)"
    }

    private var sessionSwitcherAccessibilityLabel: String {
        guard let session = activeSession else {
            return "Debug session switcher, no active session"
        }
        let name = sessionDisplayName(session)
        let pidText = session.pid.map { ", PID \(String($0))" } ?? ""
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
        return HStack(spacing: 5) {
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

    private var executionCluster: some View {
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
                    help: "Detach from Process (⌃⇧F5)",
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

            toolbarIconButton(
                icon: .rotateCcw,
                tint: MinkPalette.pass.color,
                label: "Restart",
                help: isAttachedSession
                    ? "Restart (⇧⌘F5) — Disabled for attached sessions. Detach and attach again instead."
                    : "Restart Debugging (⇧⌘F5)",
                identifier: "debug.toolbar.restart",
                isEnabled: canRestart
            ) {
                controller.restartActiveSession()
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

            Menu {
                Button("Apply Code Changes (⌥F10)") {
                    performHotReloadAction()
                }
                .disabled(!canApplyHotReload)

                Button {
                    controller.hotReloadOnFileSave.toggle()
                } label: {
                    HStack {
                        Text("Hot Reload on File Save")
                        if controller.hotReloadOnFileSave {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                Divider()

                Button("Debugger Settings…") {
                    performOpenDebuggerSettings()
                }
            } label: {
                MinkIcon(.chevronDown, size: 10, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .frame(width: 14, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Hot Reload options")
            .accessibilityLabel("Hot Reload options")
            .accessibilityIdentifier("debug.toolbar.hotReloadMenu")
        }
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
