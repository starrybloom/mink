import MinkDesignSystem
import SwiftUI

// MARK: - Restricted / trusted workspace bar

/// Slim workspace-trust and tool-status bar placed below the unified toolbar
/// in the editor column. It mirrors the shared chrome palette and exposes the
/// trust review, revocation, availability retry, and Check action.
@MainActor
public struct WorkspaceTrustBarView: View {
    public static let height: CGFloat = 42

    @Bindable private var tools: WorkspaceToolsController

    public init(tools: WorkspaceToolsController) {
        self.tools = tools
    }

    public var body: some View {
        HStack(spacing: MinkMetrics.spacingSM) {
            MinkIcon(iconName, size: 15, tint: iconTint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    titleText,
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: 1
                )
                .accessibilityIdentifier("workspace.trust.status")

                MinkCrispText(
                    detailText,
                    size: 11,
                    weight: .regular,
                    color: detailColor,
                    horizontalAlignment: .leading,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                .help(detailText)
                .accessibilityIdentifier(tools.isTrusted ? "workspace.tools.status" : "workspace.trust.detail")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            controls
        }
        .padding(.horizontal, MinkMetrics.spacingMD)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: MinkMetrics.hairlineThickness)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.trust.bar")
        .onReceive(NotificationCenter.default.publisher(for: WorkspaceToolsController.trustChanged)) { event in
            if event.object as? WorkspaceToolsController !== tools { tools.syncTrust() }
        }
    }

    private var iconName: MinkIconName {
        if !tools.hasLoadedTrust { return .loaderCircle }
        if !tools.isTrusted { return .lockKeyhole }
        switch tools.availability.state {
        case .available:
            return .shieldCheck
        case .checking, .unknown:
            return .loaderCircle
        case .missing, .incompatible, .blocked, .failed:
            return .triangleAlert
        }
    }

    private var iconTint: Color {
        if !tools.hasLoadedTrust { return MinkPalette.link.color }
        if !tools.isTrusted { return MinkPalette.warn.color }
        switch tools.availability.state {
        case .available:
            return MinkPalette.pass.color
        case .checking, .unknown:
            return MinkPalette.link.color
        case .failed:
            return MinkPalette.fail.color
        case .missing, .incompatible, .blocked:
            return MinkPalette.warn.color
        }
    }

    private var titleText: String {
        if !tools.hasLoadedTrust { return "Checking workspace trust…" }
        if !tools.isTrusted { return "Restricted workspace" }
        return "Trusted workspace"
    }

    private var detailText: String {
        if !tools.hasLoadedTrust {
            return "Project tools stay off until trust is confirmed."
        }
        if !tools.isTrusted {
            if tools.isRevoking {
                return "Stopping workspace tools…"
            }
            if let notice = tools.revocationNotice {
                return notice.message
            }
            if let error = tools.lastErrorMessage {
                return error
            }
            return "Build and Check are blocked. Browsing and editing stay local."
        }
        switch tools.availability.state {
        case .unknown:
            return ".NET SDK availability has not been checked yet."
        case .checking:
            return "Checking .NET SDK availability…"
        default:
            return tools.availability.message
        }
    }

    private var detailColor: Color {
        if !tools.hasLoadedTrust { return MinkPalette.sub.color }
        if !tools.isTrusted {
            if let notice = tools.revocationNotice, !notice.interruptedActions.isEmpty {
                return MinkPalette.warn.color
            }
            if let error = tools.lastErrorMessage, !error.isEmpty {
                return MinkPalette.fail.color
            }
            return MinkPalette.sub.color
        }
        switch tools.availability.state {
        case .failed:
            return MinkPalette.fail.color
        case .missing, .incompatible, .blocked:
            return MinkPalette.warn.color
        default:
            return MinkPalette.sub.color
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 6) {
            if !tools.hasLoadedTrust {
                EmptyView()
            } else if !tools.isTrusted {
                if tools.revocationNotice != nil {
                    WorkspaceToolBarButton(
                        title: "Dismiss",
                        identifier: "workspace.trust.dismissNotice",
                        isEnabled: !tools.isRevoking
                    ) {
                        tools.dismissRevocationNotice()
                    }
                } else if tools.lastErrorMessage != nil {
                    WorkspaceToolBarButton(
                        title: "Dismiss",
                        identifier: "workspace.trust.dismissError",
                        isEnabled: true
                    ) {
                        tools.dismissError()
                    }
                }
                WorkspaceToolBarButton(
                    title: "Review Trust…",
                    identifier: "workspace.trust.review",
                    role: .primary,
                    isEnabled: !tools.isRevoking
                ) {
                    tools.requestWorkspaceTrust()
                }
            } else {
                if tools.canRetryToolAvailability {
                    WorkspaceToolBarButton(
                        title: "Retry",
                        identifier: "workspace.tools.retry",
                        isEnabled: true
                    ) {
                        Task { await tools.retryToolAvailability() }
                    }
                }
                WorkspaceToolBarButton(
                    title: "Check",
                    identifier: "workspace.tools.check",
                    isEnabled: true
                ) {
                    Task { await tools.perform(.check) }
                }
                WorkspaceToolBarButton(
                    title: "Revoke Trust",
                    identifier: "workspace.trust.revoke",
                    role: .destructive,
                    isEnabled: !tools.isRevoking
                ) {
                    Task { await tools.revokeTrust() }
                }
            }
        }
    }
}

@MainActor
struct WorkspaceToolBarButton: View {
    enum Role {
        case secondary
        case primary
        case destructive
    }

    let title: String
    let identifier: String
    var role: Role = .secondary
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            MinkCrispText(
                title,
                size: 12,
                weight: .medium,
                color: labelColor,
                horizontalAlignment: .center,
                lineLimit: 1
            )
            .padding(.horizontal, 9)
            .frame(minHeight: 24)
            .background(background)
            .opacity(isEnabled ? 1 : MinkInteractionState.disabled.appearance.contentOpacity)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .help(title)
    }

    private var labelColor: Color {
        switch role {
        case .primary:
            return MinkPalette.onPrimary.color
        case .secondary:
            return MinkPalette.ink.color
        case .destructive:
            return MinkPalette.fail.color
        }
    }

    @ViewBuilder
    private var background: some View {
        switch role {
        case .primary:
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.dialogPrimaryButtonFill.color)
        case .secondary, .destructive:
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.dialogButtonFill.color)
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        isHovered ? MinkPalette.link.color : MinkPalette.dialogBorder.color,
                        lineWidth: 1
                    )
            }
        }
    }
}

// MARK: - Explicit trust prompt

/// Window-owned trust decision. Explains the exact requested action and exact
/// workspace folder before granting; cancelling dismisses without starting
/// anything.
@MainActor
public struct WorkspaceTrustPromptView: View {
    public let request: WorkspaceTrustRequest
    public let isGranting: Bool
    public let errorMessage: String?
    public let onTrust: @MainActor @Sendable () -> Void
    public let onCancel: @MainActor @Sendable () -> Void

    @FocusState private var focusedSlot: FocusSlot?

    private enum FocusSlot: Hashable {
        case cancel
        case trust
    }

    public init(
        request: WorkspaceTrustRequest,
        isGranting: Bool,
        errorMessage: String? = nil,
        onTrust: @escaping @MainActor @Sendable () -> Void,
        onCancel: @escaping @MainActor @Sendable () -> Void
    ) {
        self.request = request
        self.isGranting = isGranting
        self.errorMessage = errorMessage
        self.onTrust = onTrust
        self.onCancel = onCancel
    }

    public var body: some View {
        ZStack {
            MinkPalette.dialogScrim.color
                .ignoresSafeArea()
                .accessibilityHidden(true)

            dialog
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand {
            if !isGranting { onCancel() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("workspaceTrust.overlay")
    }

    private var dialog: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 11) {
                MinkIcon(
                    .lockKeyhole,
                    size: MinkMetrics.dialogIconSize,
                    tint: MinkPalette.warn.color
                )
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        request.title,
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    .accessibilityIdentifier("workspaceTrust.title")

                    MinkCrispText(
                        request.message,
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil,
                        lineSpacing: 2.2
                    )
                    .accessibilityIdentifier("workspaceTrust.message")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 18)
            .padding(.horizontal, 18)

            VStack(alignment: .leading, spacing: 10) {
                detailRow(
                    label: "Requested action",
                    value: "\(request.actionSummary) (\(request.commandSummary))",
                    identifier: "workspaceTrust.action",
                    monospaced: false
                )
                detailRow(
                    label: "Exact folder",
                    value: request.path,
                    identifier: "workspaceTrust.path",
                    monospaced: true
                )
            }
            .padding(.top, 14)
            .padding(.horizontal, 18)

            if let errorMessage, !errorMessage.isEmpty {
                MinkCrispText(
                    errorMessage,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.fail.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                .padding(.top, 10)
                .padding(.horizontal, 18)
                .accessibilityIdentifier("workspaceTrust.error")
            }

            Spacer(minLength: 18)

            HStack(spacing: 0) {
                Spacer(minLength: MinkMetrics.spacingMD)
                HStack(spacing: MinkMetrics.spacingSM) {
                    let cancelAction = MinkWindowDialogAction(
                        title: "Cancel",
                        role: .secondary,
                        isEnabled: !isGranting,
                        accessibilityIdentifier: "workspaceTrust.cancel",
                        action: onCancel
                    )
                    MinkDialogActionButton(
                        action: cancelAction,
                        minWidth: 83,
                        defaultIdentifier: "workspaceTrust.cancel",
                        isFocused: focusedSlot == .cancel
                    )
                    .focused($focusedSlot, equals: .cancel)
                    .keyboardShortcut(.cancelAction)

                    let trustAction = MinkWindowDialogAction(
                        title: request.confirmTitle,
                        role: .primary,
                        isEnabled: !isGranting,
                        accessibilityIdentifier: "workspaceTrust.trust",
                        action: onTrust
                    )
                    MinkDialogActionButton(
                        action: trustAction,
                        minWidth: 112,
                        defaultIdentifier: "workspaceTrust.trust",
                        isFocused: focusedSlot == .trust
                    )
                    .focused($focusedSlot, equals: .trust)
                }
            }
            .padding(.horizontal, 17)
            .padding(.bottom, 18)
        }
        .frame(width: 560, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(MinkWindowDialogSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(request.title))
        .accessibilityIdentifier("workspaceTrust.surface")
    }

    private func detailRow(
        label: String,
        value: String,
        identifier: String,
        monospaced: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MinkCrispText(
                label,
                size: 11,
                weight: .semibold,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                lineLimit: 1
            )
            if monospaced {
                MinkCrispText(
                    value,
                    font: .monospacedSystemFont(ofSize: 12, weight: .regular),
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: 3,
                    truncationMode: .middle
                )
                .textSelection(.enabled)
                .help(value)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
            } else {
                MinkCrispText(
                    value,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: 2
                )
                .help(value)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Independent operation rows

/// Progress and per-operation Cancel controls shown inside the Output panel.
@MainActor
public struct WorkspaceToolOperationsView: View {
    @Bindable private var tools: WorkspaceToolsController
    public let onCancel: ((UInt64) -> Void)?

    public init(
        tools: WorkspaceToolsController,
        onCancel: ((UInt64) -> Void)? = nil
    ) {
        self.tools = tools
        self.onCancel = onCancel
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(tools.operations.reversed()) { operation in
                    operationRow(operation)
                        .overlay(alignment: .bottom) {
                            MinkPalette.line.color.frame(height: MinkMetrics.hairlineThickness)
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MinkPalette.console.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.tools.operations")
    }

    private func operationRow(_ operation: WorkspaceToolOperation) -> some View {
        HStack(spacing: MinkMetrics.spacingSM) {
            MinkIcon(
                iconName(for: operation),
                size: 14,
                tint: statusColor(for: operation)
            )
            .accessibilityHidden(true)

            MinkCrispText(
                operation.action.title,
                size: 12,
                weight: .semibold,
                color: MinkPalette.ink.color,
                horizontalAlignment: .leading,
                lineLimit: 1
            )

            MinkCrispText(
                operation.statusTitle,
                size: 11,
                weight: .medium,
                color: statusColor(for: operation),
                horizontalAlignment: .leading,
                lineLimit: 1
            )

            MinkCrispText(
                operation.message,
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                lineLimit: 1,
                truncationMode: .tail
            )
            .help(operation.message)
            .frame(maxWidth: .infinity, alignment: .leading)

            if operation.canCancel {
                WorkspaceToolBarButton(
                    title: "Cancel \(operation.action.title)",
                    identifier: "workspace.tools.cancel.\(operation.id)",
                    isEnabled: true
                ) {
                    if let onCancel {
                        onCancel(operation.id)
                    } else {
                        Task { await tools.cancelOperation(id: operation.id) }
                    }
                }
            }
        }
        .padding(.horizontal, MinkMetrics.spacingMD)
        .frame(minHeight: 28)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(for: operation))
        .accessibilityIdentifier("workspace.tools.operation.\(operation.id)")
    }

    private func accessibilityLabel(for operation: WorkspaceToolOperation) -> String {
        var parts = [operation.action.title, operation.statusTitle]
        if !operation.message.isEmpty {
            parts.append(operation.message)
        }
        return parts.joined(separator: ", ")
    }

    private func iconName(for operation: WorkspaceToolOperation) -> MinkIconName {
        switch operation.state {
        case .running:
            return operation.isCancelRequested ? .loaderCircle : .activity
        case .succeeded:
            return .circleCheck
        case .failed:
            return .circleX
        case .cancelled:
            return operation.wasInterruptedByRevocation ? .triangleAlert : .x
        }
    }

    private func statusColor(for operation: WorkspaceToolOperation) -> Color {
        switch operation.state {
        case .running:
            return MinkPalette.link.color
        case .succeeded:
            return MinkPalette.pass.color
        case .failed:
            return MinkPalette.fail.color
        case .cancelled:
            return operation.wasInterruptedByRevocation
                ? MinkPalette.warn.color
                : MinkPalette.sub.color
        }
    }
}
