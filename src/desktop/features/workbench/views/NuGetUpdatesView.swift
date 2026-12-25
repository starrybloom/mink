import MinkDesignSystem
import SwiftUI

/// #104 Visual Studio-style Updates view:
/// clean left-list / right-details split separating `UPDATES AVAILABLE`,
/// `UP TO DATE`, and strictly separate `UNKNOWN` items, with a compact amber
/// incomplete-check strip whenever one or more feeds failed.
@MainActor
public struct NuGetUpdatesView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?

    @State private var selectedItemID: String?
    @State private var selectedVersionByItemID: [String: String] = [:]
    @State private var selectedSolutionProjectPath: String?

    public init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
    }

    private var projectLabel: String {
        controller.selectedProject?.name ?? "All Projects"
    }

    private var workspaceConfigPath: String? {
        controller.sourcesReport?.configFiles.first(where: { $0.scope == .workspace })?.path
            ?? controller.sourcesReport?.configFiles.first?.path
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.isCheckingUpdates {
                checkingStateView
            } else if let report = controller.updateCheckReport {
                if report.isIncomplete {
                    incompleteBanner(report)
                }
                reportSplitView(report)
            } else {
                idleStateView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates")
    }

    // MARK: - Idle & Checking States

    private var idleStateView: some View {
        NuGetEmptyCenterState(
            icon: .circleArrowUp,
            tone: .info,
            title: "Check for available updates",
            subtitle: "Compares installed packages against enabled feeds without modifying project files.",
            identifier: "nuget.updates.idle"
        ) {
            NuGetActionButton(
                title: "Check for Updates",
                icon: .refreshCw,
                role: .primary,
                identifier: "nuget.updates.idle.check"
            ) {
                controller.checkForUpdates()
            }
        }
    }

    private var checkingStateView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                    .accessibilityHidden(true)
                MinkCrispText(
                    "Checking feeds for \(projectLabel)…",
                    size: 14,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .center,
                    lineLimit: 1
                )
                .accessibilityIdentifier("nuget.updates.checking")
                MinkCrispText(
                    "Comparing installed packages against enabled feeds without modifying project files.",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .center,
                    lineLimit: nil
                )
                .frame(maxWidth: 420)
            }
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Compact Incomplete Banner

    private func incompleteBanner(_ report: NuGetUpdateCheckReport) -> some View {
        let failedNames = report.failedFeeds.map(\.sourceKey).joined(separator: ", ")
        let detail = report.failedFeeds.map { failure in
            if failure.sanitizedURL.isEmpty || failure.message.contains(failure.sanitizedURL) {
                return "\(failure.sourceKey): \(failure.message) (credentials stripped)"
            }
            return "\(failure.sourceKey): \(failure.message) · \(failure.sanitizedURL) (credentials stripped)"
        }.joined(separator: "  |  ")

        return NuGetBanner(
            icon: .triangleAlert,
            tone: .warning,
            title: "Check incomplete — \(failedNames) failed",
            detail: detail,
            identifier: "nuget.updates.incompleteBanner",
            trailing: {
                HStack(spacing: 6) {
                    ForEach(report.failedFeeds) { failure in
                        NuGetActionButton(
                            title: report.failedFeeds.count == 1
                                ? "Recheck failed feed"
                                : "Recheck \(failure.sourceKey)",
                            icon: .refreshCw,
                            role: .secondary,
                            identifier: "nuget.updates.recheckFailedFeed.\(failure.sourceKey)",
                            compact: true
                        ) {
                            controller.recheckFailedFeed(sourceKey: failure.sourceKey)
                        }
                    }
                    NuGetActionButton(
                        title: "Open NuGet.config",
                        icon: .fileCode,
                        role: .secondary,
                        identifier: "nuget.updates.openConfig",
                        compact: true
                    ) {
                        if let path = workspaceConfigPath {
                            onOpenFile?(path)
                        } else {
                            controller.selectedSection = .sources
                        }
                    }
                }
            }
        )
    }

    // MARK: - 2-Column Visual Studio Updates Split

    private func reportSplitView(_ report: NuGetUpdateCheckReport) -> some View {
        let available = filterItems(report.updateAvailableItems)
        let upToDate = filterItems(report.upToDateItems)
        let unknown = filterItems(report.unknownItems)
        let orderedAll = available + upToDate + unknown
        let activeItem = selectedItem(in: orderedAll)

        return Group {
            if orderedAll.isEmpty {
                NuGetEmptyCenterState(
                    icon: .circleCheck,
                    tone: .success,
                    title: controller.filterQuery.isEmpty ? "No packages to check" : "No matching packages",
                    subtitle: controller.filterQuery.isEmpty
                        ? "No direct package references were found in \(projectLabel)."
                        : "No update entry matched “\(controller.filterQuery)”.",
                    identifier: "nuget.updates.empty"
                )
            } else {
                NuGetSplitPane {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if !available.isEmpty {
                                listSectionHeader(
                                    "UPDATES AVAILABLE (\(available.count))",
                                    color: MinkPalette.link.color,
                                    identifier: "nuget.updates.section.available"
                                )
                                ForEach(available) { item in
                                    updateListRow(item, isSelected: activeItem?.id == item.id)
                                }
                            }

                            if !upToDate.isEmpty {
                                listSectionHeader(
                                    "UP TO DATE (\(upToDate.count))",
                                    color: MinkPalette.pass.color,
                                    identifier: "nuget.updates.section.upToDate"
                                )
                                ForEach(upToDate) { item in
                                    updateListRow(item, isSelected: activeItem?.id == item.id)
                                }
                            }

                            if !unknown.isEmpty {
                                listSectionHeader(
                                    "UNKNOWN (\(unknown.count))",
                                    color: MinkPalette.warn.color,
                                    identifier: "nuget.updates.unknownSection"
                                )
                                ForEach(unknown) { item in
                                    updateListRow(item, isSelected: activeItem?.id == item.id)
                                }
                            }
                        }
                    }
                } right: {
                    if let item = activeItem {
                        updateDetailPane(item, report: report)
                    } else {
                        Color.clear
                    }
                }
            }
        }
    }

    private func listSectionHeader(_ title: String, color: Color, identifier: String) -> some View {
        MinkCrispText(
            title,
            size: 10.5,
            weight: .semibold,
            color: color,
            lineLimit: 1
        )
        .padding(.horizontal, 12)
        .frame(height: 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func updateListRow(_ item: NuGetPackageUpdateItem, isSelected: Bool) -> some View {
        let isUnknown = item.status == .unknown
        let rowID = isUnknown
            ? "nuget.updates.unknownRow.\(item.packageID)"
            : "nuget.updates.row.\(item.packageID)"
        let subtitle: String = {
            var parts: [String] = []
            if controller.selectedProject == nil && !item.projectName.isEmpty {
                parts.append(item.projectName)
            }
            switch item.status {
            case .updateAvailable:
                if let installed = item.installedVersion, let latest = item.latestVersion {
                    parts.append("\(installed) → \(latest)")
                }
            case .upToDate:
                parts.append("Up to date")
            case .unknown:
                parts.append(item.statusDetail.isEmpty ? "Unknown · feed failed" : item.statusDetail)
            }
            return parts.joined(separator: " · ")
        }()

        return NuGetSelectablePackageRow(
            isSelected: isSelected,
            accessibilityLabel: "\(item.packageID), \(subtitle)",
            identifier: rowID
        ) {
            selectedItemID = item.id
        } content: {
            HStack(spacing: 10) {
                NuGetPackageIcon(size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        MinkCrispText(
                            item.packageID,
                            size: 13,
                            weight: .semibold,
                            color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                            lineLimit: 1,
                            truncationMode: .tail,
                            accessibilityHidden: true
                        )
                        if item.isPrerelease {
                            NuGetBadge(text: "Prerelease", tone: .warning)
                        }
                    }

                    MinkCrispText(
                        subtitle,
                        size: 11,
                        weight: .regular,
                        color: isUnknown
                            ? MinkPalette.warn.color
                            : (isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color),
                        lineLimit: 1,
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                trailingStatusGlyph(item)
            }
        }
    }

    @ViewBuilder
    private func trailingStatusGlyph(_ item: NuGetPackageUpdateItem) -> some View {
        switch item.status {
        case .updateAvailable:
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 2) {
                    MinkIcon(
                        .arrowUp,
                        size: 10.5,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                    MinkCrispText(
                        item.latestVersion ?? "—",
                        size: 12,
                        weight: .semibold,
                        color: MinkPalette.link.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
                if let installed = item.installedVersion {
                    MinkCrispText(
                        installed,
                        size: 10.5,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
            }

        case .upToDate:
            HStack(spacing: 3) {
                MinkIcon(
                    .check,
                    size: 10.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.pass.color
                )
                MinkCrispText(
                    item.installedVersion ?? "—",
                    size: 11.5,
                    weight: .medium,
                    color: MinkPalette.pass.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }

        case .unknown:
            HStack(spacing: 3) {
                MinkIcon(
                    .triangleAlert,
                    size: 11,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.warn.color
                )
                MinkCrispText(
                    "Unknown",
                    size: 11.5,
                    weight: .semibold,
                    color: MinkPalette.warn.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
        }
    }

    // MARK: - Right Detail & Action Pane

    private func updateDetailPane(_ item: NuGetPackageUpdateItem, report: NuGetUpdateCheckReport) -> some View {
        let versions = mergedVersions(for: item)
        let selectedVersion = selectedVersionByItemID[item.id]
            ?? item.latestVersion
            ?? item.installedVersion
            ?? ""
        let sourceKey = item.sourceKey ?? controller.selectedSourceKey ?? "nuget.org"
        let cached = controller.cachedMetadata(forPackageID: item.packageID)

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(alignment: .center, spacing: 12) {
                    NuGetPackageIcon(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            MinkCrispText(
                                item.packageID,
                                size: 18,
                                weight: .semibold,
                                color: MinkPalette.ink.color,
                                lineLimit: 1,
                                truncationMode: .tail
                            )
                            statusBadge(for: item.status)
                            if let src = item.sourceKey, !src.isEmpty {
                                NuGetBadge(text: src, tone: .neutral)
                            }
                        }
                        if let authors = item.authors, !authors.isEmpty {
                            MinkCrispText(
                                "by \(authors)",
                                size: 12,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                        }
                    }
                    Spacer(minLength: 0)
                }

                // Action Panel
                if item.status == .unknown {
                    unknownActionPanel(item, report: report)
                } else if controller.selectedProject == nil {
                    solutionUpdateActionPanel(
                        item: item,
                        versions: versions,
                        selectedVersion: selectedVersion,
                        sourceKey: sourceKey
                    )
                } else {
                    singleProjectUpdateActionPanel(
                        item: item,
                        versions: versions,
                        selectedVersion: selectedVersion,
                        sourceKey: sourceKey
                    )
                }

                if let description = cached?.description, !description.isEmpty {
                    MinkCrispText(
                        description,
                        size: 12.5,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }

                // Metadata grid
                VStack(alignment: .leading, spacing: 0) {
                    NuGetMetadataRow(label: "Project", value: item.projectName)
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    NuGetMetadataRow(label: "Installed", value: item.installedVersion ?? "—")
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    NuGetMetadataRow(
                        label: "Latest",
                        value: item.status == .unknown ? "Unknown (not compared)" : (item.latestVersion ?? "—")
                    )
                    if let src = item.sourceKey, !src.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        NuGetMetadataRow(label: "Source", value: src)
                    }
                    if !item.statusDetail.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        NuGetMetadataRow(label: "Status", value: item.statusDetail)
                    }
                    if let license = cached?.licenseExpression, !license.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        NuGetMetadataRow(label: "License", value: license)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.bar.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.detail")
    }

    private func singleProjectUpdateActionPanel(
        item: NuGetPackageUpdateItem,
        versions: [String],
        selectedVersion: String,
        sourceKey: String
    ) -> some View {
        let installed = item.installedVersion
        let differs = !selectedVersion.isEmpty
            && (installed == nil || installed?.caseInsensitiveCompare(selectedVersion) != .orderedSame)
        let buttonTitle: String = {
            if let installed,
               NuGetFormatters.compareVersions(selectedVersion, installed) == .orderedAscending {
                return "Downgrade"
            }
            return "Update"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                MinkCrispText("Installed:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)
                MinkCrispText(
                    installed ?? "—",
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                Spacer(minLength: 8)
                NuGetActionButton(
                    title: "Uninstall",
                    icon: .trash2,
                    role: .destructive,
                    identifier: "nuget.updates.uninstall.\(item.packageID)"
                ) {
                    controller.requestRemove(packageID: item.packageID, projectPath: item.projectPath)
                }
            }

            HStack(spacing: 10) {
                MinkCrispText("Version:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                NuGetVersionDropdown(
                    selectedVersion: selectedVersion,
                    versions: versions.isEmpty ? [selectedVersion] : versions,
                    latestStableVersion: item.isPrerelease ? nil : item.latestVersion,
                    installedVersion: installed,
                    onSelect: { selectedVersionByItemID[item.id] = $0 }
                )

                NuGetActionButton(
                    title: differs ? buttonTitle : "Up to date",
                    icon: differs ? .circleArrowUp : .check,
                    role: .primary,
                    identifier: "nuget.updates.action.\(item.packageID)",
                    isEnabled: differs
                ) {
                    controller.requestUpdate(
                        packageID: item.packageID,
                        projectPath: item.projectPath,
                        targetVersion: selectedVersion,
                        sourceKey: sourceKey
                    )
                }

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.bar.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }

    private func solutionUpdateActionPanel(
        item: NuGetPackageUpdateItem,
        versions: [String],
        selectedVersion: String,
        sourceKey: String
    ) -> some View {
        let targetProjectPath = selectedSolutionProjectPath ?? item.projectPath
        let targetProject = controller.projects.first { $0.path == targetProjectPath }

        return VStack(alignment: .leading, spacing: 10) {
            NuGetSolutionProjectTable(
                projects: controller.projects,
                packageID: item.packageID,
                referencesByProjectPath: controller.referencesByProjectPath,
                selectedProjectPath: targetProject?.path ?? item.projectPath,
                targetVersion: selectedVersion,
                onSelectProject: { selectedSolutionProjectPath = $0 },
                onQuickInstall: { project, version in
                    controller.requestInstall(
                        packageID: item.packageID,
                        version: version,
                        destinationProjectPath: project.path
                    )
                },
                onQuickUpdate: { project, version in
                    controller.requestUpdate(
                        packageID: item.packageID,
                        projectPath: project.path,
                        targetVersion: version,
                        sourceKey: sourceKey
                    )
                },
                onQuickUninstall: { project in
                    controller.requestRemove(packageID: item.packageID, projectPath: project.path)
                }
            )

            HStack(spacing: 10) {
                MinkCrispText("Version:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                NuGetVersionDropdown(
                    selectedVersion: selectedVersion,
                    versions: versions.isEmpty ? [selectedVersion] : versions,
                    latestStableVersion: item.isPrerelease ? nil : item.latestVersion,
                    installedVersion: item.installedVersion,
                    onSelect: { selectedVersionByItemID[item.id] = $0 }
                )

                NuGetActionButton(
                    title: "Update",
                    icon: .circleArrowUp,
                    role: .primary,
                    identifier: "nuget.updates.action.\(item.packageID)",
                    isEnabled: !selectedVersion.isEmpty
                ) {
                    controller.requestUpdate(
                        packageID: item.packageID,
                        projectPath: targetProject?.path ?? item.projectPath,
                        targetVersion: selectedVersion,
                        sourceKey: sourceKey
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.bar.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }

    private func unknownActionPanel(_ item: NuGetPackageUpdateItem, report: NuGetUpdateCheckReport) -> some View {
        let matchingFailure = report.failedFeeds.first { failure in
            guard let key = item.sourceKey else { return false }
            return failure.sourceKey.caseInsensitiveCompare(key) == .orderedSame
        } ?? report.failedFeeds.first

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MinkIcon(
                    .triangleAlert,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.warn.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    "Latest version unknown — kept separate from Up to date",
                    size: 12.5,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            MinkCrispText(
                item.statusDetail.isEmpty
                    ? "Feed metadata could not be queried for this package."
                    : item.statusDetail,
                size: 11.5,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                lineLimit: nil
            )
            if let failure = matchingFailure {
                NuGetActionButton(
                    title: "Recheck \(failure.sourceKey)",
                    icon: .refreshCw,
                    role: .secondary,
                    identifier: "nuget.updates.detail.recheck.\(failure.sourceKey)",
                    compact: true
                ) {
                    controller.recheckFailedFeed(sourceKey: failure.sourceKey)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(NuGetTone.warning.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(NuGetTone.warning.border, lineWidth: 1)
        )
    }

    // MARK: - Helpers

    private func statusBadge(for status: NuGetUpdateStatus) -> some View {
        switch status {
        case .updateAvailable:
            return NuGetBadge(text: "Update available", tone: .info)
        case .upToDate:
            return NuGetBadge(text: "Up to date", tone: .success)
        case .unknown:
            return NuGetBadge(text: "Unknown", tone: .warning)
        }
    }

    private func filterItems(_ items: [NuGetPackageUpdateItem]) -> [NuGetPackageUpdateItem] {
        let trimmed = controller.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter {
            $0.packageID.localizedCaseInsensitiveContains(trimmed)
                || ($0.authors?.localizedCaseInsensitiveContains(trimmed) ?? false)
                || $0.projectName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private func selectedItem(in items: [NuGetPackageUpdateItem]) -> NuGetPackageUpdateItem? {
        if let selectedItemID,
           let match = items.first(where: { $0.id == selectedItemID }) {
            return match
        }
        return items.first
    }

    private func mergedVersions(for item: NuGetPackageUpdateItem) -> [String] {
        var versions = controller.knownVersions(forPackageID: item.packageID)
        for v in [item.latestVersion, item.installedVersion].compactMap({ $0 }) {
            if !v.isEmpty && !versions.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
                versions.append(v)
            }
        }
        return versions.sorted { NuGetFormatters.compareVersions($0, $1) == .orderedDescending }
    }
}
