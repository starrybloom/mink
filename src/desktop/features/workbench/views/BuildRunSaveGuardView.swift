import MinkDesignSystem
import SwiftUI

/// Window-owned save guard dialog for `S3onBh` / `KJ1x7` (#94).
@MainActor
public struct BuildRunSaveGuardView: View {
    /// Exact Pencil primary button fill (`#296CC6`) for both appearances.
    static let primaryFill = Color(red: 0x29 / 255.0, green: 0x6C / 255.0, blue: 0xC6 / 255.0)

    @Bindable private var buildRun: BuildRunController
    public let workspaceName: String

    public init(buildRun: BuildRunController, workspaceName: String = "") {
        self.buildRun = buildRun
        self.workspaceName = workspaceName
    }

    private var resolvedWorkspaceName: String {
        let trimmed = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let component = URL(fileURLWithPath: buildRun.workspacePath).lastPathComponent
        return component.isEmpty ? "workspace" : component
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

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                MinkCrispText(
                    "AFFECTED WORKSPACE FILES · \(affectedFiles.count)",
                    size: 10,
                    weight: .regular,
                    family: .monospaced,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                .padding(.top, 6)

                VStack(spacing: 8) {
                    ForEach(affectedFiles) { file in
                        affectedFileRow(file)
                    }
                }

                diskInputsNote(summaryMessage: summaryMessage)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)

            HStack(spacing: 16) {
                Spacer(minLength: 0)
                Button {
                    buildRun.cancelSaveGuard()
                } label: {
                    MinkCrispText(
                        "Cancel",
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isSaving)
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier("buildRun.saveGuard.cancel")

                primaryButton(
                    title: "Save Affected & Continue",
                    identifier: "buildRun.saveGuard.confirm",
                    width: 156,
                    isBusy: isSaving
                ) {
                    Task { await buildRun.confirmSaveAffectedAndContinue() }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
        }
        .frame(width: 520)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.confirmDialog")
        .help("Save workspace changes before \(action.title)")
    }

    private func affectedFileRow(_ file: BuildRunAffectedFile) -> some View {
        HStack(spacing: 9) {
            MinkIcon(
                .fileCode,
                size: 15,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.link.color
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    file.displayName,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    file.relativeDetail,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
            }
            Spacer(minLength: 8)
            Circle()
                .fill(MinkPalette.ink.color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.bar.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.file.\(file.displayName)")
    }

    private func diskInputsNote(summaryMessage: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            MinkIcon(
                .info,
                size: 15,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.link.color
            )
            .padding(.top, 4)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                MinkCrispText(
                    summaryMessage,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    "Open untitled files and files outside \(resolvedWorkspaceName) stay untouched and are not listed.",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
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

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                failedFileBox(failedFile: failedFile, cause: cause)

                VStack(alignment: .leading, spacing: 4) {
                    MinkCrispText(
                        "\(failedFile.displayName) could not be saved: \(cause)",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        "Resolve the disk error or permission issue, then retry saving.",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }

                preventedNoticeBox(
                    action: action,
                    savedLine: savedLine
                )
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 14)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)

            HStack(spacing: 16) {
                Spacer(minLength: 0)
                Button {
                    buildRun.cancelSaveGuard()
                } label: {
                    MinkCrispText(
                        "Cancel",
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRetrying)
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier("buildRun.saveGuard.cancel")

                primaryButton(
                    title: "Retry Save",
                    identifier: "buildRun.saveGuard.retry",
                    width: 142,
                    isBusy: isRetrying
                ) {
                    Task { await buildRun.retryFailedSaves() }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
        }
        .frame(width: 520)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, x: 0, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.failed")
        .help("Retry saving \(remainingFiles.first?.displayName ?? failedFile.displayName)")
    }

    private func failedFileBox(failedFile: BuildRunAffectedFile, cause: String) -> some View {
        HStack(spacing: 10) {
            MinkIcon(
                .circleX,
                size: 16,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.fail.color
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                MinkCrispText(
                    failedFile.displayName,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.ink.color,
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
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.failedFile")
    }

    private func preventedNoticeBox(action: BuildRunGuardedAction, savedLine: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            MinkIcon(
                .triangleAlert,
                size: 17,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.fail.color
            )
            .padding(.top, 1)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                MinkCrispText(
                    "Tool launch was prevented",
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    "\(action.title) did not start and no disk inputs were read.",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    savedLine,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.bar.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.saveGuard.preventedNotice")
    }

    // MARK: - Shared chrome

    private func dialogHeader(
        icon: MinkIconName,
        iconTint: Color,
        title: String,
        subtitle: String
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            MinkIcon(
                icon,
                size: 20,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: iconTint
            )
            .padding(.top, 2)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                MinkCrispText(
                    title,
                    size: 15,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    subtitle,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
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
                    size: 15,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("buildRun.saveGuard.close")
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 12)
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
                    weight: .medium,
                    color: MinkPalette.onPrimary.color,
                    horizontalAlignment: .center,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Self.primaryFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}
