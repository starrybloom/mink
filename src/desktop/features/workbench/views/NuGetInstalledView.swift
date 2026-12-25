import MinkDesignSystem
import SwiftUI

/// #101 & #106 Visual Studio-style Installed packages view:
/// deduplicated solution-level or single-project list, collapsible transitive
/// section, compact Version dropdown, Solution-level project table, clickable
/// declaration links, and disabled direct removal for transitive-only packages.
@MainActor
public struct NuGetInstalledView: View {
    @Bindable private var controller: NuGetController
    public let onRestorePackages: (() -> Void)?
    public let onOpenFile: ((String) -> Void)?

    @State private var selectedGroupID: String?
    @State private var selectedVersionByPackage: [String: String] = [:]
    @State private var selectedSolutionProjectPath: String?
    @State private var isTransitiveExpanded = false

    public init(
        controller: NuGetController,
        onRestorePackages: (() -> Void)? = nil,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onRestorePackages = onRestorePackages
        self.onOpenFile = onOpenFile
    }

    private var projectLabel: String {
        controller.selectedProject?.name ?? "All Projects"
    }

    private var filteredGroups: [NuGetInstalledPackageGroup] {
        let groups = controller.installedPackageGroups
        let trimmed = controller.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return groups }
        return groups.filter { group in
            group.packageID.localizedCaseInsensitiveContains(trimmed)
                || (group.authors?.localizedCaseInsensitiveContains(trimmed) ?? false)
                || group.entries.contains { $0.project.name.localizedCaseInsensitiveContains(trimmed) }
        }
    }

    private var filteredTransitive: [NuGetTransitiveDependency] {
        let deps = controller.transitiveDependencies
        let trimmed = controller.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return deps }
        return deps.filter {
            $0.packageID.localizedCaseInsensitiveContains(trimmed)
                || $0.requiredBy.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var selectedGroup: NuGetInstalledPackageGroup? {
        if let selectedGroupID,
           let match = filteredGroups.first(where: {
               $0.id == selectedGroupID || $0.packageID.caseInsensitiveCompare(selectedGroupID) == .orderedSame
           }) {
            return match
        }
        return filteredGroups.first
    }

    private var shouldExpandTransitive: Bool {
        isTransitiveExpanded
            || controller.postRemovalNotice?.remainedTransitive == true
            || controller.selectedTransitivePackageID != nil
    }

    private var isProjectEmpty: Bool {
        guard controller.selectedProjectPath != nil else { return false }
        if let error = controller.selectedReferencesReport?.error, !error.isEmpty {
            return false
        }
        return controller.isSelectedProjectEmpty && controller.transitiveDependencies.isEmpty
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = controller.selectedReferencesReport?.error, !error.isEmpty {
                NuGetBanner(
                    icon: .triangleAlert,
                    tone: .danger,
                    title: "Could not inspect project references",
                    detail: error,
                    identifier: "nuget.installed.errorBanner"
                )
            }

            if let notice = controller.postRemovalNotice, notice.remainedTransitive {
                NuGetBanner(
                    icon: .circleCheck,
                    tone: .success,
                    title: "Direct reference removed from \(notice.declarationFileName)",
                    detail: "\(notice.packageID) still resolves transitively through another dependency.",
                    identifier: "nuget.installed.postRemovalBanner",
                    dismissIdentifier: "nuget.installed.postRemovalDismiss",
                    onDismiss: { controller.dismissPostRemovalNotice() }
                )
            }

            if isProjectEmpty {
                emptyProjectState
            } else if filteredGroups.isEmpty && filteredTransitive.isEmpty {
                NuGetEmptyCenterState(
                    icon: .package,
                    tone: .neutral,
                    title: controller.filterQuery.isEmpty ? "No packages installed" : "No matching installed packages",
                    subtitle: controller.filterQuery.isEmpty
                        ? "Browse packages to add direct PackageReference entries."
                        : "No installed package matched “\(controller.filterQuery)”.",
                    identifier: "nuget.installed.emptyFilter"
                ) {
                    if !controller.filterQuery.isEmpty {
                        NuGetActionButton(
                            title: "Clear Filter",
                            role: .secondary,
                            identifier: "nuget.installed.clearFilter"
                        ) {
                            controller.filterQuery = ""
                        }
                    } else {
                        NuGetActionButton(
                            title: "Browse Packages",
                            icon: .search,
                            role: .primary,
                            identifier: "nuget.installed.empty.browse"
                        ) {
                            controller.selectedSection = .browse
                        }
                    }
                }
            } else {
                NuGetSplitPane {
                    leftPackageList
                } right: {
                    detailPane
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.installed")
    }

    // MARK: - Empty Project State (#101)

    private var emptyProjectState: some View {
        let projectName = controller.selectedProject?.name ?? "Project"
        let projectFileName = controller.selectedProject.map {
            ($0.path as NSString).lastPathComponent
        } ?? "\(projectName).csproj"

        return NuGetEmptyCenterState(
            icon: .package,
            tone: .info,
            title: "No packages installed in \(projectName)",
            subtitle: "Offline inspection found no direct PackageReference entries in \(projectFileName).",
            identifier: "nuget.installed.empty"
        ) {
            NuGetActionButton(
                title: "Browse Packages",
                icon: .search,
                role: .primary,
                identifier: "nuget.installed.empty.browse",
                helpText: "Switch to Browse to search and install packages"
            ) {
                controller.selectedSection = .browse
            }

            NuGetActionButton(
                title: "Open \(projectFileName)",
                icon: .fileCode,
                role: .secondary,
                identifier: "nuget.installed.empty.openProject",
                helpText: "Open \(projectFileName) in the editor"
            ) {
                if let path = controller.selectedProjectPath {
                    onOpenFile?(path)
                }
            }
        }
    }

    // MARK: - Left Package List

    private var leftPackageList: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(filteredGroups) { group in
                    directGroupRow(group)
                }

                if !filteredTransitive.isEmpty {
                    transitiveDisclosureHeader

                    if shouldExpandTransitive {
                        ForEach(filteredTransitive) { dep in
                            transitiveRow(dep)
                        }
                    }
                }
            }
        }
    }

    private func directGroupRow(_ group: NuGetInstalledPackageGroup) -> some View {
        let isSelected = controller.selectedTransitiveDependency == nil
            && selectedGroup?.id == group.id
        let primaryEntry = group.entries.first
        let primaryRef = primaryEntry?.reference
        let nonStandardPill: (String, NuGetTone)? = {
            if group.entries.contains(where: { $0.reference.provenance == .unresolved }) {
                return ("Unresolved", .danger)
            }
            if let ref = primaryRef {
                return NuGetFormatters.shortProvenanceBadge(ref.provenance)
            }
            return nil
        }()
        let subtitle: String = {
            if controller.selectedProject == nil && group.entries.count > 1 {
                let countText = "\(group.entries.count) projects"
                if let authors = group.authors, !authors.isEmpty {
                    return "\(countText) · \(authors)"
                }
                return countText
            }
            if let ref = primaryRef, !ref.declaredFileName.isEmpty {
                let filePart = ref.declaredLine.map { "\(ref.declaredFileName) · line \($0)" } ?? ref.declaredFileName
                if let authors = group.authors, !authors.isEmpty {
                    return "\(authors) · \(filePart)"
                }
                return filePart
            }
            return group.authors ?? ""
        }()

        let availableUpdate = knownUpdate(forPackageID: group.packageID)
        let versionLabel: String = {
            if group.hasMultipleVersions { return "Multiple" }
            return group.distinctVersions.first ?? "Unresolved"
        }()
        let versionColor: Color = {
            if group.hasMultipleVersions { return MinkPalette.warn.color }
            if versionLabel == "Unresolved" { return MinkPalette.fail.color }
            return isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color
        }()

        let rowAccessibilityLabel: String = {
            if let pill = nonStandardPill {
                return "\(group.packageID), \(versionLabel), \(pill.0)"
            }
            return "\(group.packageID), \(versionLabel)"
        }()

        return NuGetSelectablePackageRow(
            isSelected: isSelected,
            accessibilityLabel: rowAccessibilityLabel,
            identifier: "nuget.installed.direct.\(group.packageID)"
        ) {
            selectedGroupID = group.id
            controller.selectTransitivePackage(nil)
        } content: {
            HStack(spacing: 10) {
                NuGetPackageIcon(size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        MinkCrispText(
                            group.packageID,
                            size: 13,
                            weight: .semibold,
                            color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                            lineLimit: 1,
                            truncationMode: .tail,
                            accessibilityHidden: true
                        )
                        if let pill = nonStandardPill {
                            NuGetBadge(text: pill.0, tone: pill.1)
                        }
                    }

                    if !subtitle.isEmpty {
                        MinkCrispText(
                            subtitle,
                            size: 11,
                            weight: .regular,
                            color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                            lineLimit: 1,
                            truncationMode: .tail,
                            accessibilityHidden: true
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 2) {
                    MinkCrispText(
                        versionLabel,
                        size: 12,
                        weight: .semibold,
                        color: versionColor,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    if let latest = availableUpdate?.latestVersion {
                        HStack(spacing: 2) {
                            MinkIcon(
                                .arrowUp,
                                size: 10,
                                accessibilityLabel: nil,
                                appliesBakedRotation: false,
                                tint: MinkPalette.link.color
                            )
                            MinkCrispText(
                                latest,
                                size: 10.5,
                                weight: .semibold,
                                color: MinkPalette.link.color,
                                lineLimit: 1,
                                accessibilityHidden: true
                            )
                        }
                    }
                }
            }
        }
    }

    private var transitiveDisclosureHeader: some View {
        Button {
            isTransitiveExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                MinkIcon(
                    shouldExpandTransitive ? .chevronDown : .chevronRight,
                    size: 11,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)

                MinkCrispText(
                    "Transitive packages (\(filteredTransitive.count))",
                    size: 11,
                    weight: .semibold,
                    color: MinkPalette.sub.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MinkPalette.bar.color)
            .overlay(alignment: .bottom) {
                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Transitive packages, \(filteredTransitive.count)")
        .accessibilityIdentifier("nuget.installed.transitiveToggle")
    }

    private func transitiveRow(_ dep: NuGetTransitiveDependency) -> some View {
        let isSelected = controller.selectedTransitivePackageID == dep.packageID
        return NuGetSelectablePackageRow(
            isSelected: isSelected,
            accessibilityLabel: "\(dep.packageID), \(dep.resolvedVersion), Transitive",
            identifier: "nuget.installed.transitive.\(dep.packageID)"
        ) {
            controller.selectTransitivePackage(dep.packageID)
        } content: {
            HStack(spacing: 10) {
                NuGetPackageIcon(size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        MinkCrispText(
                            dep.packageID,
                            size: 13,
                            weight: .semibold,
                            color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                            lineLimit: 1,
                            truncationMode: .tail,
                            accessibilityHidden: true
                        )
                        NuGetBadge(text: "Transitive", tone: .warning)
                    }
                    MinkCrispText(
                        "via \(dep.requiredBy)",
                        size: 11,
                        weight: .regular,
                        color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                        lineLimit: 1,
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                MinkCrispText(
                    dep.resolvedVersion,
                    size: 12,
                    weight: .medium,
                    color: isSelected ? MinkPalette.onSelected.color : MinkPalette.sub.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
        }
    }

    // MARK: - Right Detail & Action Pane

    @ViewBuilder
    private var detailPane: some View {
        if let transitive = controller.selectedTransitiveDependency {
            transitiveDetailPane(transitive)
        } else if let group = selectedGroup {
            directDetailPane(group)
        } else {
            VStack {
                Spacer(minLength: 20)
                MinkCrispText(
                    "Select a package to view details.",
                    size: 12.5,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .center,
                    lineLimit: 1
                )
                Spacer(minLength: 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func directDetailPane(_ group: NuGetInstalledPackageGroup) -> some View {
        let isSolutionMode = controller.selectedProject == nil
        let activeEntry: NuGetInstalledProjectEntry? = {
            if let selectedProject = controller.selectedProject {
                return group.entries.first { $0.project.path == selectedProject.path } ?? group.entries.first
            }
            if let path = selectedSolutionProjectPath,
               let match = group.entries.first(where: { $0.project.path == path }) {
                return match
            }
            return group.entries.first
        }()
        let activeRef = activeEntry?.reference
        let cached = controller.cachedMetadata(forPackageID: group.packageID)
        let known = mergedKnownVersions(for: group)
        let currentInstalled = activeRef.flatMap { $0.resolvedVersion ?? $0.declaredVersion }
        let updateItem = knownUpdate(forPackageID: group.packageID, projectPath: activeEntry?.project.path)
        let defaultPickerVersion = selectedVersionByPackage[group.id]
            ?? updateItem?.latestVersion
            ?? cached?.latestVersion
            ?? currentInstalled
            ?? known.first
            ?? ""
        let sourceKey = updateItem?.sourceKey ?? cached?.sourceKey ?? controller.selectedSourceKey ?? "nuget.org"

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                // Package Title Header
                HStack(alignment: .center, spacing: 12) {
                    NuGetPackageIcon(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            MinkCrispText(
                                group.packageID,
                                size: 18,
                                weight: .semibold,
                                color: MinkPalette.ink.color,
                                lineLimit: 1,
                                truncationMode: .tail
                            )
                            if let ref = activeRef, ref.provenance != .inline {
                                let badge = NuGetFormatters.fullProvenanceBadge(ref.provenance)
                                NuGetBadge(text: badge.0, tone: badge.1)
                            }
                            if let src = cached?.sourceKey ?? updateItem?.sourceKey {
                                NuGetBadge(text: src, tone: .info)
                            }
                        }
                        if let authors = group.authors, !authors.isEmpty {
                            MinkCrispText(
                                "by \(authors)",
                                size: 12,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Visual Studio Action Panel (pinned right under header)
                if isSolutionMode {
                    solutionActionPanel(
                        group: group,
                        versions: known,
                        selectedVersion: defaultPickerVersion,
                        latestStable: cached?.latestVersion ?? updateItem?.latestVersion,
                        sourceKey: sourceKey
                    )
                } else if let entry = activeEntry {
                    singleProjectActionPanel(
                        entry: entry,
                        versions: known,
                        selectedVersion: defaultPickerVersion,
                        latestStable: cached?.latestVersion ?? updateItem?.latestVersion,
                        sourceKey: sourceKey
                    )
                }

                // Description (when available from Browse cache)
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

                // Metadata Key-Value Grid
                if let ref = activeRef {
                    VStack(alignment: .leading, spacing: 0) {
                        NuGetMetadataRow(
                            label: "Version",
                            value: currentInstalled ?? "Unresolved",
                            note: ref.provenance == .unresolved
                                ? "Unresolved version is not a missing dependency."
                                : nil
                        )
                        if let authors = group.authors, !authors.isEmpty {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            NuGetMetadataRow(label: "Author(s)", value: authors)
                        }
                        if !ref.declaredFileName.isEmpty {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            let declText = ref.declaredLine.map { "\(ref.declaredFileName) · line \($0)" } ?? ref.declaredFileName
                            NuGetMetadataRow(
                                label: "Declared in",
                                value: declText,
                                note: ref.provenanceDetail,
                                linkIdentifier: "nuget.detail.openDeclaration",
                                onLinkTap: ref.declaredFilePath.isEmpty ? nil : {
                                    onOpenFile?(ref.declaredFilePath)
                                }
                            )
                        }
                        if let condition = ref.condition, !condition.isEmpty {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            NuGetMetadataRow(
                                label: "Condition",
                                value: condition,
                                note: ref.isConditionActive == true ? "Active for current target framework" : "Inactive condition"
                            )
                        }
                        if !ref.sharedProjectNames.isEmpty {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            NuGetMetadataRow(
                                label: "Shared across",
                                value: ref.sharedProjectNames.joined(separator: ", "),
                                note: ref.isCentrallyManaged
                                    ? "Centrally managed in Directory.Packages.props"
                                    : nil
                            )
                        }
                        if let license = cached?.licenseExpression, !license.isEmpty {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            NuGetMetadataRow(label: "License", value: license)
                        }
                        if let downloads = NuGetFormatters.formatDownloads(cached?.totalDownloads) {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            NuGetMetadataRow(label: "Downloads", value: downloads)
                        }
                        if let projectURL = cached?.projectURL, !projectURL.isEmpty {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            NuGetMetadataRow(label: "Project URL", value: projectURL)
                        }
                        if let repoURL = cached?.repositoryURL, !repoURL.isEmpty {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            NuGetMetadataRow(label: "Repository", value: repoURL)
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

                    // Compact PackageReference XML
                    let xmlSnippet: String = {
                        if let v = ref.declaredVersion, !v.isEmpty {
                            return "<PackageReference Include=\"\(ref.packageID)\" Version=\"\(v)\" />"
                        }
                        return "<PackageReference Include=\"\(ref.packageID)\" />"
                    }()
                    MinkCrispText(
                        xmlSnippet,
                        size: 11.5,
                        weight: .regular,
                        family: .monospaced,
                        color: MinkPalette.code.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.console.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
                }
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.installed.detail.direct")
    }

    private func singleProjectActionPanel(
        entry: NuGetInstalledProjectEntry,
        versions: [String],
        selectedVersion: String,
        latestStable: String?,
        sourceKey: String
    ) -> some View {
        let ref = entry.reference
        let installed = ref.resolvedVersion ?? ref.declaredVersion
        let versionChanged = !selectedVersion.isEmpty
            && (installed == nil || installed?.caseInsensitiveCompare(selectedVersion) != .orderedSame)
        let actionTitle: String = {
            if installed == nil { return "Install" }
            if let installed,
               NuGetFormatters.compareVersions(selectedVersion, installed) == .orderedAscending {
                return "Downgrade"
            }
            return "Update"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            // Row 1: Installed + Uninstall
            HStack(spacing: 10) {
                MinkCrispText("Installed:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                MinkCrispText(
                    installed ?? "Unresolved",
                    size: 13,
                    weight: .semibold,
                    color: ref.provenance == .unresolved ? MinkPalette.fail.color : MinkPalette.ink.color,
                    lineLimit: 1
                )

                Spacer(minLength: 8)

                NuGetActionButton(
                    title: "Uninstall",
                    icon: .trash2,
                    role: .destructive,
                    identifier: "nuget.installed.detail.removeDirect",
                    isEnabled: ref.isEditableDirect,
                    helpText: ref.isEditableDirect
                        ? "Remove direct PackageReference \(ref.packageID)"
                        : "\(ref.packageID) cannot be removed directly from this file"
                ) {
                    controller.requestRemove(packageID: ref.packageID, projectPath: entry.project.path)
                }
            }

            // Row 2: Version dropdown + Update/Downgrade (or Check for Updates link)
            HStack(spacing: 10) {
                MinkCrispText("Version:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                NuGetVersionDropdown(
                    selectedVersion: selectedVersion,
                    versions: versions.isEmpty ? [installed ?? ""] : versions,
                    latestStableVersion: latestStable,
                    installedVersion: installed,
                    onSelect: { selectedVersionByPackage[entry.reference.packageID.lowercased()] = $0 }
                )

                if versionChanged {
                    NuGetActionButton(
                        title: actionTitle,
                        icon: .circleArrowUp,
                        role: .primary,
                        identifier: "nuget.installed.detail.updateDirect",
                        helpText: "\(actionTitle) \(ref.packageID) to \(selectedVersion)"
                    ) {
                        if installed == nil {
                            controller.requestInstall(
                                packageID: ref.packageID,
                                version: selectedVersion,
                                destinationProjectPath: entry.project.path
                            )
                        } else {
                            controller.requestUpdate(
                                packageID: ref.packageID,
                                projectPath: entry.project.path,
                                targetVersion: selectedVersion,
                                sourceKey: sourceKey
                            )
                        }
                    }
                } else if versions.count <= 1 {
                    Button("Check for Updates") {
                        controller.selectedSection = .updates
                        controller.checkForUpdates()
                    }
                    .buttonStyle(.plain)
                    .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)
                    .accessibilityIdentifier("nuget.installed.detail.checkUpdates")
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

    private func solutionActionPanel(
        group: NuGetInstalledPackageGroup,
        versions: [String],
        selectedVersion: String,
        latestStable: String?,
        sourceKey: String
    ) -> some View {
        let targetProjectPath = selectedSolutionProjectPath
            ?? group.entries.first?.project.path
            ?? controller.projects.first?.path
        let targetProject = controller.projects.first { $0.path == targetProjectPath }
        let targetEntry = targetProject.flatMap { proj in
            group.entries.first { $0.project.path == proj.path }
        }
        let targetInstalled = targetEntry.flatMap { $0.reference.resolvedVersion ?? $0.reference.declaredVersion }

        return VStack(alignment: .leading, spacing: 10) {
            NuGetSolutionProjectTable(
                projects: controller.projects,
                packageID: group.packageID,
                referencesByProjectPath: controller.referencesByProjectPath,
                selectedProjectPath: targetProject?.path,
                targetVersion: selectedVersion,
                onSelectProject: { selectedSolutionProjectPath = $0 },
                onQuickInstall: { project, version in
                    controller.requestInstall(
                        packageID: group.packageID,
                        version: version,
                        destinationProjectPath: project.path
                    )
                },
                onQuickUpdate: { project, version in
                    controller.requestUpdate(
                        packageID: group.packageID,
                        projectPath: project.path,
                        targetVersion: version,
                        sourceKey: sourceKey
                    )
                },
                onQuickUninstall: { project in
                    controller.requestRemove(packageID: group.packageID, projectPath: project.path)
                }
            )

            HStack(spacing: 10) {
                MinkCrispText("Version:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                NuGetVersionDropdown(
                    selectedVersion: selectedVersion,
                    versions: versions.isEmpty ? [targetInstalled ?? ""] : versions,
                    latestStableVersion: latestStable,
                    installedVersion: targetInstalled,
                    onSelect: { selectedVersionByPackage[group.id] = $0 }
                )

                if let targetProject, !selectedVersion.isEmpty {
                    if let targetInstalled {
                        let differs = targetInstalled.caseInsensitiveCompare(selectedVersion) != .orderedSame
                        let label = NuGetFormatters.compareVersions(selectedVersion, targetInstalled) == .orderedAscending
                            ? "Downgrade" : "Update"
                        NuGetActionButton(
                            title: label,
                            role: .primary,
                            identifier: "nuget.installed.detail.updateDirect",
                            isEnabled: differs
                        ) {
                            controller.requestUpdate(
                                packageID: group.packageID,
                                projectPath: targetProject.path,
                                targetVersion: selectedVersion,
                                sourceKey: sourceKey
                            )
                        }
                    } else {
                        NuGetActionButton(
                            title: "Install",
                            role: .primary,
                            identifier: "nuget.installed.detail.updateDirect"
                        ) {
                            controller.requestInstall(
                                packageID: group.packageID,
                                version: selectedVersion,
                                destinationProjectPath: targetProject.path
                            )
                        }
                    }
                }

                Spacer(minLength: 4)

                if let targetProject, let entry = targetEntry, entry.reference.isEditableDirect {
                    NuGetActionButton(
                        title: "Uninstall",
                        icon: .trash2,
                        role: .destructive,
                        identifier: "nuget.installed.detail.removeDirect"
                    ) {
                        controller.requestRemove(packageID: group.packageID, projectPath: targetProject.path)
                    }
                }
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

    // MARK: - Transitive-Only Detail Pane (#106)

    private func transitiveDetailPane(_ dep: NuGetTransitiveDependency) -> some View {
        let projectFileName = controller.selectedProject.map {
            ($0.path as NSString).lastPathComponent
        } ?? "project file"
        let chain = dep.resolutionChain.isEmpty
            ? [projectLabel, dep.requiredBy, "\(dep.packageID) \(dep.resolvedVersion)"]
            : dep.resolutionChain

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(alignment: .center, spacing: 12) {
                    NuGetPackageIcon(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            MinkCrispText(
                                dep.packageID,
                                size: 18,
                                weight: .semibold,
                                color: MinkPalette.ink.color,
                                lineLimit: 1
                            )
                            NuGetBadge(text: "Transitive only", tone: .warning)
                        }
                        if let authors = dep.authors, !authors.isEmpty {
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

                // Action Panel with disabled Uninstall + Inspect parent
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        MinkCrispText("Installed:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                            .frame(width: 72, alignment: .leading)
                        MinkCrispText(
                            "\(dep.resolvedVersion) (transitive)",
                            size: 13,
                            weight: .semibold,
                            color: MinkPalette.ink.color,
                            lineLimit: 1
                        )
                        Spacer(minLength: 8)
                        NuGetActionButton(
                            title: "Uninstall",
                            icon: .trash2,
                            role: .secondary,
                            identifier: "nuget.installed.detail.removeTransitive",
                            isEnabled: false,
                            helpText: "Direct removal is disabled because there is no direct PackageReference to remove."
                        ) {}
                    }

                    HStack(spacing: 10) {
                        MinkCrispText(
                            "Direct removal is disabled because there is no direct PackageReference to remove.",
                            size: 11.5,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            horizontalAlignment: .leading,
                            lineLimit: nil
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        NuGetActionButton(
                            title: "Inspect \(dep.requiredBy)",
                            icon: .arrowRight,
                            role: .secondary,
                            identifier: "nuget.installed.detail.inspectParent",
                            compact: true,
                            helpText: "Inspect \(dep.requiredBy) in direct dependencies"
                        ) {
                            selectedGroupID = dep.requiredBy.lowercased()
                            controller.selectTransitivePackage(nil)
                        }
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

                // Horizontal Resolution Chain
                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        "RESOLVED TRANSITIVELY THROUGH",
                        size: 10,
                        weight: .semibold,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(chain.enumerated()), id: \.offset) { index, node in
                                if index > 0 {
                                    MinkIcon(
                                        .chevronRight,
                                        size: 11,
                                        accessibilityLabel: nil,
                                        appliesBakedRotation: false,
                                        tint: MinkPalette.sub.color
                                    )
                                    .accessibilityHidden(true)
                                }
                                NuGetBadge(
                                    text: node,
                                    tone: index == chain.count - 1 ? .info : .neutral
                                )
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.bar.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )

                // Metadata grid
                VStack(alignment: .leading, spacing: 0) {
                    NuGetMetadataRow(
                        label: "Declaration",
                        value: "None",
                        note: "No direct PackageReference exists in \(projectFileName)"
                    )
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    NuGetMetadataRow(
                        label: "Resolved version",
                        value: dep.resolvedVersion,
                        note: "Included transitively in the resolved graph"
                    )
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    NuGetMetadataRow(
                        label: "Required by",
                        value: dep.requiredBy,
                        note: dep.requiredByDetail.isEmpty ? "Transitive parent dependency" : dep.requiredByDetail
                    )
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    NuGetMetadataRow(
                        label: "Direct removal",
                        value: "Unavailable",
                        note: "No direct declaration to edit or remove"
                    )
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
        .accessibilityIdentifier("nuget.installed.detail.transitive")
    }

    // MARK: - Helpers

    private func knownUpdate(forPackageID packageID: String, projectPath: String? = nil) -> NuGetPackageUpdateItem? {
        controller.updateCheckReport?.updateAvailableItems.first { item in
            item.packageID.caseInsensitiveCompare(packageID) == .orderedSame
                && (projectPath == nil || item.projectPath == projectPath)
        }
    }

    private func mergedKnownVersions(for group: NuGetInstalledPackageGroup) -> [String] {
        var result = controller.knownVersions(forPackageID: group.packageID)
        for v in group.distinctVersions where v != "Unresolved" {
            if !result.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
                result.append(v)
            }
        }
        return result.sorted { NuGetFormatters.compareVersions($0, $1) == .orderedDescending }
    }
}
