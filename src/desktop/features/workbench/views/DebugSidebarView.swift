import Foundation
import MinkDesignSystem
import SwiftUI

/// Left rail `.debug` sidebar showing Active Sessions, quick launch actions,
/// and collapsible Threads & Call Stack, Breakpoints, and Watch sections
/// (#116, #117, #126, matching Pencil `O8wRb`/`l4T83`).
@MainActor
public struct DebugSidebarView: View {
    @Bindable private var controller: DebugController
    public let onStartDebugging: (() -> Void)?
    public let onAttachToProcess: (() -> Void)?
    public let onOpenToolWindow: ((DebugToolWindowTab) -> Void)?
    public let onOpenDebuggerSettings: (() -> Void)?

    @State private var isCallStackExpanded = true
    @State private var isBreakpointsExpanded = true
    @State private var isWatchExpanded = true

    public init(
        controller: DebugController,
        onStartDebugging: (() -> Void)? = nil,
        onAttachToProcess: (() -> Void)? = nil,
        onOpenToolWindow: ((DebugToolWindowTab) -> Void)? = nil,
        onOpenDebuggerSettings: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onStartDebugging = onStartDebugging
        self.onAttachToProcess = onAttachToProcess
        self.onOpenToolWindow = onOpenToolWindow
        self.onOpenDebuggerSettings = onOpenDebuggerSettings
    }

    public func openToolWindowTab(_ tab: DebugToolWindowTab) {
        controller.selectToolWindowTab(tab)
        onOpenToolWindow?(tab)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            hairline
            quickLaunchBar
            if let errorMessage = controller.lastErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
               !errorMessage.isEmpty {
                errorBanner(message: errorMessage)
            }
            hairline
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    activeSessionsSection
                    hairline
                    callStackSection
                    hairline
                    breakpointsSection
                    hairline
                    watchSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.sidebarSurface.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debug sidebar")
        .accessibilityIdentifier("debug.sidebar")
    }

    private var hairline: some View {
        Rectangle()
            .fill(MinkPalette.sidebarRule.color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 6) {
            MinkIcon(.bug, size: 14, appliesBakedRotation: false, tint: MinkPalette.iconDebug.color)
                .accessibilityHidden(true)
            Text("Debug")
                .font(MinkTypography.font(size: 13.5, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("debug.sidebar.title")

            Spacer(minLength: 4)

            if let onOpenDebuggerSettings {
                Button {
                    onOpenDebuggerSettings()
                } label: {
                    MinkIcon(.settings, size: 14, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Debugger Settings…")
                .accessibilityLabel("Debugger Settings")
                .accessibilityIdentifier("debug.sidebar.settings")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    // MARK: - Quick Launch Controls

    private var quickLaunchBar: some View {
        HStack(spacing: 6) {
            Button {
                if let onStartDebugging {
                    onStartDebugging()
                } else {
                    controller.requestStartDebugging()
                }
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(.play, size: 11.5, appliesBakedRotation: false, tint: MinkPalette.onPrimary.color)
                        .accessibilityHidden(true)
                    Text("Start Debugging")
                        .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.onPrimary.color)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.homePrimaryActionFill.color)
                )
            }
            .buttonStyle(.plain)
            .help("Start Debugging (F5)")
            .accessibilityLabel("Start Debugging")
            .accessibilityIdentifier("debug.sidebar.startDebugging")

            Button {
                if let onAttachToProcess {
                    onAttachToProcess()
                } else {
                    controller.openAttachProcessDialog()
                }
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(.link, size: 11.5, appliesBakedRotation: false, tint: MinkPalette.ink.color)
                        .accessibilityHidden(true)
                    Text("Attach…")
                        .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.controlFace.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .help("Attach to Process… (⌥⌘P)")
            .accessibilityLabel("Attach to Process")
            .accessibilityIdentifier("debug.sidebar.attachProcess")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func errorBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            MinkIcon(.triangleAlert, size: 12, appliesBakedRotation: false, tint: MinkPalette.fail.color)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.fail.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                controller.dismissLastError()
            } label: {
                MinkIcon(.x, size: 11, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss error")
            .accessibilityLabel("Dismiss debug error")
            .accessibilityIdentifier("debug.sidebar.errorBanner.dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(MinkPalette.fail.color.opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MinkPalette.fail.color.opacity(0.28))
                .frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.sidebar.errorBanner")
    }

    // MARK: - Active Sessions (#126)

    private var activeSessionsSection: some View {
        let liveSessions = controller.liveSessions
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ACTIVE SESSIONS")
                    .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                Spacer()
                if !liveSessions.isEmpty {
                    Text("\(liveSessions.count)")
                        .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            if liveSessions.isEmpty {
                emptySessionsCard
            } else {
                VStack(spacing: 4) {
                    ForEach(liveSessions, id: \.sessionId) { session in
                        sessionRow(session)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.sidebar.sessions")
    }

    private var emptySessionsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                MinkIcon(.bug, size: 14, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .accessibilityHidden(true)
                Text("No active debug sessions")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
            }
            Text("Press F5 to start debugging your startup project, or press ⌥⌘P to attach to a running .NET process.")
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.canvas.color.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("debug.sidebar.emptyState")
    }

    private func sessionRow(_ session: DebugSessionSnapshot) -> some View {
        let isActive = session.sessionId == controller.activeSessionID
        let isAttached = session.ownership == .attached
        let hasUnseenStop = session.hasUnseenBackgroundStop && !isActive
        let title = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? session.processName
            : session.projectName

        return HStack(alignment: .center, spacing: 6) {
            Button {
                controller.selectSession(sessionID: session.sessionId)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        MinkIcon(
                            stageIcon(for: session.stage),
                            size: 11.5,
                            appliesBakedRotation: false,
                            tint: stageTint(for: session.stage)
                        )
                        .accessibilityHidden(true)

                        Text(title)
                            .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                            .foregroundStyle(isActive ? MinkPalette.onSelected.color : MinkPalette.ink.color)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if let pid = session.pid {
                            Text(verbatim: "PID \(String(pid))")
                                .font(MinkTypography.font(size: 10.5, weight: .regular, family: .monospaced))
                                .foregroundStyle(isActive ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color)
                                .monospacedDigit()
                                .lineLimit(1)
                        }

                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 5) {
                        compactChip(
                            icon: isAttached ? .link : .bug,
                            text: isAttached ? "Attached" : "Launched",
                            tint: isAttached ? MinkPalette.link.color : MinkPalette.iconDebug.color
                        )
                        compactChip(
                            icon: stageIcon(for: session.stage),
                            text: session.stage.displayName,
                            tint: stageTint(for: session.stage)
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(verbatim: "\(title)\(session.pid.map { ", PID \(String($0))" } ?? ""), \(isAttached ? "Attached" : "Launched"), \(session.stage.displayName)\(hasUnseenStop ? ", unseen background stop" : "")")
            )
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityIdentifier("debug.sidebar.session.\(session.sessionId)")

            if hasUnseenStop {
                HStack(spacing: 3) {
                    Circle()
                        .fill(MinkPalette.paused.color)
                        .frame(width: 6, height: 6)
                    Text("Paused")
                        .font(MinkTypography.font(size: 9.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.pausedBadge.color)
                }
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(
                    Capsule(style: .continuous)
                        .fill(MinkPalette.paused.color.opacity(0.18))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(MinkPalette.paused.color.opacity(0.35), lineWidth: 1)
                )
                .help("Paused in background — click session to inspect")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Unseen background stop")
                .accessibilityIdentifier("debug.sidebar.session.\(session.sessionId).unseenBadge")
            }

            if !session.stage.isTerminal {
                Button {
                    if isAttached {
                        controller.detachSession(sessionID: session.sessionId)
                    } else {
                        controller.stopSession(sessionID: session.sessionId)
                    }
                } label: {
                    MinkIcon(
                        isAttached ? .link : .square,
                        size: 11.5,
                        appliesBakedRotation: false,
                        tint: MinkPalette.stop.color
                    )
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.controlFace.color.opacity(0.65))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isAttached
                    ? !controller.canDetachSession(sessionID: session.sessionId)
                    : !controller.canStopSession(sessionID: session.sessionId))
                .help(isAttached ? "Detach from \(title)" : "Stop \(title) (Shift+F5)")
                .accessibilityLabel(isAttached ? "Detach \(title)" : "Stop \(title)")
                .accessibilityIdentifier(
                    "debug.sidebar.session.\(session.sessionId).\(isAttached ? "detach" : "stop")"
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isActive ? MinkPalette.selection.color : MinkPalette.canvas.color.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isActive ? MinkPalette.link.color.opacity(0.45) : MinkPalette.line.color, lineWidth: 1)
        )
    }

    // MARK: - Collapsible Sections

    private var callStackSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                title: "Threads & Call Stack",
                count: controller.callStack.count,
                isExpanded: $isCallStackExpanded,
                tab: .callStack,
                identifier: "debug.sidebar.section.callStack"
            )

            if isCallStackExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    if controller.callStack.isEmpty {
                        Text("Not paused — no active call stack.")
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    } else {
                        if !controller.threads.isEmpty {
                            Text("\(controller.threads.count) \(controller.threads.count == 1 ? "thread" : "threads")")
                                .font(MinkTypography.font(size: 10.5, weight: .medium, family: .ui))
                                .foregroundStyle(MinkPalette.sub.color)
                                .padding(.horizontal, 12)
                        }
                        ForEach(controller.callStack.prefix(6)) { frame in
                            let isSelected = controller.selectedFrameID == frame.frameID
                            Button {
                                controller.selectFrame(frame.frameID)
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(frame.methodSignature)
                                        .font(MinkTypography.font(size: 11.5, weight: isSelected ? .semibold : .medium, family: .monospaced))
                                        .foregroundStyle(isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    if let file = frame.sourceFile, let line = controller.shown(frame).sourceLine {
                                        Text("\((file as NSString).lastPathComponent):\(line)")
                                            .font(MinkTypography.font(size: 10.5, weight: .regular, family: .ui))
                                            .foregroundStyle(isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isSelected ? MinkPalette.selection.color : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 6)
                            .accessibilityIdentifier("debug.sidebar.frame.\(frame.frameID)")
                        }
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private var breakpointsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                title: "Breakpoints",
                count: controller.breakpoints.count,
                isExpanded: $isBreakpointsExpanded,
                tab: .breakpoints,
                identifier: "debug.sidebar.section.breakpoints",
                trailingAccessory: {
                    Button {
                        controller.openNewFunctionBreakpointSheet()
                    } label: {
                        MinkIcon(.plus, size: 12, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New Function Breakpoint…")
                    .accessibilityLabel("New Function Breakpoint")
                    .accessibilityIdentifier("debug.sidebar.breakpoints.addFunction")
                }
            )

            if isBreakpointsExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    if controller.breakpoints.isEmpty {
                        Text("No breakpoints set.")
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(controller.breakpoints, id: \.id) { bp in
                            let glyphKind = DebugGutterOverlayHelpers.glyphKind(
                                for: bp,
                                atLine: bp.boundLine ?? bp.requestedLine,
                                isSessionActive: controller.hasLiveSession
                            )
                            HStack(spacing: 6) {
                                Toggle(isOn: Binding(
                                    get: { bp.enabled },
                                    set: { controller.setBreakpointEnabled(id: bp.id, enabled: $0) }
                                )) {
                                    EmptyView()
                                }
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .accessibilityLabel("Toggle breakpoint \(breakpointTitle(bp))")
                                .accessibilityIdentifier("debug.sidebar.breakpoint.\(bp.id).toggle")

                                DebugBreakpointGlyphView(
                                    kind: glyphKind,
                                    isConditional: DebugBreakpointsWindowSupport.hasConditionOrHitCount(bp),
                                    isSessionActive: controller.hasLiveSession,
                                    size: 11
                                )
                                .help(DebugBreakpointsWindowSupport.tooltipText(for: bp, isSessionActive: controller.hasLiveSession))

                                Button {
                                    controller.navigateToBreakpoint(bp)
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(breakpointTitle(bp))
                                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                                            .foregroundStyle(bp.enabled ? MinkPalette.ink.color : MinkPalette.sub.color)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(breakpointTitle(bp))
                                .accessibilityIdentifier("debug.sidebar.breakpoint.\(bp.id)")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 3)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private var watchSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                title: "Watch",
                count: controller.watches.count,
                isExpanded: $isWatchExpanded,
                tab: .watch,
                identifier: "debug.sidebar.section.watch"
            )

            if isWatchExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    if controller.watches.isEmpty {
                        Text("No watch expressions.")
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(controller.watches) { watch in
                            let isStale = watch.isStale
                            let hasError = !(watch.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                            let displayValue = DebugWatchSupport.displayValue(
                                for: watch,
                                hexadecimal: controller.hexadecimalDisplay
                            )
                            let valueText = displayValue.isEmpty ? "—" : displayValue
                            HStack(spacing: 6) {
                                Text(watch.expression)
                                    .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                                    .foregroundStyle(isStale ? MinkPalette.muted.color : MinkPalette.ink.color)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                if watch.changed && !isStale {
                                    Text("Changed")
                                        .font(MinkTypography.font(for: .badge))
                                        .foregroundStyle(MinkPalette.fail.color)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(MinkPalette.fail.color.opacity(0.14))
                                        )
                                }
                                if let stale = DebugWatchSupport.staleStatusLabel(for: watch) {
                                    Text(stale)
                                        .font(MinkTypography.font(for: .badge))
                                        .foregroundStyle(MinkPalette.muted.color)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(MinkPalette.controlInactiveFill.color)
                                        )
                                }
                                Text(valueText)
                                    .font(MinkTypography.font(
                                        size: 11.5,
                                        weight: watch.changed && !isStale ? .semibold : .regular,
                                        family: .monospaced
                                    ))
                                    .foregroundStyle(
                                        isStale
                                            ? MinkPalette.muted.color
                                            : (hasError || watch.changed ? MinkPalette.fail.color : MinkPalette.sub.color)
                                    )
                                    .opacity(isStale ? 0.72 : 1)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 3)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(
                                Text(verbatim: "\(watch.expression), \(valueText)\(watch.changed && !isStale ? ", Changed" : "")\(isStale ? ", Stale" : "")")
                            )
                            .accessibilityIdentifier("debug.sidebar.watch.\(watch.id)")
                        }
                    }
                }
                .padding(.bottom, 10)
            }
        }
    }

    // MARK: - Section Header & Chips

    private func sectionHeader<Trailing: View>(
        title: String,
        count: Int,
        isExpanded: Binding<Bool>,
        tab: DebugToolWindowTab,
        identifier: String,
        @ViewBuilder trailingAccessory: () -> Trailing = { EmptyView() }
    ) -> some View {
        HStack(spacing: 4) {
            Button {
                isExpanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(
                        isExpanded.wrappedValue ? .chevronDown : .chevronRight,
                        size: 11,
                        appliesBakedRotation: false,
                        tint: MinkPalette.sub.color
                    )
                    .accessibilityHidden(true)
                    Text(title)
                        .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(1)
                    if count > 0 {
                        Text("\(count)")
                            .font(MinkTypography.font(size: 10.5, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                            .monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) (\(count))")
            .accessibilityIdentifier(identifier)

            Spacer(minLength: 4)

            trailingAccessory()

            Button {
                openToolWindowTab(tab)
            } label: {
                MinkIcon(.externalLink, size: 11.5, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(tab.title) in Debug tool window")
            .accessibilityLabel("Open \(tab.title) in tool window")
            .accessibilityIdentifier("debug.sidebar.openToolWindow.\(tab.rawValue)")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    private func compactChip(icon: MinkIconName, text: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            MinkIcon(icon, size: 9.5, appliesBakedRotation: false, tint: tint)
                .accessibilityHidden(true)
            Text(text)
                .font(MinkTypography.font(size: 10, weight: .semibold, family: .ui))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(tint.opacity(0.14))
        )
    }

    private func breakpointTitle(_ bp: SessionBreakpoint) -> String {
        if bp.kind == .function, let fn = bp.functionName, !fn.isEmpty {
            return fn
        }
        let file = bp.canonicalPath.map { ($0 as NSString).lastPathComponent } ?? "Unknown"
        if let line = bp.boundLine ?? bp.requestedLine {
            return "\(file):\(line)"
        }
        return file
    }

    private func stageIcon(for stage: DebugSessionStage) -> MinkIconName {
        switch stage {
        case .ready: return .circleDot
        case .starting, .stopping: return .loader
        case .running: return .play
        case .paused: return .pause
        case .exited: return .circleCheck
        case .failed: return .circleX
        }
    }

    private func stageTint(for stage: DebugSessionStage) -> Color {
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
