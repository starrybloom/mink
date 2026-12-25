import MinkDesignSystem
import SwiftUI

/// #101 & #106 Visual Studio for Windows–fidelity Installed packages view:
/// deduplicated solution-level or single-project list, collapsible transitive
/// section, offline `.nuspec` descriptions and icons, and the unified
/// `NuGetPackageDetailView` right pane.
@MainActor
public struct NuGetInstalledView: View {
    @Bindable private var controller: NuGetController
    public let onRestorePackages: (() -> Void)?
    public let onOpenFile: ((String) -> Void)?

    @State private var selectedGroupID: String?
    @State private var selectedVersionByPackage: [String: String] = [:]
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
        let primaryRef = group.entries.first?.reference
        let nonStandardPill: (String, NuGetTone)? = {
            if group.entries.contains(where: { $0.reference.provenance == .unresolved }) {
                return ("Unresolved", .danger)
            }
            if let ref = primaryRef {
                return NuGetFormatters.shortProvenanceBadge(ref.provenance)
            }
            return nil
        }()

        let resolvedVersion = group.distinctVersions.first
        let availableUpdate = knownUpdate(forPackageID: group.packageID)
        let metadata = primaryRef?.metadata
            ?? controller.resolvedMetadata(forPackageID: group.packageID, version: resolvedVersion)
        let cached = controller.cachedMetadata(forPackageID: group.packageID)

        let descriptionText: String? = {
            if let desc = metadata?.description, !desc.isEmpty { return desc }
            if let desc = cached?.description, !desc.isEmpty { return desc }
            if let ref = primaryRef, !ref.declaredFileName.isEmpty {
                return ref.declaredLine.map { "\(ref.declaredFileName) · line \($0)" } ?? ref.declaredFileName
            }
            return nil
        }()

        let versionLabel: String = {
            if group.hasMultipleVersions { return "Multiple" }
            return resolvedVersion ?? "Unresolved"
        }()

        let trailingVersion: NuGetRowTrailingVersion = {
            if let latest = availableUpdate?.latestVersion,
               !group.hasMultipleVersions,
               let installed = resolvedVersion,
               installed != "Unresolved" {
                return .stacked(installed: installed, latest: latest)
            }
            let color: Color? = {
                if group.hasMultipleVersions { return MinkPalette.warn.color }
                if versionLabel == "Unresolved" { return MinkPalette.fail.color }
                return nil
            }()
            return .single(versionLabel, color: color)
        }()

        let iconBadge: NuGetPackageIconBadge = {
            if group.entries.contains(where: { $0.reference.provenance == .unresolved }) {
                return .none
            }
            if availableUpdate != nil { return .updateAvailable }
            return .installedUpToDate
        }()

        let rowAccessibilityLabel: String = {
            if let pill = nonStandardPill {
                return "\(group.packageID), \(versionLabel), \(pill.0)"
            }
            return "\(group.packageID), \(versionLabel)"
        }()

        let ownersOrAuthors = metadata?.owners ?? cached?.owners ?? group.authors

        return NuGetPackageListRow(
            packageID: group.packageID,
            ownersOrAuthors: ownersOrAuthors,
            downloadsText: NuGetFormatters.formatDownloads(cached?.totalDownloads),
            verified: cached?.verified ?? false,
            descriptionText: descriptionText,
            localIconPath: metadata?.iconPath,
            iconURL: cached?.iconURL,
            iconBadge: iconBadge,
            isPrerelease: NuGetFormatters.isPrerelease(resolvedVersion),
            provenancePill: nonStandardPill,
            trailingVersion: trailingVersion,
            isSelected: isSelected,
            accessibilityLabel: rowAccessibilityLabel,
            identifier: "nuget.installed.direct.\(group.packageID)"
        ) {
            selectedGroupID = group.id
            controller.selectTransitivePackage(nil)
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
        let metadata = dep.metadata ?? controller.resolvedMetadata(forPackageID: dep.packageID, version: dep.resolvedVersion)
        let cached = controller.cachedMetadata(forPackageID: dep.packageID)
        let descriptionText = metadata?.description ?? cached?.description ?? "Transitive dependency via \(dep.requiredBy)"

        return NuGetPackageListRow(
            packageID: dep.packageID,
            ownersOrAuthors: metadata?.owners ?? dep.authors,
            downloadsText: NuGetFormatters.formatDownloads(cached?.totalDownloads),
            verified: cached?.verified ?? false,
            descriptionText: descriptionText,
            localIconPath: metadata?.iconPath,
            iconURL: cached?.iconURL,
            iconBadge: .none,
            isPrerelease: NuGetFormatters.isPrerelease(dep.resolvedVersion),
            provenancePill: ("Transitive", .warning),
            trailingVersion: .single(dep.resolvedVersion, color: MinkPalette.sub.color),
            isSelected: isSelected,
            accessibilityLabel: "\(dep.packageID), \(dep.resolvedVersion), Transitive",
            identifier: "nuget.installed.transitive.\(dep.packageID)"
        ) {
            controller.selectTransitivePackage(dep.packageID)
        }
    }

    // MARK: - Right Detail & Action Pane

    @ViewBuilder
    private var detailPane: some View {
        if let transitive = controller.selectedTransitiveDependency {
            let sourceKey = controller.cachedMetadata(forPackageID: transitive.packageID)?.sourceKey
                ?? controller.selectedSourceKey
                ?? "nuget.org"
            NuGetPackageDetailView(
                controller: controller,
                surface: .installedTransitive,
                packageID: transitive.packageID,
                sourceKey: sourceKey,
                versions: [transitive.resolvedVersion],
                selectedVersion: transitive.resolvedVersion,
                browsePackage: controller.cachedMetadata(forPackageID: transitive.packageID),
                transitiveDependency: transitive,
                onOpenFile: onOpenFile,
                onInspectParent: { parentID in
                    selectedGroupID = parentID.lowercased()
                    controller.selectTransitivePackage(nil)
                }
            )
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
        let activeEntry: NuGetInstalledProjectEntry? = {
            if let selectedProject = controller.selectedProject {
                return group.entries.first { $0.project.path == selectedProject.path } ?? group.entries.first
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
        let sourceKey = updateItem?.sourceKey
            ?? cached?.sourceKey
            ?? controller.selectedSourceKey
            ?? "nuget.org"

        return NuGetPackageDetailView(
            controller: controller,
            surface: .installedDirect,
            packageID: group.packageID,
            sourceKey: sourceKey,
            versions: known.isEmpty ? [currentInstalled ?? ""].filter { !$0.isEmpty } : known,
            selectedVersion: defaultPickerVersion,
            latestStableVersion: cached?.latestVersion ?? updateItem?.latestVersion,
            browsePackage: cached,
            directReference: activeRef,
            updateItem: updateItem,
            onSelectVersion: { selectedVersionByPackage[group.id] = $0 },
            onOpenFile: onOpenFile
        )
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
