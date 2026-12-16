import SwiftUI

/// Feedback states defined on Board 05 (`Mink / Feedback / {Empty, Loading, Recoverable error}`).
public enum MinkFeedbackKind: String, CaseIterable, Sendable, Hashable {
    case empty
    case loading
    case recoverableError

    public var defaultIcon: MinkIconName {
        switch self {
        case .empty:
            return .history
        case .loading:
            return .loaderCircle
        case .recoverableError:
            return .triangleAlert
        }
    }

    public var defaultIconTint: MinkColorToken {
        switch self {
        case .empty:
            return MinkPalette.sub
        case .loading:
            return MinkPalette.link
        case .recoverableError:
            return MinkPalette.warn
        }
    }

    public var defaultTitle: String {
        switch self {
        case .empty:
            return "No recent projects"
        case .loading:
            return "Loading recent projects…"
        case .recoverableError:
            return "Can’t load recent projects"
        }
    }

    public var defaultMessage: String {
        switch self {
        case .empty:
            return "Open a project to see it here."
        case .loading:
            return "Reading your workspace history."
        case .recoverableError:
            return "You can still open a project directly."
        }
    }

    public var defaultPrimaryActionTitle: String? {
        switch self {
        case .empty:
            return "Open Project…"
        case .loading:
            return nil
        case .recoverableError:
            return "Try Again"
        }
    }
}

/// Reusable `398x216` feedback panel matching Board 05 (`Q8n0az`, `u3iLW`, `yV7dd`
/// Light & Dark) and Domain 11 Home history states.
@MainActor
public struct MinkFeedbackTemplateView: View {
    public let kind: MinkFeedbackKind
    public let title: String
    public let message: String
    public let icon: MinkIconName
    public let iconTint: MinkColorToken
    public let surfaceBackground: MinkColorToken
    public let primaryActionTitle: String?
    public let onPrimaryAction: (@MainActor () -> Void)?
    public let secondaryActionTitle: String?
    public let onSecondaryAction: (@MainActor () -> Void)?
    public let progressFraction: Double?
    public let accessibilityIdentifierPrefix: String

    @FocusState private var focusedButton: FocusedButton?

    private enum FocusedButton: Hashable {
        case primary
        case secondary
    }

    public init(
        kind: MinkFeedbackKind,
        title: String? = nil,
        message: String? = nil,
        icon: MinkIconName? = nil,
        iconTint: MinkColorToken? = nil,
        surfaceBackground: MinkColorToken = MinkPalette.console,
        primaryActionTitle: String? = nil,
        onPrimaryAction: (@MainActor () -> Void)? = nil,
        secondaryActionTitle: String? = nil,
        onSecondaryAction: (@MainActor () -> Void)? = nil,
        progressFraction: Double? = nil,
        accessibilityIdentifierPrefix: String = "feedback"
    ) {
        self.kind = kind
        self.title = title ?? kind.defaultTitle
        self.message = message ?? kind.defaultMessage
        self.icon = icon ?? kind.defaultIcon
        self.iconTint = iconTint ?? kind.defaultIconTint
        self.surfaceBackground = surfaceBackground
        if let primaryActionTitle {
            self.primaryActionTitle = primaryActionTitle
        } else if onPrimaryAction != nil || kind != .loading {
            self.primaryActionTitle = kind.defaultPrimaryActionTitle
        } else {
            self.primaryActionTitle = nil
        }
        self.onPrimaryAction = onPrimaryAction
        self.secondaryActionTitle = secondaryActionTitle
        self.onSecondaryAction = onSecondaryAction
        self.progressFraction = progressFraction
        self.accessibilityIdentifierPrefix = accessibilityIdentifierPrefix
    }

    public var body: some View {
        VStack(spacing: 0) {
            MinkIcon(
                icon,
                size: MinkMetrics.feedbackIconSize,
                tint: iconTint.color
            )
            .padding(.top, 31)

            MinkCrispText(
                title,
                style: .panelTitle,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center,
                lineLimit: nil
            )
            .frame(maxWidth: .infinity)
            .padding(.horizontal, MinkMetrics.spacingLG)
            .padding(.top, 19)
            .accessibilityIdentifier("\(accessibilityIdentifierPrefix).title")

            MinkCrispText(
                message,
                style: .body,
                color: MinkPalette.sub.color,
                horizontalAlignment: .center,
                lineLimit: nil
            )
            .frame(maxWidth: .infinity)
            .padding(.horizontal, MinkMetrics.spacingLG)
            .padding(.top, 10)
            .accessibilityIdentifier("\(accessibilityIdentifierPrefix).message")

            footerContent
                .padding(.top, kind == .loading ? 34 : 25)

            Spacer(minLength: MinkMetrics.spacingLG)
        }
        .frame(
            minWidth: MinkMetrics.feedbackCardSize.width,
            minHeight: MinkMetrics.feedbackCardSize.height,
            alignment: .top
        )
        .background(
            RoundedRectangle(cornerRadius: MinkMetrics.feedbackCardCornerRadius, style: .continuous)
                .fill(surfaceBackground.color)
        )
        .clipShape(
            RoundedRectangle(cornerRadius: MinkMetrics.feedbackCardCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(title). \(message)"))
        .accessibilityIdentifier("\(accessibilityIdentifierPrefix).card")
    }

    @ViewBuilder
    private var footerContent: some View {
        if kind == .loading {
            progressBar
        } else if primaryActionTitle != nil || secondaryActionTitle != nil {
            HStack(spacing: MinkMetrics.spacingSM) {
                if let secondaryTitle = secondaryActionTitle {
                    Button {
                        onSecondaryAction?()
                    } label: {
                        MinkCrispText(
                            secondaryTitle,
                            style: .control,
                            color: MinkPalette.ink.color,
                            horizontalAlignment: .center
                        )
                        .padding(.horizontal, MinkMetrics.spacingMD)
                        .frame(
                            minWidth: 108,
                            minHeight: MinkMetrics.feedbackButtonHeight
                        )
                        .background(
                            ZStack {
                                RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                                    .fill(MinkPalette.dialogBorder.color)
                                RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius - 1, style: .continuous)
                                    .fill(MinkPalette.dialogButtonFill.color)
                                    .padding(1)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    .focused($focusedButton, equals: .secondary)
                    .minkFocusRing(
                        isFocused: focusedButton == .secondary,
                        isEnabled: onSecondaryAction != nil,
                        cornerRadius: MinkMetrics.dialogButtonCornerRadius + 2
                    )
                    .disabled(onSecondaryAction == nil)
                    .opacity(onSecondaryAction == nil ? MinkInteractionState.disabled.appearance.contentOpacity : 1)
                    .accessibilityLabel(Text(secondaryTitle))
                    .accessibilityIdentifier("\(accessibilityIdentifierPrefix).secondaryAction")
                }

                if let primaryTitle = primaryActionTitle {
                    Button {
                        onPrimaryAction?()
                    } label: {
                        MinkCrispText(
                            primaryTitle,
                            style: .control,
                            color: MinkPalette.onPrimary.color,
                            horizontalAlignment: .center
                        )
                        .padding(.horizontal, MinkMetrics.spacingMD)
                        .frame(
                            minWidth: MinkMetrics.feedbackButtonWidth,
                            minHeight: MinkMetrics.feedbackButtonHeight
                        )
                        .background(
                            RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                                .fill(MinkPalette.dialogPrimaryButtonFill.color)
                        )
                    }
                    .buttonStyle(.plain)
                    .focused($focusedButton, equals: .primary)
                    .minkFocusRing(
                        isFocused: focusedButton == .primary,
                        isEnabled: onPrimaryAction != nil,
                        cornerRadius: MinkMetrics.dialogButtonCornerRadius + 2
                    )
                    .disabled(onPrimaryAction == nil)
                    .opacity(onPrimaryAction == nil ? MinkInteractionState.disabled.appearance.contentOpacity : 1)
                    .accessibilityLabel(Text(primaryTitle))
                    .accessibilityIdentifier("\(accessibilityIdentifierPrefix).primaryAction")
                }
            }
        }
    }

    private var progressBar: some View {
        let trackWidth = MinkMetrics.feedbackProgressTrackWidth
        let indicatorWidth: CGFloat
        let indicatorOffset: CGFloat
        let valueLabel: String

        if let fraction = progressFraction {
            let clamped = min(1.0, max(0.0, fraction))
            indicatorWidth = (trackWidth * clamped).rounded()
            indicatorOffset = 0
            valueLabel = "\(Int((clamped * 100).rounded()))%"
        } else {
            // Board 05 indeterminate segment: x=165 inside track starting at x=109 -> offset 56, width 58.
            indicatorWidth = MinkMetrics.feedbackProgressIndicatorWidth
            indicatorOffset = 56
            valueLabel = "In progress"
        }

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: MinkMetrics.progressBarCornerRadius, style: .continuous)
                .fill(MinkPalette.line.color)
                .frame(width: trackWidth, height: MinkMetrics.progressBarHeight)

            RoundedRectangle(cornerRadius: MinkMetrics.progressBarCornerRadius, style: .continuous)
                .fill(MinkPalette.link.color)
                .frame(width: indicatorWidth, height: MinkMetrics.progressBarHeight)
                .offset(x: indicatorOffset)
        }
        .frame(width: trackWidth, height: MinkMetrics.progressBarHeight, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(valueLabel))
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("\(accessibilityIdentifierPrefix).progress")
    }
}
