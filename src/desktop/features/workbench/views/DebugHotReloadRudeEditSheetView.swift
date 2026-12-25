import Foundation
import MinkDesignSystem
import SwiftUI

/// Modal prompt shown when Hot Reload encounters rude edits or changes that
/// require rebuilding and restarting the debug session (#259, matching Pencil
/// `K0rVjv`/`bGihi`).
@MainActor
public struct DebugHotReloadRudeEditSheetView: View {
    @Bindable private var controller: DebugController
    public let onOpenFile: ((String, UInt32?) -> Void)?

    public init(
        controller: DebugController,
        onOpenFile: ((String, UInt32?) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
    }

    public var body: some View {
        if let result = controller.pendingRudeEditResult {
            ZStack {
                Rectangle()
                    .fill(MinkPalette.dialogScrim.color)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)

                sheetCard(result)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onExitCommand {
                controller.continueEditingAfterRudeEdit()
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("debug.hotReload.rudeEditOverlay")
        }
    }

    private func sheetCard(_ result: HotReloadApplyResult) -> some View {
        let subtitleText = result.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Some code changes cannot be applied while debugging and require a rebuild."
            : result.summary

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 11) {
                MinkIcon(
                    .localFireDepartment,
                    size: 20,
                    appliesBakedRotation: false,
                    tint: MinkPalette.hotReload.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Rebuild and Apply Changes")
                        .font(MinkTypography.font(size: 15.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("debug.hotReload.title")

                    Text(subtitleText)
                        .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !result.rudeEdits.isEmpty {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(result.rudeEdits.enumerated()), id: \.offset) { index, edit in
                            if index > 0 {
                                Rectangle()
                                    .fill(MinkPalette.line.color)
                                    .frame(height: 1)
                                    .accessibilityHidden(true)
                            }
                            rudeEditRow(edit, index: index)
                        }
                    }
                }
                .frame(minHeight: 72, maxHeight: 220)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.console.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )
                .accessibilityIdentifier("debug.hotReload.rudeEditsList")
            } else if let errorMessage = result.errorMessage,
                      !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    MinkIcon(.triangleAlert, size: 15, appliesBakedRotation: false, tint: MinkPalette.fail.color)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(errorMessage)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.console.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(MinkPalette.fail.color.opacity(0.35), lineWidth: 1)
                )
                .accessibilityIdentifier("debug.hotReload.errorReason")
            }

            HStack(alignment: .top, spacing: 8) {
                MinkIcon(.info, size: 14, appliesBakedRotation: false, tint: MinkPalette.link.color)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text("Your source edits remain intact in the editor. Choose Rebuild and Restart to apply them, or Continue Editing to keep working.")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.link.color.opacity(0.08))
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("debug.hotReload.editsIntactNotice")

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button {
                    controller.continueEditingAfterRudeEdit()
                } label: {
                    Text("Continue Editing")
                        .font(MinkTypography.font(size: 12.5, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 14)
                        .frame(height: MinkMetrics.dialogButtonHeight)
                        .background(
                            RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                                .fill(MinkPalette.dialogButtonFill.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                                .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Continue Editing")
                .accessibilityIdentifier("debug.hotReload.continueEditing")

                Button {
                    controller.rebuildAndRestartAfterRudeEdit()
                } label: {
                    HStack(spacing: 5) {
                        MinkIcon(.rotateCcw, size: 12, appliesBakedRotation: false, tint: MinkPalette.onPrimary.color)
                            .accessibilityHidden(true)
                        Text("Rebuild and Restart")
                            .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                            .foregroundStyle(MinkPalette.onPrimary.color)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: MinkMetrics.dialogButtonHeight)
                    .background(
                        RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                            .fill(MinkPalette.dialogPrimaryButtonFill.color)
                    )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Rebuild and Restart")
                .accessibilityIdentifier("debug.hotReload.rebuildAndRestart")
            }
        }
        .padding(18)
        .frame(width: 520, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                .fill(MinkPalette.dialogSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 22, x: 0, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rebuild and Apply Changes")
        .accessibilityIdentifier("debug.hotReload.rudeEditSheet")
    }

    private func rudeEditRow(_ edit: HotReloadRudeEdit, index: Int) -> some View {
        let locationText = formattedLocation(filePath: edit.filePath, line: edit.line)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if !edit.code.isEmpty {
                    Text(edit.code)
                        .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .monospaced))
                        .foregroundStyle(MinkPalette.hotReload.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(MinkPalette.hotReload.color.opacity(0.16))
                        )
                }

                if let locationText {
                    if let path = edit.filePath, let onOpenFile {
                        Button {
                            onOpenFile(path, edit.line)
                        } label: {
                            Text(locationText)
                                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                                .foregroundStyle(MinkPalette.link.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(locationText)
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                            .foregroundStyle(MinkPalette.sub.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }

            Text(edit.message)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(edit.code)\(locationText.map { " at \($0)" } ?? ""): \(edit.message)"
        )
        .accessibilityIdentifier("debug.hotReload.rudeEdit.\(index)")
    }

    private func formattedLocation(filePath: String?, line: UInt32?) -> String? {
        guard let filePath, !filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let fileName = (filePath as NSString).lastPathComponent
        if let line {
            return "\(fileName):\(String(line))"
        }
        return fileName
    }
}
