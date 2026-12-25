import MinkDesignSystem
import SwiftUI

/// #104 Visual Studio for Windows–fidelity Updates view:
/// 54%/46% split separating `UPDATES AVAILABLE`, `UP TO DATE`, and strictly
/// separate `UNKNOWN` items with Visual Studio's stacked installed/latest
/// versions, blue ↑ icon overlay badges, compact amber incomplete-check strip,
/// and the unified `NuGetPackageDetailView` right pane.
@MainActor
public struct NuGetUpdatesView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?

    @State private var selectedItemID: String?
    @State private var selectedVersionByItemID: [String: String] = [:]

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
                    VStack(alignment: .leading, spacing: 0) {
                        if !available.isEmpty {
                            selectAllToolbar(available: available)
                        }

                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                if !available.isEmpty {
                                    listSectionHeader(
                                        "UPDATES AVAILABLE (\(available.count))",
                                        color: MinkPalette.link.color,
                                        identifier: "nuget.updates.section.available"
                                    )
                                    ForEach(available) { item in
                                        updateListRow(
                                            item,
                                            isSelected: activeItem?.id == item.id,
                                            showsCheckbox: true
                                        )
                                    }
                                }

                                if !upToDate.isEmpty {
                                    listSectionHeader(
                                        "UP TO DATE (\(upToDate.count))",
                                        color: MinkPalette.pass.color,
                                        identifier: "nuget.updates.section.upToDate"
                                    )
                                    ForEach(upToDate) { item in
                                        updateListRow(
                                            item,
                                            isSelected: activeItem?.id == item.id,
                                            showsCheckbox: false
                                        )
                                    }
                                }

                                if !unknown.isEmpty {
                                    listSectionHeader(
                                        "UNKNOWN (\(unknown.count))",
                                        color: MinkPalette.warn.color,
                                        identifier: "nuget.updates.unknownSection"
                                    )
                                    ForEach(unknown) { item in
                                        updateListRow(
                                            item,
                                            isSelected: activeItem?.id == item.id,
                                            showsCheckbox: false
                                        )
                                    }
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

    private func selectAllToolbar(available: [NuGetPackageUpdateItem]) -> some View {
        let selectedItems = controller.selectedUpdatableItems(in: available)
        let selectedCount = selectedItems.count
        let allSelected = !available.isEmpty && selectedCount == available.count
        let isIndeterminate = selectedCount > 0 && selectedCount < available.count
        let labelText = selectedCount > 0 && !allSelected
            ? "Select all packages (\(selectedCount) of \(available.count) selected)"
            : "Select all packages"
        let buttonTitle = selectedCount > 1 ? "Update (\(selectedCount))" : "Update"

        return HStack(spacing: 8) {
            Button {
                controller.setAllUpdatesSelected(!allSelected, in: available)
            } label: {
                HStack(spacing: 8) {
                    updateCheckboxGlyph(isChecked: allSelected, isIndeterminate: isIndeterminate)
                    MinkCrispText(
                        labelText,
                        size: 12,
                        weight: .medium,
                        color: MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(allSelected ? "Deselect all packages" : "Select all packages")
            .accessibilityIdentifier("nuget.updates.selectAll")

            Spacer(minLength: 8)

            NuGetActionButton(
                title: buttonTitle,
                role: selectedCount > 0 ? .primary : .secondary,
                identifier: "nuget.updates.batchUpdate",
                isEnabled: selectedCount > 0 && controller.activeUpdateOperation == nil,
                compact: true,
                helpText: selectedCount > 0
                    ? "Review and update \(selectedCount) selected package\(selectedCount == 1 ? "" : "s")"
                    : "Select one or more packages to update"
            ) {
                _ = controller.requestBatchUpdate(items: selectedItems)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .frame(maxWidth: .infinity)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.selectAllBar")
    }

    private func updateCheckboxGlyph(isChecked: Bool, isIndeterminate: Bool = false) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(isChecked || isIndeterminate ? MinkPalette.link.color : MinkPalette.controlFace.color)
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(
                            isChecked || isIndeterminate ? MinkPalette.link.color : MinkPalette.controlBorder.color,
                            lineWidth: 1
                        )
                )
            if isChecked {
                MinkIcon(
                    .check,
                    size: 10,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.onPrimary.color
                )
            } else if isIndeterminate {
                Rectangle()
                    .fill(MinkPalette.onPrimary.color)
                    .frame(width: 8, height: 1.5)
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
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
        .frame(height: 25)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func updateListRow(
        _ item: NuGetPackageUpdateItem,
        isSelected: Bool,
        showsCheckbox: Bool
    ) -> some View {
        let isUnknown = item.status == .unknown
        let rowID = isUnknown
            ? "nuget.updates.unknownRow.\(item.packageID)"
            : "nuget.updates.row.\(item.packageID)"
        let isChecked = controller.selectedUpdateItemIDs.contains(item.id)
        let metadata = controller.resolvedMetadata(
            forPackageID: item.packageID,
            version: item.latestVersion ?? item.installedVersion
        )
        let cached = controller.cachedMetadata(forPackageID: item.packageID)

        let descriptionText: String = {
            if isUnknown {
                return item.statusDetail.isEmpty ? "Unknown · feed failed" : item.statusDetail
            }
            if let desc = metadata?.description, !desc.isEmpty { return desc }
            if let desc = cached?.description, !desc.isEmpty { return desc }
            if !item.statusDetail.isEmpty { return item.statusDetail }
            return item.projectName
        }()

        let iconBadge: NuGetPackageIconBadge = {
            switch item.status {
            case .updateAvailable: return .updateAvailable
            case .upToDate: return .installedUpToDate
            case .unknown: return .none
            }
        }()

        let trailingVersion: NuGetRowTrailingVersion = {
            switch item.status {
            case .updateAvailable:
                if let installed = item.installedVersion, let latest = item.latestVersion {
                    return .stacked(installed: installed, latest: latest)
                }
                return .single(item.latestVersion ?? "—")
            case .upToDate:
                return .single(item.installedVersion ?? "—")
            case .unknown:
                return .unknown
            }
        }()

        let accessibilityDetail: String = {
            switch item.status {
            case .updateAvailable:
                return "\(item.installedVersion ?? "") to \(item.latestVersion ?? "")"
            case .upToDate:
                return "Up to date \(item.installedVersion ?? "")"
            case .unknown:
                return item.statusDetail.isEmpty ? "Unknown" : item.statusDetail
            }
        }()

        return HStack(spacing: 0) {
            if showsCheckbox {
                Button {
                    controller.toggleUpdateSelection(itemID: item.id)
                } label: {
                    updateCheckboxGlyph(isChecked: isChecked)
                        .frame(width: 30, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
                .accessibilityLabel(isChecked ? "Deselect \(item.packageID)" : "Select \(item.packageID)")
                .accessibilityAddTraits(isChecked ? .isSelected : [])
                .accessibilityIdentifier("nuget.updates.checkbox.\(item.packageID)")
            }

            NuGetPackageListRow(
                packageID: item.packageID,
                ownersOrAuthors: metadata?.owners ?? cached?.owners ?? item.authors,
                downloadsText: NuGetFormatters.formatDownloads(cached?.totalDownloads),
                verified: cached?.verified ?? false,
                descriptionText: descriptionText,
                localIconPath: metadata?.iconPath,
                iconURL: cached?.iconURL,
                iconBadge: iconBadge,
                isPrerelease: item.isPrerelease || NuGetFormatters.isPrerelease(item.latestVersion),
                provenancePill: nil,
                trailingVersion: trailingVersion,
                isSelected: isSelected,
                accessibilityLabel: "\(item.packageID), \(accessibilityDetail)",
                identifier: rowID
            ) {
                selectedItemID = item.id
            }
        }
        .background(isSelected ? MinkPalette.selection.color : Color.clear)
    }

    // MARK: - Right Detail & Action Pane

    private func updateDetailPane(_ item: NuGetPackageUpdateItem, report: NuGetUpdateCheckReport) -> some View {
        let versions = mergedVersions(for: item)
        let selectedVersion = selectedVersionByItemID[item.id]
            ?? item.latestVersion
            ?? item.installedVersion
            ?? ""
        let sourceKey = item.sourceKey ?? controller.selectedSourceKey ?? "nuget.org"
        let directRef = controller.referencesByProjectPath[item.projectPath]?.directReferences.first {
            $0.packageID.caseInsensitiveCompare(item.packageID) == .orderedSame
        }

        return NuGetPackageDetailView(
            controller: controller,
            surface: .updates,
            packageID: item.packageID,
            sourceKey: sourceKey,
            versions: versions,
            selectedVersion: selectedVersion,
            latestStableVersion: item.isPrerelease ? nil : item.latestVersion,
            browsePackage: controller.cachedMetadata(forPackageID: item.packageID),
            directReference: directRef,
            updateItem: item,
            updateReport: report,
            onSelectVersion: { selectedVersionByItemID[item.id] = $0 },
            onOpenFile: onOpenFile
        )
    }

    // MARK: - Helpers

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
