import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Window-owned recovery review sheet matching the Pencil `DqopT` / `FkrTf`
/// surface tokens, extended with the recovered text beside the current disk
/// version and the original location (`#25`).
@MainActor
public struct RecoveryReviewOverlay: View {
    @State private var reviewedID: String?
    public let item: RecoveryReviewItem
    public let onRestore: @MainActor @Sendable () -> Void
    public let onDismiss: @MainActor @Sendable () -> Void
    public let onDiscard: @MainActor @Sendable () -> Void

    public init(
        item: RecoveryReviewItem,
        onRestore: @escaping @MainActor @Sendable () -> Void,
        onDismiss: @escaping @MainActor @Sendable () -> Void,
        onDiscard: @escaping @MainActor @Sendable () -> Void
    ) {
        self.item = item
        self.onRestore = onRestore
        self.onDismiss = onDismiss
        self.onDiscard = onDiscard
    }

    public var body: some View {
        ZStack {
            WorkbenchTransitionDialogHost.windowScrimColor
                .ignoresSafeArea()
                .accessibilityHidden(true)

            if reviewedID != item.id, let editedAt = item.draft.editedAt {
                MinkWindowDialogView.recoverEdits(
                    documentName: item.fileName,
                    timestamp: editedAt.formatted(date: .omitted, time: .shortened),
                    onDiscard: onDiscard,
                    onNotNow: onDismiss,
                    onReviewCopy: { reviewedID = item.id }
                )
                .frame(width: MinkMetrics.dialogReferenceSize.width)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                RecoveryReviewDialogView(
                    item: item,
                    onRestore: onRestore,
                    onDismiss: onDismiss,
                    onDiscard: onDiscard
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand {
            onDismiss()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("recoveryReview.host")
    }
}

/// Reusable window-owned recovery review surface without the scrim.
@MainActor
public struct RecoveryReviewDialogView: View {
    public let item: RecoveryReviewItem
    public let onRestore: @MainActor @Sendable () -> Void
    public let onDismiss: @MainActor @Sendable () -> Void
    public let onDiscard: @MainActor @Sendable () -> Void

    @FocusState private var focusedSlot: FocusSlot?

    private enum FocusSlot: Hashable {
        case discard
        case notNow
        case restore
    }

    public init(
        item: RecoveryReviewItem,
        onRestore: @escaping @MainActor @Sendable () -> Void,
        onDismiss: @escaping @MainActor @Sendable () -> Void,
        onDiscard: @escaping @MainActor @Sendable () -> Void
    ) {
        self.item = item
        self.onRestore = onRestore
        self.onDismiss = onDismiss
        self.onDiscard = onDiscard
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.top, 18)
                .padding(.horizontal, 18)
                .padding(.bottom, 14)

            locationRow
                .padding(.horizontal, 18)
                .padding(.bottom, 12)

            comparisonPanes
                .padding(.horizontal, 18)
                .padding(.bottom, 16)

            buttons
                .padding(.horizontal, 17)
                .padding(.bottom, 18)
        }
        .frame(width: 600, alignment: .topLeading)
        .modifier(MinkWindowDialogSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(headerTitle))
        .accessibilityIdentifier("recoveryReview.surface")
    }

    private var headerTitle: String {
        "Recover edits to “\(item.fileName)”?"
    }

    private var headerMessage: String {
        if item.isOriginalMissing {
            return "The original file is missing. Restore opens the recovered text as an untitled tab."
        }
        if item.isOriginalUnreadable {
            return "The original file could not be read. Restore opens the recovered text as an untitled tab."
        }
        if item.diskState == .untitled {
            return "Mink found unsaved edits to an untitled document. Restore resumes editing without writing to disk."
        }
        return "Mink found unsaved edits. Compare them with the current file before restoring."
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 11) {
            MinkIcon(
                .history,
                size: MinkMetrics.dialogIconSize,
                tint: MinkPalette.link.color
            )
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 6) {
                MinkCrispText(
                    headerTitle,
                    size: 15,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                .accessibilityIdentifier("recoveryReview.title")

                MinkCrispText(
                    headerMessage,
                    size: 13,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil,
                    lineSpacing: 2.2
                )
                .accessibilityIdentifier("recoveryReview.message")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var locationRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            MinkCrispText(
                "Original location",
                size: 11,
                weight: .semibold,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                lineLimit: 1
            )
            MinkCrispText(
                item.originalLocationText,
                font: .monospacedSystemFont(ofSize: 12, weight: .regular),
                color: MinkPalette.ink.color,
                horizontalAlignment: .leading,
                lineLimit: 2,
                truncationMode: .middle
            )
            .accessibilityIdentifier("recoveryReview.location")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var comparisonPanes: some View {
        HStack(alignment: .top, spacing: 10) {
            pane(
                title: "Recovered edits",
                text: item.recoveredText,
                statusText: nil,
                identifier: "recoveryReview.recoveredText"
            )

            diskPane
        }
    }

    @ViewBuilder
    private var diskPane: some View {
        switch item.diskState {
        case let .available(file):
            pane(
                title: item.diskDiffersFromRecovered
                    ? "Current file on disk (changed)"
                    : "Current file on disk",
                text: file.text,
                statusText: nil,
                identifier: "recoveryReview.diskText"
            )
        case .missing:
            pane(
                title: "Current file on disk",
                text: nil,
                statusText: "The original file is missing from this location.",
                identifier: "recoveryReview.diskText"
            )
        case .unreadable:
            pane(
                title: "Current file on disk",
                text: nil,
                statusText: "The original file could not be read.",
                identifier: "recoveryReview.diskText"
            )
        case .untitled:
            pane(
                title: "Original file",
                text: nil,
                statusText: "No saved file yet. Restoring opens an untitled tab.",
                identifier: "recoveryReview.diskText"
            )
        }
    }

    private func pane(
        title: String,
        text: String?,
        statusText: String?,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            MinkCrispText(
                title,
                size: 12,
                weight: .semibold,
                color: MinkPalette.ink.color,
                horizontalAlignment: .leading,
                lineLimit: 1
            )

            Group {
                if let text {
                    ScrollView(.vertical) {
                        Text(text)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(MinkPalette.code.color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(8)
                    }
                    .accessibilityIdentifier(identifier)
                    .accessibilityLabel(Text(title))
                    .accessibilityValue(Text(text))
                } else if let statusText {
                    Text(statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(MinkPalette.sub.color)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(8)
                        .accessibilityIdentifier(identifier)
                        .accessibilityLabel(Text(title))
                        .accessibilityValue(Text(statusText))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 172, maxHeight: 172, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(lightHex: "#FFFFFF", darkHex: "#24272E"))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(MinkPalette.dialogBorder.color.opacity(0.7), lineWidth: 1)
            )
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            dialogButton(
                title: "Discard Edits",
                role: .destructive,
                identifier: "recoveryReview.discard",
                minWidth: 112,
                slot: .discard,
                action: onDiscard
            )

            Spacer(minLength: MinkMetrics.spacingMD)

            HStack(spacing: MinkMetrics.spacingSM) {
                dialogButton(
                    title: "Not Now",
                    role: .secondary,
                    identifier: "recoveryReview.notNow",
                    minWidth: 83,
                    slot: .notNow,
                    action: onDismiss
                )
                dialogButton(
                    title: item.restoreActionTitle,
                    role: .primary,
                    identifier: "recoveryReview.restore",
                    minWidth: 108,
                    slot: .restore,
                    action: onRestore
                )
            }
        }
    }

    private func dialogButton(
        title: String,
        role: MinkDialogButtonRole,
        identifier: String,
        minWidth: CGFloat,
        slot: FocusSlot,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> some View {
        MinkDialogActionButton(
            action: MinkWindowDialogAction(title: title, role: role, action: action),
            minWidth: minWidth,
            defaultIdentifier: identifier,
            isFocused: focusedSlot == slot
        )
        .focused($focusedSlot, equals: slot)
    }
}
