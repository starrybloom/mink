import MinkDesignSystem
import SwiftUI

/// Modal overlay host for NuGet confirmation, progress, failure, and #94 save
/// guard sheets (`YYf1G`, `n3w5h`, `dfdo3`, `bWEoW`, `oZuQr`, `TjtoM` Dark & Light).
@MainActor
public struct NuGetSheetsView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?

    public init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
    }

    private var workspaceConfigPath: String? {
        controller.sourcesReport?.configFiles.first(where: { $0.scope == .workspace })?.path
            ?? controller.sourcesReport?.configFiles.first?.path
    }

    private func isSourceAuthFailure(summary: String, detail: String) -> Bool {
        let combined = "\(summary) \(detail)".lowercased()
        return combined.contains("nu1301")
            || combined.contains("401")
            || combined.contains("403")
            || combined.contains("authenticated")
    }

    private func scrollableFailureDetail(_ text: String) -> some View {
        ScrollView(.vertical) {
            Text(text)
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.sub.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        .frame(minHeight: 56, maxHeight: 170)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }

    public var hasActiveSheet: Bool {
        controller.saveGuardState != nil
            || controller.pendingInstallConfirmation != nil
            || controller.activeInstallProgress != nil
            || controller.installFailure != nil
            || controller.pendingUpdateConfirmation != nil
            || controller.pendingBatchUpdateConfirmation != nil
            || controller.activeUpdateOperation != nil
            || controller.updateFailure != nil
            || controller.pendingRemoveConfirmation != nil
            || controller.activeRemoveOperation != nil
            || controller.removeFailure != nil
    }

    public var body: some View {
        if hasActiveSheet {
            ZStack {
                Rectangle()
                    .fill(MinkPalette.dialogScrim.color)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)

                activeSheetContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onExitCommand {
                handleEscapeKey()
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("nuget.sheets.overlay")
        }
    }

    @ViewBuilder
    private var activeSheetContent: some View {
        if let guardState = controller.saveGuardState {
            saveGuardSheet(guardState)
        } else if let confirm = controller.pendingInstallConfirmation {
            installConfirmSheet(confirm)
        } else if let progress = controller.activeInstallProgress {
            installProgressSheet(progress)
        } else if let failure = controller.installFailure {
            installFailedSheet(failure)
        } else if let preview = controller.pendingUpdateConfirmation {
            updateConfirmSheet(preview)
        } else if let batch = controller.pendingBatchUpdateConfirmation {
            batchUpdateConfirmSheet(batch)
        } else if let progress = controller.activeUpdateOperation {
            updateProgressSheet(progress)
        } else if let failure = controller.updateFailure {
            updateFailedSheet(failure)
        } else if let confirm = controller.pendingRemoveConfirmation {
            removeConfirmSheet(confirm)
        } else if let progress = controller.activeRemoveOperation {
            removeProgressSheet(progress)
        } else if let failure = controller.removeFailure {
            removeFailedSheet(failure)
        }
    }

    private func handleEscapeKey() {
        if let guardState = controller.saveGuardState {
            let busy: Bool
            switch guardState {
            case let .confirm(_, _, _, isSaving): busy = isSaving
            case let .saveFailed(_, _, _, _, _, isRetrying): busy = isRetrying
            }
            if !busy { controller.cancelSaveGuard() }
        } else if controller.pendingInstallConfirmation != nil {
            controller.cancelInstallConfirmation()
        } else if controller.installFailure != nil {
            controller.dismissInstallFailure()
        } else if controller.pendingUpdateConfirmation != nil {
            controller.cancelUpdateConfirmation()
        } else if controller.pendingBatchUpdateConfirmation != nil {
            controller.cancelBatchUpdateConfirmation()
        } else if controller.updateFailure != nil {
            controller.dismissUpdateFailure()
        } else if controller.pendingRemoveConfirmation != nil {
            controller.cancelRemoveConfirmation()
        } else if controller.removeFailure != nil {
            controller.dismissRemoveFailure()
        }
    }

    // MARK: - #103 Install confirmation (`YYf1G` / `nCMmZ`, 388pt)

    private func installConfirmSheet(_ confirm: NuGetInstallConfirmation) -> some View {
        let scopeSentence = confirm.isCentrallyManaged
            ? "From \(confirm.sourceKey) into \(confirm.destinationProjectFileName). Adds a direct PackageReference. Central version management is enabled."
            : "From \(confirm.sourceKey) into \(confirm.destinationProjectFileName). Adds a direct PackageReference."

        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 11) {
                MinkIcon(
                    .package,
                    size: 20,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.link.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        "Install \(confirm.packageID) \(confirm.version)?",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        scopeSentence,
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                NuGetActionButton(
                    title: "Cancel",
                    role: .secondary,
                    identifier: "nuget.sheet.installConfirm.cancel"
                ) {
                    controller.cancelInstallConfirmation()
                }
                NuGetActionButton(
                    title: "Install",
                    role: .primary,
                    identifier: "nuget.sheet.installConfirm.confirm"
                ) {
                    controller.confirmInstall()
                }
            }
        }
        .padding(18)
        .frame(width: 388, alignment: .topLeading)
        .modifier(NuGetSheetSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sheet.installConfirm")
    }

    // MARK: - #103 Install progress (`n3w5h` / `fgPh0`, 520pt)

    private func installProgressSheet(_ progress: NuGetInstallProgress) -> some View {
        let projectFileName = (progress.destinationProjectPath as NSString).lastPathComponent
        return progressSheet(
            identifier: "nuget.sheet.installProgress",
            title: "Installing \(progress.packageID) \(progress.version)…",
            subtitle: "\(progress.destinationProjectName) · from \(progress.sourceKey)",
            summaryTitle: "\(progress.packageID) \(progress.version)",
            summaryDetail: "Direct PackageReference → \(projectFileName)",
            readStep: progress.readStep,
            writeStep: progress.writeStep,
            writeLabel: "Write PackageReference to \(projectFileName)",
            restoreStep: progress.restoreStep,
            unverifiedNote: "Not yet installed. Prior verified state stays until restore outcome is confirmed."
        )
    }

    // MARK: - #103 Install failed (`dfdo3` / `Y19Is`, 432pt)

    private func installFailedSheet(_ failure: NuGetInstallFailure) -> some View {
        let retainedNote: String
        if let prior = failure.priorVerifiedVersion, !prior.isEmpty {
            retainedNote = "Installed stays at \(prior); \(failure.version) is not verified."
        } else {
            retainedNote = "Prior verified state stays unchanged; \(failure.version) is not verified."
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(
                    .circleX,
                    size: 18,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.fail.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Install failed",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        "\(failure.packageID) \(failure.version) → \(failure.destinationProjectName)",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 8) {
                MinkCrispText(
                    failure.summary,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                if !failure.detail.isEmpty {
                    scrollableFailureDetail(failure.detail)
                }
                MinkCrispText(
                    retainedNote,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.warn.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }

            HStack(spacing: 8) {
                if isSourceAuthFailure(summary: failure.summary, detail: failure.detail),
                   let configPath = workspaceConfigPath,
                   let onOpenFile {
                    NuGetActionButton(
                        title: "Open NuGet.config",
                        icon: .fileCode,
                        role: .secondary,
                        identifier: "nuget.sheet.installFailed.openConfig"
                    ) {
                        controller.dismissInstallFailure()
                        onOpenFile(configPath)
                    }
                }
                Spacer(minLength: 0)
                NuGetActionButton(
                    title: "Close",
                    role: .secondary,
                    identifier: "nuget.sheet.installFailed.close"
                ) {
                    controller.dismissInstallFailure()
                }
                NuGetActionButton(
                    title: "Retry Install",
                    role: .primary,
                    identifier: "nuget.sheet.installFailed.retry"
                ) {
                    controller.dismissInstallFailure()
                    if controller.selectedSourceKey != failure.sourceKey {
                        controller.selectedSourceKey = failure.sourceKey
                    }
                    controller.requestInstall(
                        packageID: failure.packageID,
                        version: failure.version,
                        destinationProjectPath: failure.destinationProjectPath
                    )
                }
            }
        }
        .padding(18)
        .frame(width: 480, alignment: .topLeading)
        .modifier(NuGetSheetSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sheet.installFailed")
    }

    // MARK: - #105 Update confirmation (`bWEoW` / `RcYBI`, 440pt)

    private func updateConfirmSheet(_ preview: NuGetUpdatePreview) -> some View {
        let affectedText = formatProjectList(preview.affectedProjectNames.isEmpty
            ? [preview.projectName]
            : preview.affectedProjectNames)
        let scopeTitle = preview.isSharedCentral
            ? "Shared \(preview.declarationFileName) version"
            : "Direct \(preview.declarationFileName) reference"
        let linePrefix = preview.declarationLine.map { "Line \($0) changes " } ?? "Changes "
        let scopeDetail = preview.isSharedCentral
            ? "\(linePrefix)\(preview.currentVersion) → \(preview.targetVersion) for \(affectedText). A direct .csproj edit would affect \(preview.projectName) only."
            : "\(linePrefix)\(preview.currentVersion) → \(preview.targetVersion) in \(preview.declarationFileName) for \(preview.projectName) only."
        let affectedNote = preview.isSharedCentral
            ? "Affects \(affectedText)"
            : "Affects \(preview.projectName) only"

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(
                    .circleArrowUp,
                    size: 18,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.link.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Update \(preview.packageID) to \(preview.targetVersion)?",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        "\(preview.projectName) · \(preview.currentVersion) → \(preview.targetVersion) · from \(preview.sourceKey)",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 6) {
                MinkCrispText(
                    scopeTitle,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    scopeDetail,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    affectedNote,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.link.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                NuGetActionButton(
                    title: "Cancel",
                    role: .secondary,
                    identifier: "nuget.sheet.updateConfirm.cancel"
                ) {
                    controller.cancelUpdateConfirmation()
                }
                NuGetActionButton(
                    title: "Update Package",
                    role: .primary,
                    identifier: "nuget.sheet.updateConfirm.confirm"
                ) {
                    controller.confirmUpdate()
                }
            }
        }
        .padding(18)
        .frame(width: 440, alignment: .topLeading)
        .modifier(NuGetSheetSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sheet.updateConfirm")
    }

    private func batchUpdateConfirmSheet(_ batch: NuGetBatchUpdatePreview) -> some View {
        let count = batch.items.count
        let affectedText = formatProjectList(batch.affectedProjectNames)
        let filesSummary = batch.declarationFileNames.joined(separator: ", ")

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(
                    .circleArrowUp,
                    size: 18,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.link.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Update \(count) packages?",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        "\(affectedText) · \(filesSummary)",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(batch.items.enumerated()), id: \.offset) { index, item in
                        if index > 0 {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        }
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                MinkCrispText(
                                    item.packageID,
                                    size: 12.5,
                                    weight: .semibold,
                                    color: MinkPalette.ink.color,
                                    lineLimit: 1
                                )
                                MinkCrispText(
                                    item.isSharedCentral
                                        ? "\(item.declarationFileName) · shared central"
                                        : "\(item.projectName) · \(item.declarationFileName)",
                                    size: 11,
                                    weight: .regular,
                                    color: MinkPalette.sub.color,
                                    lineLimit: 1
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            MinkCrispText(
                                "\(item.currentVersion) → \(item.targetVersion)",
                                size: 12,
                                weight: .semibold,
                                color: MinkPalette.link.color,
                                lineLimit: 1
                            )
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                    }
                }
            }
            .frame(minHeight: 72, maxHeight: 210)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )

            if batch.hasSharedCentralEdits {
                MinkCrispText(
                    "Shared central versions affect \(affectedText).",
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.link.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                NuGetActionButton(
                    title: "Cancel",
                    role: .secondary,
                    identifier: "nuget.sheet.batchUpdateConfirm.cancel"
                ) {
                    controller.cancelBatchUpdateConfirmation()
                }
                NuGetActionButton(
                    title: "Update \(count) Packages",
                    role: .primary,
                    identifier: "nuget.sheet.batchUpdateConfirm.confirm"
                ) {
                    controller.confirmBatchUpdate()
                }
            }
        }
        .padding(18)
        .frame(width: 480, alignment: .topLeading)
        .modifier(NuGetSheetSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sheet.batchUpdateConfirm")
    }

    private func updateProgressSheet(_ progress: NuGetUpdateProgress) -> some View {
        progressSheet(
            identifier: "nuget.sheet.updateProgress",
            title: "Updating \(progress.packageID) to \(progress.targetVersion)…",
            subtitle: "\(progress.projectName) · \(progress.currentVersion) → \(progress.targetVersion) · from \(progress.sourceKey)",
            summaryTitle: "\(progress.packageID) \(progress.targetVersion)",
            summaryDetail: "Update declaration in \(progress.declarationFileName)",
            readStep: progress.readStep,
            writeStep: progress.writeStep,
            writeLabel: "Write version \(progress.targetVersion) to \(progress.declarationFileName)",
            restoreStep: progress.restoreStep,
            unverifiedNote: "Not yet verified. \(progress.currentVersion) stays visible until restore succeeds."
        )
    }

    // MARK: - #105 Update failed & refresh recovery (`oZuQr` / `WevS0`, 452pt)

    private func updateFailedSheet(_ failure: NuGetUpdateFailure) -> some View {
        let modifiedPrefix = failure.fileModified
            ? "\(failure.declarationFileName) was modified before restore failed. "
            : ""

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(
                    .triangleAlert,
                    size: 18,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.fail.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Update failed",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        "\(failure.packageID) \(failure.currentVersion) → \(failure.targetVersion) · \(failure.projectName)",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 8) {
                MinkCrispText(
                    failure.summary,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                scrollableFailureDetail("\(modifiedPrefix)\(failure.detail)")
                MinkCrispText(
                    "\(failure.currentVersion) stays visible; \(failure.targetVersion) is unverified until Refresh.",
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.warn.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }

            HStack(spacing: 8) {
                if isSourceAuthFailure(summary: failure.summary, detail: failure.detail),
                   let configPath = workspaceConfigPath,
                   let onOpenFile {
                    NuGetActionButton(
                        title: "Open NuGet.config",
                        icon: .fileCode,
                        role: .secondary,
                        identifier: "nuget.sheet.updateFailed.openConfig"
                    ) {
                        controller.dismissUpdateFailure()
                        onOpenFile(configPath)
                    }
                }
                Spacer(minLength: 0)
                NuGetActionButton(
                    title: "Close",
                    role: .secondary,
                    identifier: "nuget.sheet.updateFailed.close"
                ) {
                    controller.dismissUpdateFailure()
                }
                NuGetActionButton(
                    title: "Refresh Resolved State",
                    icon: .refreshCw,
                    role: .primary,
                    identifier: "nuget.sheet.updateFailed.refresh"
                ) {
                    controller.refreshResolvedStateAfterFailure()
                }
            }
        }
        .padding(18)
        .frame(width: 500, alignment: .topLeading)
        .modifier(NuGetSheetSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sheet.updateFailed")
    }

    // MARK: - #106 Remove confirmation (`TjtoM` / `jqUrK`, 388pt)

    private func removeConfirmSheet(_ confirm: NuGetRemoveConfirmation) -> some View {
        let versionPart = confirm.declaredVersion.map { "\($0) " } ?? ""
        let scopePart = confirm.otherProjectsUnaffected
            ? "Other projects are not affected."
            : "Central version declarations for other projects remain untouched."

        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 11) {
                MinkIcon(
                    .trash2,
                    size: 19,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.fail.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        "Remove \(confirm.packageID) from \(confirm.projectName)?",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        "Direct reference \(versionPart)in \(confirm.declarationFileName). \(scopePart)",
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                NuGetActionButton(
                    title: "Cancel",
                    role: .secondary,
                    identifier: "nuget.sheet.removeConfirm.cancel"
                ) {
                    controller.cancelRemoveConfirmation()
                }
                NuGetActionButton(
                    title: "Remove",
                    role: .destructive,
                    identifier: "nuget.sheet.removeConfirm.confirm"
                ) {
                    controller.confirmRemove()
                }
            }
        }
        .padding(18)
        .frame(width: 388, alignment: .topLeading)
        .modifier(NuGetSheetSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sheet.removeConfirm")
    }

    private func removeProgressSheet(_ progress: NuGetRemoveProgress) -> some View {
        progressSheet(
            identifier: "nuget.sheet.removeProgress",
            title: "Removing \(progress.packageID)…",
            subtitle: "\(progress.projectName) · \(progress.declarationFileName)",
            summaryTitle: progress.packageID,
            summaryDetail: "Remove direct PackageReference from \(progress.declarationFileName)",
            readStep: progress.readStep,
            writeStep: progress.writeStep,
            writeLabel: "Remove PackageReference from \(progress.declarationFileName)",
            restoreStep: progress.restoreStep,
            unverifiedNote: "Verifying resolved dependency graph after removal."
        )
    }

    private func removeFailedSheet(_ failure: NuGetRemoveFailure) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(
                    .circleX,
                    size: 18,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.fail.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Remove failed",
                        size: 15,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        "\(failure.packageID) · \(failure.projectName)",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                MinkCrispText(
                    failure.summary,
                    size: 13,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    failure.detail,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                NuGetActionButton(
                    title: "Close",
                    role: .primary,
                    identifier: "nuget.sheet.removeFailed.close"
                ) {
                    controller.dismissRemoveFailure()
                }
            }
        }
        .padding(18)
        .frame(width: 432, alignment: .topLeading)
        .modifier(NuGetSheetSurfaceModifier())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sheet.removeFailed")
    }

    // MARK: - #94 Save guard sheet

    @ViewBuilder
    private func saveGuardSheet(_ state: NuGetSaveGuardState) -> some View {
        switch state {
        case let .confirm(action, affectedFiles, summaryMessage, isSaving):
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    MinkIcon(
                        .filePenLine,
                        size: 18,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        MinkCrispText(
                            "Save workspace changes before \(action.title.lowercased())?",
                            size: 15,
                            weight: .semibold,
                            color: MinkPalette.popoverTextPrimary.color,
                            horizontalAlignment: .leading,
                            lineLimit: nil
                        )
                        MinkCrispText(
                            "Package operations read project files from disk. Save your latest edits first.",
                            size: 11,
                            weight: .regular,
                            color: MinkPalette.popoverTextSecondary.color,
                            horizontalAlignment: .leading,
                            lineLimit: nil
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.popoverSeparator)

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
                                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.popoverSeparator)
                                    .padding(.horizontal, 12)
                            }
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
                                        lineLimit: 1
                                    )
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 38)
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

                    MinkCrispText(
                        summaryMessage,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.popoverTextPrimary.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
                .padding(16)

                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.popoverSeparator)

                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    NuGetActionButton(
                        title: "Cancel",
                        role: .secondary,
                        identifier: "nuget.sheet.saveGuard.cancel",
                        isEnabled: !isSaving
                    ) {
                        controller.cancelSaveGuard()
                    }
                    NuGetActionButton(
                        title: "Save Affected & Continue",
                        role: .primary,
                        identifier: "nuget.sheet.saveGuard.confirm",
                        isEnabled: !isSaving
                    ) {
                        Task { await controller.confirmSaveAffectedAndContinue() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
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
            .accessibilityIdentifier("nuget.sheet.saveGuard")

        case let .saveFailed(action, failedFile, cause, savedFileNames, _, isRetrying):
            let savedLine = savedFileNames.isEmpty
                ? "\(failedFile.displayName) remains unsaved."
                : "\(savedFileNames.joined(separator: ", ")) saved; \(failedFile.displayName) remains unsaved."

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    MinkIcon(
                        .circleX,
                        size: 18,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.fail.color
                    )
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        MinkCrispText(
                            "Couldn’t save \(failedFile.displayName)",
                            size: 15,
                            weight: .semibold,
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
                }

                MinkCrispText(
                    "\(action.title) was prevented and no package files were modified. \(savedLine)",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.popoverTextSecondary.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )

                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    NuGetActionButton(
                        title: "Cancel",
                        role: .secondary,
                        identifier: "nuget.sheet.saveGuard.cancel",
                        isEnabled: !isRetrying
                    ) {
                        controller.cancelSaveGuard()
                    }
                    NuGetActionButton(
                        title: "Retry Save",
                        role: .primary,
                        identifier: "nuget.sheet.saveGuard.retry",
                        isEnabled: !isRetrying
                    ) {
                        Task { await controller.retryFailedSaves() }
                    }
                }
            }
            .padding(18)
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
            .accessibilityIdentifier("nuget.sheet.saveGuard")
        }
    }

    // MARK: - Shared progress sheet template

    private func progressSheet(
        identifier: String,
        title: String,
        subtitle: String,
        summaryTitle: String,
        summaryDetail: String,
        readStep: NuGetOperationStepStatus,
        writeStep: NuGetOperationStepStatus,
        writeLabel: String,
        restoreStep: NuGetOperationStepStatus,
        unverifiedNote: String
    ) -> some View {
        let completedSteps = [readStep, writeStep, restoreStep].filter { $0 == .done }.count
        let progressFraction = max(0.15, Double(completedSteps) / 3.0)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        title,
                        size: 16,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        subtitle,
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    MinkCrispText(
                        summaryTitle,
                        size: 13,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        summaryDetail,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                Spacer(minLength: 8)
                NuGetBadge(text: "In progress", tone: .info)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.console.color)
            )

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(MinkPalette.controlFace.color)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(MinkPalette.link.color)
                        .frame(width: proxy.size.width * progressFraction)
                }
            }
            .frame(height: 6)

            VStack(alignment: .leading, spacing: 8) {
                stepRow(label: "Read project and central versions", status: readStep)
                stepRow(label: writeLabel, status: writeStep)
                stepRow(label: "Run restore and verify outcome", status: restoreStep)
            }

            HStack(spacing: 8) {
                MinkIcon(
                    .info,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.warn.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    unverifiedNote,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(NuGetTone.warning.background)
            )
        }
        .padding(20)
        .frame(width: 520, alignment: .topLeading)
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
        .accessibilityIdentifier(identifier)
    }

    private func stepRow(label: String, status: NuGetOperationStepStatus) -> some View {
        let icon: MinkIconName
        let color: Color
        let statusText: String
        switch status {
        case .done:
            icon = .circleCheck
            color = MinkPalette.pass.color
            statusText = "Done"
        case .inProgress:
            icon = .loaderCircle
            color = MinkPalette.link.color
            statusText = "In progress"
        case .pending:
            icon = .circle
            color = MinkPalette.sub.color
            statusText = "Pending"
        case .failed:
            icon = .circleX
            color = MinkPalette.fail.color
            statusText = "Failed"
        }

        return HStack(spacing: 10) {
            MinkIcon(
                icon,
                size: 14,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: color
            )
            .accessibilityHidden(true)

            MinkCrispText(
                label,
                size: 12,
                weight: .regular,
                color: status == .pending ? MinkPalette.sub.color : MinkPalette.ink.color,
                lineLimit: 1
            )
            Spacer(minLength: 8)
            MinkCrispText(
                statusText,
                size: 11,
                weight: .semibold,
                color: color,
                lineLimit: 1
            )
        }
    }

    private func formatProjectList(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default:
            return names.dropLast().joined(separator: ", ") + ", and " + (names.last ?? "")
        }
    }
}

private struct NuGetSheetSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(MinkPalette.dialogSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.28), radius: 24, x: 0, y: 8)
    }
}
