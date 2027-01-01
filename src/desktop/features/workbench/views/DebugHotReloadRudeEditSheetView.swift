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
        let batch = HotReloadBatchPresentation(result, session: controller.activeSession)
        let fallbackSubtitle = result.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Some code changes cannot be applied while debugging and require a rebuild."
            : result.summary
        let subtitleText = batch?.subtitle ?? fallbackSubtitle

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
                    Text(batch?.title ?? "Rebuild and Apply Changes")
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

            if let batch {
                Text(batch.headline)
                    .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                    .foregroundStyle(batch.tint)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("debug.hotReload.batchHeadline")
                if !batch.modules.isEmpty {
                    moduleList(batch.modules)
                }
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
            } else if batch?.modules.isEmpty != false, let errorMessage = result.errorMessage,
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

            if let batch {
                Text(batch.guidance)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Source edits are preserved on disk")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            } else {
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
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)

                Button {
                    controller.continueEditingAfterRudeEdit()
                } label: {
                    Text(batch?.continueLabel ?? "Continue Editing")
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
                .accessibilityLabel(batch?.continueLabel ?? "Continue Editing")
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
        .accessibilityLabel(batch?.title ?? "Rebuild and Apply Changes")
        .accessibilityIdentifier("debug.hotReload.rudeEditSheet")
    }

    private func moduleList(_ lines: [String]) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(MinkPalette.console.color)
                        )
                }
            }
        }
        // A scroll view takes all the height offered; the rows set it up to the cap.
        .frame(height: min(CGFloat(lines.count) * 42, 180))
        .accessibilityIdentifier("debug.hotReload.moduleList")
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

/// Wording for a multi-module batch that failed validation or stopped partway (#837).
struct HotReloadBatchPresentation {
    let title: String
    let subtitle: String
    let headline: String
    let modules: [String]
    let guidance: String
    let continueLabel: String
    let tint: Color

    @MainActor
    init?(_ result: HotReloadApplyResult, session: DebugSessionSnapshot?) {
        let detail: String
        switch result.outcome {
        case .rejected where !result.modules.isEmpty:
            title = "No code changes were applied"
            detail = "Validation failed before apply"
            guidance = "Fix the listed edits and try again, or rebuild and restart. The running process is unchanged."
            continueLabel = "Continue Editing"
            tint = MinkPalette.warn.color
        case .partiallyApplied:
            title = "Hot Reload stopped after a partial update"
            detail = "Restart required"
            guidance = "Changes cannot be rolled back. Rebuild and restart before applying more changes."
            continueLabel = "Keep Editing (Hot Reload Off)"
            tint = MinkPalette.fail.color
        case .uncertain:
            title = "Hot Reload outcome is uncertain"
            detail = "Restart required"
            guidance = "Do not retry this batch. Changes cannot be rolled back; rebuild and restart."
            continueLabel = "Keep Editing (Hot Reload Off)"
            tint = MinkPalette.fail.color
        default:
            return nil
        }
        var process: [String] = []
        if let session {
            process.append(session.processName)
            if let pid = session.pid { process.append("PID \(pid)") }
        }
        subtitle = (process + [detail]).joined(separator: " · ")
        let batch = result.batchId == 0 ? "" : "Batch B\(result.batchId) · "
        switch result.outcome {
        case .partiallyApplied:
            headline = batch + "Some changes reached this process. Further Hot Reload is disabled."
        case .uncertain:
            headline = batch + "An update may have reached this process. Further Hot Reload is disabled."
        default:
            headline = batch + "0 module updates applied. All source edits are preserved."
        }
        let isValidation = result.outcome == .rejected
        modules = result.modules.map { module in
            let reason = module.reason ?? ""
            let state = switch module.status {
            case .acknowledged: "Acknowledged: update confirmed."
            case .failed: isValidation ? reason : "Failed: \(reason)"
            case .unknown: "Unknown: \(reason)"
            case .unattempted: "Unattempted: batch stopped."
            }
            return "\(module.assemblyName) — \(state)"
        }
    }
}

/// Explains why a save while paused applied nothing (#836, `EQBp0`/`pjjyE`).
@MainActor
struct DebugHotReloadPausedNoticeView: View {
    let controller: DebugController

    private static let title = "Hot Reload requires a running app"
    private static let message =
        "Code changes cannot be applied while paused. Continue debugging, then choose Apply Code Changes."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(Self.title)
                    .font(MinkTypography.font(size: 15.5, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Dismiss", systemImage: "xmark") {
                    controller.dismissPausedHotReloadNotice()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(MinkPalette.sub.color)
                .accessibilityIdentifier("debug.hotReload.pausedNotice.dismiss")
            }
            Text(Self.message)
                .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            Text("Changes saved. On-save updates are not applied or queued while paused; your source edits and current stop are preserved.")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 480, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                .fill(MinkPalette.dialogSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 22, x: 0, y: 10)
        .onAppear { AccessibilityNotification.Announcement("\(Self.title). \(Self.message)").post() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.hotReload.pausedNotice")
    }
}
