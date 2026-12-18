import SwiftUI

/// Visual role for a button inside a window-owned Mink dialog.
public enum MinkDialogButtonRole: String, Sendable, Hashable {
    case primary
    case secondary
    case destructive
}

/// Describes a button action inside `MinkWindowDialogView`.
public struct MinkWindowDialogAction: Sendable {
    public let title: String
    public let role: MinkDialogButtonRole
    public let isEnabled: Bool
    public let accessibilityIdentifier: String?
    public let handler: @MainActor @Sendable () -> Void

    public init(
        title: String,
        role: MinkDialogButtonRole,
        isEnabled: Bool = true,
        accessibilityIdentifier: String? = nil,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        self.title = title
        self.role = role
        self.isEnabled = isEnabled
        self.accessibilityIdentifier = accessibilityIdentifier
        self.handler = action
    }

    @MainActor
    @discardableResult
    public func invoke() -> Bool {
        guard isEnabled else { return false }
        handler()
        return true
    }
}

/// Reusable window-owned confirmation, recovery, and error dialog matching
/// Board 08 (`iGs7o`, `sAC16`, `t7Q7b` Light & Dark, `388x146` reference size).
///
/// Keeps destructive or neutral-leading choices visually separated on the
/// leading edge from the trailing Cancel / Primary action cluster, and grows
/// cleanly for longer or localized text.
@MainActor
public struct MinkWindowDialogView: View {
    public let icon: MinkIconName
    public let iconTint: MinkColorToken
    public let title: String
    public let message: String
    public let leadingAction: MinkWindowDialogAction?
    public let secondaryAction: MinkWindowDialogAction?
    public let primaryAction: MinkWindowDialogAction
    public let accessibilityIdentifierPrefix: String

    @FocusState private var focusedSlot: FocusSlot?

    private enum FocusSlot: Hashable {
        case leading
        case secondary
        case primary
    }

    public init(
        icon: MinkIconName,
        iconTint: MinkColorToken = MinkPalette.link,
        title: String,
        message: String,
        leadingAction: MinkWindowDialogAction? = nil,
        secondaryAction: MinkWindowDialogAction? = nil,
        primaryAction: MinkWindowDialogAction,
        accessibilityIdentifierPrefix: String = "dialog"
    ) {
        self.icon = icon
        self.iconTint = iconTint
        self.title = title
        self.message = message
        self.leadingAction = leadingAction
        self.secondaryAction = secondaryAction
        self.primaryAction = primaryAction
        self.accessibilityIdentifierPrefix = accessibilityIdentifierPrefix
    }

    // MARK: - Board 08 Presets

    /// Board 08 `Mink / Confirm close` (`iGs7o` / `p2fSw`).
    public static func confirmClose(
        documentName: String,
        onDontSave: @escaping @MainActor @Sendable () -> Void,
        onCancel: @escaping @MainActor @Sendable () -> Void,
        onSave: @escaping @MainActor @Sendable () -> Void,
        accessibilityIdentifierPrefix: String = "dialog.confirmClose"
    ) -> MinkWindowDialogView {
        MinkWindowDialogView(
            icon: .filePenLine,
            iconTint: MinkPalette.link,
            title: "Save changes to “\(documentName)”?",
            message: "If you don’t save, your changes to this file will\nbe lost.",
            leadingAction: MinkWindowDialogAction(
                title: "Don’t Save",
                role: .destructive,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).dontSave",
                action: onDontSave
            ),
            secondaryAction: MinkWindowDialogAction(
                title: "Cancel",
                role: .secondary,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).cancel",
                action: onCancel
            ),
            primaryAction: MinkWindowDialogAction(
                title: "Save",
                role: .primary,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).save",
                action: onSave
            ),
            accessibilityIdentifierPrefix: accessibilityIdentifierPrefix
        )
    }

    /// Board 08 `Mink / Recover edits` (`sAC16` / `yJ5lT`).
    public static func recoverEdits(
        documentName: String,
        timestamp: String = "10:42 AM",
        onDiscard: @escaping @MainActor @Sendable () -> Void,
        onNotNow: @escaping @MainActor @Sendable () -> Void,
        onReviewCopy: @escaping @MainActor @Sendable () -> Void,
        accessibilityIdentifierPrefix: String = "dialog.recoverEdits"
    ) -> MinkWindowDialogView {
        MinkWindowDialogView(
            icon: .history,
            iconTint: MinkPalette.link,
            title: "Recover edits to “\(documentName)”?",
            message: "Review the edits from \(timestamp) in a copy\nbefore replacing the saved file.",
            leadingAction: MinkWindowDialogAction(
                title: "Discard Edits",
                role: .destructive,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).discard",
                action: onDiscard
            ),
            secondaryAction: MinkWindowDialogAction(
                title: "Not Now",
                role: .secondary,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).notNow",
                action: onNotNow
            ),
            primaryAction: MinkWindowDialogAction(
                title: "Review Copy",
                role: .primary,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).reviewCopy",
                action: onReviewCopy
            ),
            accessibilityIdentifierPrefix: accessibilityIdentifierPrefix
        )
    }

    /// Board 08 `Mink / Open failed` (`t7Q7b` / `eA1ja`).
    public static func openFailed(
        targetName: String,
        currentWorkspaceName: String,
        stayActionTitle: String? = nil,
        folderDescription: String? = nil,
        recoveryMessage: String? = nil,
        locateTitle: String = "Locate…",
        onStay: @escaping @MainActor @Sendable () -> Void,
        onLocate: @escaping @MainActor @Sendable () -> Void,
        onTryAgain: @escaping @MainActor @Sendable () -> Void,
        accessibilityIdentifierPrefix: String = "dialog.openFailed"
    ) -> MinkWindowDialogView {
        let shortTarget = targetName.hasSuffix(".sln")
            ? String(targetName.dropLast(4))
            : targetName
        let shortCurrent = currentWorkspaceName.hasSuffix(".sln")
            ? String(currentWorkspaceName.dropLast(4))
            : currentWorkspaceName
        let resolvedFolder = folderDescription ?? "\(shortTarget) folder"
        let resolvedStayTitle = stayActionTitle ?? "Stay in \(shortCurrent)"

        return MinkWindowDialogView(
            icon: .triangleAlert,
            iconTint: MinkPalette.warn,
            title: "Can’t open \(targetName)",
            message: (recoveryMessage ?? "The \(resolvedFolder) is unavailable.")
                + " \(currentWorkspaceName) is\nstill open with your changes intact.",
            leadingAction: MinkWindowDialogAction(
                title: resolvedStayTitle,
                role: .secondary,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).stay",
                action: onStay
            ),
            secondaryAction: MinkWindowDialogAction(
                title: locateTitle,
                role: .secondary,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).locate",
                action: onLocate
            ),
            primaryAction: MinkWindowDialogAction(
                title: "Try Again",
                role: .primary,
                accessibilityIdentifier: "\(accessibilityIdentifierPrefix).tryAgain",
                action: onTryAgain
            ),
            accessibilityIdentifierPrefix: accessibilityIdentifierPrefix
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 11) {
                MinkIcon(
                    icon,
                    size: MinkMetrics.dialogIconSize,
                    tint: iconTint.color
                )
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        title,
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    .accessibilityIdentifier("\(accessibilityIdentifierPrefix).title")

                    MinkCrispText(
                        message,
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil,
                        lineSpacing: 2.2
                    )
                    .accessibilityIdentifier("\(accessibilityIdentifierPrefix).message")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 18)
            .padding(.horizontal, 18)

            Spacer(minLength: 18)

            HStack(spacing: 0) {
                if let leadingAction {
                    MinkDialogActionButton(
                        action: leadingAction,
                        minWidth: 112,
                        defaultIdentifier: "\(accessibilityIdentifierPrefix).leading",
                        isFocused: focusedSlot == .leading
                    )
                    .focused($focusedSlot, equals: .leading)
                }

                Spacer(minLength: MinkMetrics.spacingMD)

                HStack(spacing: MinkMetrics.spacingSM) {
                    if let secondaryAction {
                        MinkDialogActionButton(
                            action: secondaryAction,
                            minWidth: 83,
                            defaultIdentifier: "\(accessibilityIdentifierPrefix).secondary",
                            isFocused: focusedSlot == .secondary
                        )
                        .focused($focusedSlot, equals: .secondary)
                    }

                    MinkDialogActionButton(
                        action: primaryAction,
                        minWidth: 108,
                        defaultIdentifier: "\(accessibilityIdentifierPrefix).primary",
                        isFocused: focusedSlot == .primary
                    )
                    .focused($focusedSlot, equals: .primary)
                }
            }
            .padding(.horizontal, 17)
            .padding(.bottom, 18)
        }
        .frame(
            minWidth: MinkMetrics.dialogReferenceSize.width,
            minHeight: MinkMetrics.dialogReferenceSize.height,
            alignment: .topLeading
        )
        .modifier(MinkWindowDialogSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("\(accessibilityIdentifierPrefix).surface")
    }
}

/// Reusable bounded workspace-opening progress panel matching Board 08
/// (`Kekj4` / `qIADN`, `368x96` reference size).
@MainActor
public struct MinkProgressPanelView: View {
    public let icon: MinkIconName
    public let iconTint: MinkColorToken
    public let title: String
    public let statusText: String
    public let completedUnits: Int
    public let totalUnits: Int
    public let cancelTitle: String
    public let onCancel: (@MainActor @Sendable () -> Void)?
    public let accessibilityIdentifierPrefix: String

    @FocusState private var isCancelFocused: Bool

    public var progressFraction: Double {
        guard totalUnits > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedUnits) / Double(totalUnits)))
    }

    public init(
        icon: MinkIconName = .folderOpen,
        iconTint: MinkColorToken = MinkPalette.link,
        title: String,
        statusText: String? = nil,
        completedUnits: Int,
        totalUnits: Int,
        cancelTitle: String = "Cancel",
        onCancel: (@MainActor @Sendable () -> Void)? = nil,
        accessibilityIdentifierPrefix: String = "progressPanel"
    ) {
        self.icon = icon
        self.iconTint = iconTint
        self.title = title
        self.completedUnits = max(0, completedUnits)
        self.totalUnits = max(0, totalUnits)
        self.statusText = statusText ?? (totalUnits > 0
            ? "Loading projects · \(max(0, completedUnits)) of \(totalUnits)"
            : "Opening…")
        self.cancelTitle = cancelTitle
        self.onCancel = onCancel
        self.accessibilityIdentifierPrefix = accessibilityIdentifierPrefix
    }

    /// Board 08 `Mink / Open progress` (`Kekj4` / `qIADN`).
    public static func openingWorkspace(
        name: String,
        completedProjects: Int,
        totalProjects: Int,
        statusText: String? = nil,
        onCancel: @escaping @MainActor @Sendable () -> Void,
        accessibilityIdentifierPrefix: String = "progressPanel.openWorkspace"
    ) -> MinkProgressPanelView {
        MinkProgressPanelView(
            icon: .folderOpen,
            iconTint: MinkPalette.link,
            title: "Opening \(name)…",
            statusText: statusText,
            completedUnits: completedProjects,
            totalUnits: totalProjects,
            cancelTitle: "Cancel",
            onCancel: onCancel,
            accessibilityIdentifierPrefix: accessibilityIdentifierPrefix
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 11) {
                MinkIcon(
                    icon,
                    size: MinkMetrics.dialogIconSize,
                    tint: iconTint.color
                )
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        title,
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: 1
                    )
                    .accessibilityIdentifier("\(accessibilityIdentifierPrefix).title")

                    MinkCrispText(
                        statusText,
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: 1
                    )
                    .accessibilityIdentifier("\(accessibilityIdentifierPrefix).status")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let onCancel {
                    MinkDialogActionButton(
                        action: MinkWindowDialogAction(
                            title: cancelTitle,
                            role: .secondary,
                            accessibilityIdentifier: "\(accessibilityIdentifierPrefix).cancel",
                            action: onCancel
                        ),
                        minWidth: 80,
                        defaultIdentifier: "\(accessibilityIdentifierPrefix).cancel",
                        isFocused: isCancelFocused
                    )
                    .focused($isCancelFocused)
                    .keyboardShortcut(.cancelAction)
                    .padding(.top, 6)
                }
            }
            .padding(.top, 18)
            .padding(.leading, 18)
            .padding(.trailing, 19)

            Spacer(minLength: 14)

            Group {
                if totalUnits == 0 {
                    ProgressView().progressViewStyle(.linear)
                } else {
                    GeometryReader { geometry in
                        let fillWidth = (geometry.size.width * progressFraction).rounded()
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: MinkMetrics.progressBarCornerRadius, style: .continuous)
                                .fill(MinkPalette.line.color)
                                .frame(width: geometry.size.width, height: MinkMetrics.progressBarHeight)

                            RoundedRectangle(cornerRadius: MinkMetrics.progressBarCornerRadius, style: .continuous)
                                .fill(MinkPalette.link.color)
                                .frame(width: fillWidth, height: MinkMetrics.progressBarHeight)
                        }
                    }
                }
            }
            .frame(height: MinkMetrics.progressBarHeight)
            .padding(.horizontal, 19)
            .padding(.bottom, 18)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(totalUnits > 0 ? "\(completedUnits) of \(totalUnits)" : statusText))
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("\(accessibilityIdentifierPrefix).progress")
        }
        .frame(
            minWidth: MinkMetrics.progressPanelReferenceSize.width,
            minHeight: MinkMetrics.progressPanelReferenceSize.height,
            alignment: .topLeading
        )
        .modifier(MinkWindowDialogSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(title). \(statusText)"))
        .accessibilityIdentifier("\(accessibilityIdentifierPrefix).surface")
    }
}

// MARK: - Shared Dialog Surface & Button

@MainActor
package struct MinkWindowDialogSurfaceModifier: ViewModifier {
    package init() {}

    package func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                    .fill(MinkPalette.dialogSurface.color)
            )
            .clipShape(
                RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                    .stroke(MinkPalette.dialogBorder.color, lineWidth: 1)
            )
            .background {
                GeometryReader { proxy in
                    MinkDialogSoftShadow(
                        shapeSize: proxy.size,
                        cornerRadius: MinkMetrics.dialogCornerRadius,
                        color: Color.black.opacity(Double(0x44) / 255.0),
                        blurRadius: 13,
                        offsetY: 8,
                        padding: 48
                    )
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
                .allowsHitTesting(false)
            }
    }
}

/// Canvas-backed blurred rounded-rectangle drop shadow matching Pencil's outer
/// shadow effect (`offset: (0, 8), blur: 26, color: #00000044`) without
/// SwiftUI `.shadow` Y-inversion under offscreen AppKit rendering.
@MainActor
private struct MinkDialogSoftShadow: View {
    let shapeSize: CGSize
    let cornerRadius: CGFloat
    let color: Color
    let blurRadius: CGFloat
    let offsetY: CGFloat
    let padding: CGFloat

    var body: some View {
        Canvas { context, _ in
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: blurRadius))
            let rect = CGRect(
                x: padding,
                y: padding + offsetY,
                width: shapeSize.width,
                height: shapeSize.height
            )
            shadowContext.fill(
                Path(roundedRect: rect, cornerRadius: cornerRadius),
                with: .color(color)
            )
        }
        .frame(
            width: shapeSize.width + padding * 2,
            height: shapeSize.height + padding * 2
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
package struct MinkDialogActionButton: View {
    let action: MinkWindowDialogAction
    let minWidth: CGFloat
    let defaultIdentifier: String
    let isFocused: Bool

    package init(action: MinkWindowDialogAction, minWidth: CGFloat, defaultIdentifier: String, isFocused: Bool) {
        self.action = action
        self.minWidth = minWidth
        self.defaultIdentifier = defaultIdentifier
        self.isFocused = isFocused
    }

    package var body: some View {
        Button {
            action.invoke()
        } label: {
            MinkCrispText(
                action.title,
                style: .control,
                color: labelColor,
                horizontalAlignment: .center
            )
            .padding(.horizontal, MinkMetrics.spacingSM)
            .frame(minWidth: minWidth, minHeight: MinkMetrics.dialogButtonHeight)
            .background(buttonBackground)
        }
        .buttonStyle(.plain)
        .disabled(!action.isEnabled)
        .opacity(action.isEnabled ? 1 : MinkInteractionState.disabled.appearance.contentOpacity)
        .minkFocusRing(
            isFocused: isFocused,
            isEnabled: action.isEnabled,
            cornerRadius: MinkMetrics.dialogButtonCornerRadius + 2
        )
        .accessibilityLabel(Text(action.title))
        .accessibilityIdentifier(action.accessibilityIdentifier ?? defaultIdentifier)
    }

    private var labelColor: Color {
        switch action.role {
        case .primary:
            return MinkPalette.onPrimary.color
        case .secondary:
            return MinkPalette.ink.color
        case .destructive:
            return MinkPalette.fail.color
        }
    }

    @ViewBuilder
    private var buttonBackground: some View {
        switch action.role {
        case .primary:
            RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                .fill(MinkPalette.dialogPrimaryButtonFill.color)
        case .secondary, .destructive:
            ZStack {
                RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                    .fill(MinkPalette.dialogBorder.color)
                RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius - 1, style: .continuous)
                    .fill(MinkPalette.dialogButtonFill.color)
                    .padding(1)
            }
        }
    }
}
