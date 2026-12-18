import MinkDesignSystem
import SwiftUI

/// Full-window scrim plus the 400x196 Clear Recent History confirmation
/// dialog.
@MainActor
struct HomeClearHistoryDialogOverlay: View {
    let windowSize: CGSize
    let highlightedAction: HomeViewModel.ClearHistoryAction
    let onCancel: () -> Void
    let onClearAll: () -> Void
    @State private var hoveredButton: ButtonKind?

    init(
        windowSize: CGSize,
        highlightedAction: HomeViewModel.ClearHistoryAction = .cancel,
        onCancel: @escaping () -> Void,
        onClearAll: @escaping () -> Void
    ) {
        self.windowSize = windowSize
        self.highlightedAction = highlightedAction
        self.onCancel = onCancel
        self.onClearAll = onClearAll
    }

    private enum ButtonKind {
        case cancel
        case clearAll
    }

    static let dialogSize = CGSize(width: 400, height: 196)

    var body: some View {
        let dialog = Self.dialogSize
        let dialogX = floor((windowSize.width - dialog.width) / 2)
        let dialogY = floor((windowSize.height - dialog.height) / 2)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.dialogScrim.color)
                .frame(width: windowSize.width, height: windowSize.height)
                .accessibilityHidden(true)

            dialogView
                .frame(width: dialog.width, height: dialog.height, alignment: .topLeading)
                .background(
                    HomeSoftShadow(
                        shapeSize: dialog,
                        cornerRadius: 14,
                        color: HomeColors.clearHistoryShadow.color,
                        blurRadius: 13,
                        offsetY: 10,
                        padding: 60
                    )
                )
                .homePlaced(x: dialogX, y: dialogY, width: dialog.width, height: dialog.height)
                .zIndex(1)
        }
        .frame(width: windowSize.width, height: windowSize.height, alignment: .topLeading)
    }

    private var dialogView: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14, style: .circular)
                .fill(MinkPalette.popoverSurface.color)
            RoundedRectangle(cornerRadius: 14, style: .circular)
                .stroke(MinkPalette.popoverBorder.color, lineWidth: 1)

            MinkCrispText(
                "Clear all recent locations?",
                size: 17,
                weight: .semibold,
                color: MinkPalette.popoverTextPrimary.color
            )
            .homePlaced(x: 24, y: 24, width: 352, height: 24, alignment: .leading)

            MinkCrispText(
                "This removes pinned and recent locations from Home.\nYour files and open workspaces won’t change.",
                style: .body,
                color: MinkPalette.popoverTextSecondary.color,
                lineLimit: 2,
                lineSpacing: 4
            )
            .homePlaced(x: 24, y: 61, width: 352, height: 40, alignment: .leading)

            cancelButton
            clearAllButton
        }
        .frame(width: Self.dialogSize.width, height: Self.dialogSize.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.clearHistory.dialog")
    }

    private var cancelButton: some View {
        let isHovered = hoveredButton == .cancel
        return Button(action: onCancel) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 7, style: .circular)
                    .fill(MinkPalette.dialogDestructiveButtonFill.color)
                MinkCrispText(
                    "Cancel",
                    style: .control,
                    color: MinkPalette.popoverTextPrimary.color,
                    horizontalAlignment: .center,
                    accessibilityHidden: true
                )
                .homePlaced(x: 0, y: 8, width: 94, height: 16, alignment: .center)
            }
            .frame(width: 94, height: 32, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .circular))
        }
        .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 7, isPrimary: false, isHovered: isHovered))
        .onHover { hovering in
            hoveredButton = hovering ? .cancel : (hoveredButton == .cancel ? nil : hoveredButton)
        }
        .overlay(alignment: .topLeading) {
            if highlightedAction == .cancel {
                HomeOuterFocusRing(cornerRadius: 7, color: HomeColors.focusRing.color)
                    .homePlaced(x: -2, y: -2, width: 98, height: 36)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(Text("Cancel"))
        .accessibilityIdentifier("home.clearHistory.cancel")
        .homePlaced(x: 180, y: 140, width: 94, height: 32)
    }

    private var clearAllButton: some View {
        let isHovered = hoveredButton == .clearAll
        return Button(action: onClearAll) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 7, style: .circular)
                    .fill(MinkPalette.dialogDestructiveButtonFill.color)
                MinkCrispText(
                    "Clear All",
                    style: .control,
                    color: MinkPalette.dialogDestructiveText.color,
                    horizontalAlignment: .center,
                    accessibilityHidden: true
                )
                .homePlaced(x: 0, y: 8, width: 94, height: 16, alignment: .center)
            }
            .frame(width: 94, height: 32, alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .circular))
        }
        .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 7, isPrimary: false, isHovered: isHovered))
        .onHover { hovering in
            hoveredButton = hovering ? .clearAll : (hoveredButton == .clearAll ? nil : hoveredButton)
        }
        .overlay(alignment: .topLeading) {
            if highlightedAction == .clearAll {
                HomeOuterFocusRing(cornerRadius: 7, color: HomeColors.focusRing.color)
                    .homePlaced(x: -2, y: -2, width: 98, height: 36)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(Text("Clear All"))
        .accessibilityIdentifier("home.clearHistory.clearAll")
        .homePlaced(x: 282, y: 140, width: 94, height: 32)
    }
}
