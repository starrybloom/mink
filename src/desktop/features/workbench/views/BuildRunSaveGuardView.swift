import MinkDesignSystem
import SwiftUI

/// Window-owned save guard dialog for `S3onBh` / `KJ1x7` (#94).
@MainActor
public struct BuildRunSaveGuardView: View {
    @Bindable private var buildRun: BuildRunController
    public let workspaceName: String

    public init(buildRun: BuildRunController, workspaceName: String = "") {
        self.buildRun = buildRun
        self.workspaceName = workspaceName
    }

    private var isBusy: Bool {
        switch buildRun.saveGuardState {
        case let .confirm(_, _, _, isSaving):
            return isSaving
        case let .saveFailed(_, _, _, _, _, isRetrying):
            return isRetrying
        case .none:
            return false
        }
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(MinkPalette.dialogScrim.color)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            if let state = buildRun.saveGuardState {
                switch state {
                case let .confirm(action, affectedFiles, summaryMessage, isSaving):
                    confirmDialog(
                        action: action,
                        affectedFiles: affectedFiles,
                        summaryMessage: summaryMessage,
                        isSaving: isSaving
                    )
                case let .saveFailed(
                    action,
                    failedFile,
                    cause,
                    savedFileNames,
                    remainingFiles,
                    isRetrying
                ):
                    failedDialog(
                        action: action,
                        failedFile: failedFile,
                        cause: cause,
                        savedFileNames: savedFileNames,
                        remainingFiles: remainingFiles,
                        isRetrying: isRetrying
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand {
            if !isBusy { buildRun.cancelSaveGuard() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("buildRun.saveGuard")
    }

    // MARK: - Confirm (`S3onBh`)

    private func confirmDialog(
        action: BuildRunGuardedAction,
        affectedFiles: [BuildRunAffectedFile],
        summaryMessage: String,
        isSaving: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            dialogHeader(
                icon: .filePenLine,
                iconTint: MinkPalette.link.color,
                title: "Save workspace changes before running tools?",
                subtitle: "Restore, Build and Run read files from disk. Save your latest edits first."
            )

            popoverDivider

            VStack(alignment: .leading, spacing: 8) {
                MinkCrispText(
                    "AFFECTED WORKSPACE FILES · \(affectedFiles.count)",
                    size: 10,
                    weight: .semibold,
                    color: MinkPalette.popoverTextSecondary.color,
                    lineLimit: 1
                )

                VStack(spacing: 0) {
                    ForEach(Array(affectedFiles.enumerated()), id: \.element.id) { index, file in
                        if index > 0 {
                            popoverDivider
                                .padding(.horizontal, 12)
                        }
                        affectedFileRow(file)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.popoverControlSurface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(MinkPalette.popoverSeparator.color, lineWidth: 1)
                )

                diskInputsNote(summaryMessage: summaryMessage)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 14)

            popoverDivider

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                cancelButton(isBusy: isSaving)
                primaryButton(
                    title: "Save Affected & Continue",
                    identifier: "buildRun.saveGuard.confirm",
                    width: 178,
                    isBusy: isSaving
                ) {
                    Task { await buildRun.confirmSaveAffectedAndContinue() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
        .frame(width: 460)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.confirmDialog")
        .help("Save workspace changes before \(action.title)")
    }

    private func affectedFileRow(_ file: BuildRunAffectedFile) -> some View {
        HStack(spacing: 8) {
            MinkIcon(
                .fileCode,
                size: 14,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.link.color
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    file.displayName,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.popoverTextPrimary.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    file.relativeDetail,
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
            }
            Spacer(minLength: 8)
            Circle()
                .fill(MinkPalette.link.color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.file.\(file.displayName)")
    }

    private func diskInputsNote(summaryMessage: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            MinkIcon(
                .info,
                size: 14,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.link.color
            )
            .padding(.top, 2)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                MinkCrispText(
                    summaryMessage,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.popoverTextPrimary.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    "Untitled and out-of-workspace files stay untouched and are not listed.",
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.inputs")
    }

    // MARK: - Save Failed (`KJ1x7`)

    private func failedDialog(
        action: BuildRunGuardedAction,
        failedFile: BuildRunAffectedFile,
        cause: String,
        savedFileNames: [String],
        remainingFiles: [BuildRunAffectedFile],
        isRetrying: Bool
    ) -> some View {
        let savedLine: String
        if !savedFileNames.isEmpty {
            savedLine = "\(savedFileNames.joined(separator: ", ")) saved; \(failedFile.displayName) remains unsaved."
        } else {
            savedLine = "\(failedFile.displayName) remains unsaved."
        }

        return VStack(alignment: .leading, spacing: 0) {
            dialogHeader(
                icon: .circleX,
                iconTint: MinkPalette.fail.color,
                title: "Couldn’t save \(failedFile.displayName)",
                subtitle: failedFile.relativeDetail
            )

            popoverDivider

            VStack(alignment: .leading, spacing: 14) {
                failedFileBox(failedFile: failedFile, cause: cause)

                VStack(alignment: .leading, spacing: 4) {
                    MinkCrispText(
                        "\(failedFile.displayName) could not be saved: \(cause)",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.popoverTextPrimary.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        "Resolve the disk error or permission issue, then retry saving.",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.popoverTextSecondary.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }

                popoverDivider

                preventedNoticeBox(
                    action: action,
                    savedLine: savedLine
                )
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 16)

            popoverDivider

            HStack(spacing: 12) {
                Spacer(minLength: 0)
                cancelButton(isBusy: isRetrying)
                primaryButton(
                    title: "Retry Save",
                    identifier: "buildRun.saveGuard.retry",
                    width: 132,
                    isBusy: isRetrying
                ) {
                    Task { await buildRun.retryFailedSaves() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
        .frame(width: 460)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.failed")
        .help("Retry saving \(remainingFiles.first?.displayName ?? failedFile.displayName)")
    }

    private func failedFileBox(failedFile: BuildRunAffectedFile, cause: String) -> some View {
        HStack(spacing: 8) {
            MinkIcon(
                .fileCode,
                size: 16,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.fail.color
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                MinkCrispText(
                    failedFile.displayName,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.popoverTextPrimary.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    cause,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.fail.color,
                    lineLimit: nil
                )
            }
            Spacer(minLength: 8)
            MinkCrispText(
                "Not saved",
                size: 11,
                weight: .regular,
                color: MinkPalette.fail.color,
                lineLimit: 1
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 52)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.popoverControlSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.popoverSeparator.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.failedFile")
    }

    private func preventedNoticeBox(action: BuildRunGuardedAction, savedLine: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            MinkIcon(
                .shieldAlert,
                size: 16,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.fail.color
            )
            .padding(.top, 2)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                MinkCrispText(
                    "Tool launch was prevented",
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.popoverTextPrimary.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    "\(action.title) did not start and no disk inputs were read.",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    savedLine,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.preventedNotice")
    }

    // MARK: - Shared chrome

    private var popoverDivider: some View {
        Rectangle()
            .fill(MinkPalette.popoverSeparator.color)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func dialogHeader(
        icon: MinkIconName,
        iconTint: Color,
        title: String,
        subtitle: String
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            MinkIcon(
                icon,
                size: 18,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: iconTint
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                MinkCrispText(
                    title,
                    size: 15,
                    weight: .semibold,
                    color: MinkPalette.popoverTextPrimary.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    subtitle,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                buildRun.cancelSaveGuard()
            } label: {
                MinkIcon(
                    .x,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.popoverTextSecondary.color
                )
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("buildRun.saveGuard.close")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
        .padding(.vertical, 6)
    }

    private func cancelButton(isBusy: Bool) -> some View {
        Button {
            buildRun.cancelSaveGuard()
        } label: {
            MinkCrispText(
                "Cancel",
                size: 12,
                weight: .medium,
                color: MinkPalette.popoverTextPrimary.color,
                lineLimit: 1,
                accessibilityHidden: true
            )
            .frame(width: 72, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.popoverControlSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel("Cancel")
        .accessibilityIdentifier("buildRun.saveGuard.cancel")
    }

    private func primaryButton(
        title: String,
        identifier: String,
        width: CGFloat,
        isBusy: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(MinkPalette.onPrimary.color)
                        .accessibilityHidden(true)
                }
                MinkCrispText(
                    title,
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.onPrimary.color,
                    horizontalAlignment: .center,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .frame(width: width, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.checkpointAccent.color)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}
