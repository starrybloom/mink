import MinkDesignSystem
import SwiftUI

/// #102 Visual Studio-style Browse view:
/// auto-loads top packages on trusted workspaces, shows compact downloads and
/// installed/update glyphs in the left list, and pins a crisp VS Action Panel
/// with a compact Version dropdown (never a tall stack of version cards) above
/// the fold in the right detail pane.
@MainActor
public struct NuGetBrowseView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?

    @State private var selectedSolutionProjectPath: String?

    public init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
    }

    private var activeSourceKey: String {
        switch controller.browseState {
        case let .searching(_, sourceKey, _),
             let .results(sourceKey, _, _, _),
             let .empty(sourceKey, _),
             let .authFailed(sourceKey, _, _, _),
             let .cancelled(sourceKey, _),
             let .sourceUnavailable(sourceKey, _),
             let .error(sourceKey, _, _):
            if !sourceKey.isEmpty { return sourceKey }
        case .idle:
            break
        }
        return controller.selectedSourceKey ?? "No source"
    }

    private var fallbackEnabledSource: NuGetPackageSource? {
        controller.sourcesReport?.sources.first {
            $0.status == .enabled && $0.key != controller.selectedSourceKey
        } ?? controller.sourcesReport?.sources.first(where: { $0.status == .enabled })
    }

    private var workspaceConfigPath: String? {
        controller.sourcesReport?.configFiles.first(where: { $0.scope == .workspace })?.path
            ?? controller.sourcesReport?.configFiles.first?.path
    }

    public var body: some View {
        Group {
            switch controller.browseState {
            case .idle:
                idleStateView
            case let .searching(_, sourceKey, query):
                searchingStateView(sourceKey: sourceKey, query: query)
            case let .results(sourceKey, query, packages, totalHits):
                resultsSplitView(sourceKey: sourceKey, query: query, packages: packages, totalHits: totalHits)
            case let .empty(sourceKey, query):
                emptyStateView(sourceKey: sourceKey, query: query)
            case let .authFailed(sourceKey, query, sanitizedURL, message):
                authFailedStateView(sourceKey: sourceKey, query: query, sanitizedURL: sanitizedURL, message: message)
            case let .cancelled(sourceKey, query):
                cancelledStateView(sourceKey: sourceKey, query: query)
            case let .sourceUnavailable(sourceKey, reason):
                sourceUnavailableStateView(sourceKey: sourceKey, reason: reason)
            case let .error(sourceKey, query, message):
                errorStateView(sourceKey: sourceKey, query: query, message: message)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .onAppear {
            if case .idle = controller.browseState {
                controller.browseSelectedSourceIfTrusted()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.browse")
    }

    // MARK: - Idle / Untrusted Workspace State

    @ViewBuilder
    private var idleStateView: some View {
        if controller.isWorkspaceRestrictedForOnlineFeeds {
            NuGetEmptyCenterState(
                icon: .shieldAlert,
                tone: .warning,
                title: "Trust this workspace to browse \(activeSourceKey)",
                subtitle: "Online package feeds are paused in Restricted Mode until you trust this workspace.",
                identifier: "nuget.browse.state.idle"
            ) {
                NuGetActionButton(
                    title: "Trust Workspace",
                    icon: .shieldCheck,
                    role: .primary,
                    identifier: "nuget.browse.trustWorkspace"
                ) {
                    controller.requestWorkspaceTrustForOnlineFeeds()
                }
            }
        } else {
            NuGetEmptyCenterState(
                icon: .search,
                tone: .info,
                title: "Browse \(activeSourceKey)",
                subtitle: "Load packages from \(activeSourceKey) or type in the search bar above.",
                identifier: "nuget.browse.state.idle"
            ) {
                NuGetActionButton(
                    title: "Load Packages",
                    icon: .refreshCw,
                    role: .primary,
                    identifier: "nuget.browse.loadPackages"
                ) {
                    controller.browseSelectedSourceIfTrusted()
                }
            }
        }
    }

    // MARK: - Searching State

    private func searchingStateView(sourceKey: String, query: String) -> some View {
        let heading = query.isEmpty
            ? "Searching \(sourceKey)…"
            : "Searching \(sourceKey) for “\(query)”…"

        return NuGetSplitPane {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<6, id: \.self) { _ in
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.controlFace.color)
                                .frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.controlFace.color)
                                    .frame(width: 165, height: 11)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.controlFace.color.opacity(0.6))
                                    .frame(width: 115, height: 9)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                                .opacity(0.5)
                        }
                    }
                }
                .accessibilityHidden(true)
            }
        } right: {
            VStack(spacing: 0) {
                Spacer(minLength: 24)
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                        .accessibilityHidden(true)
                    MinkCrispText(
                        heading,
                        size: 14,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .center,
                        lineLimit: nil
                    )
                    NuGetActionButton(
                        title: "Cancel",
                        icon: .x,
                        role: .secondary,
                        identifier: "nuget.browse.searching.cancel"
                    ) {
                        controller.cancelSearch()
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(heading)
                .accessibilityIdentifier("nuget.browse.searching")
                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Results 2-Column Visual Studio Split

    private func resultsSplitView(
        sourceKey: String,
        query: String,
        packages: [NuGetSearchPackage],
        totalHits: UInt64
    ) -> some View {
        let activePackage = controller.selectedBrowsePackage ?? packages.first

        return NuGetSplitPane {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    MinkCrispText(
                        query.isEmpty
                            ? "\(packages.count) packages on \(sourceKey)"
                            : "\(packages.count) of \(totalHits) results on \(sourceKey)",
                        size: 11,
                        weight: .medium,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(MinkPalette.bar.color)
                .overlay(alignment: .bottom) {
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                }

                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(packages) { pkg in
                            browsePackageRow(pkg, isSelected: activePackage?.id == pkg.id)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Browse results from \(sourceKey)")
            .accessibilityIdentifier("nuget.browse.results")
        } right: {
            if let pkg = activePackage {
                browseDetailPane(pkg, sourceKey: sourceKey)
            } else {
                Color.clear
            }
        }
    }

    private func browsePackageRow(_ pkg: NuGetSearchPackage, isSelected: Bool) -> some View {
        let installedVersion = installedVersionForScope(packageID: pkg.packageID)
        let isPrerelease = pkg.latestVersion.contains("-")
        let hasNewerVersion: Bool = {
            guard let installedVersion, !pkg.latestVersion.isEmpty else { return false }
            return NuGetFormatters.compareVersions(pkg.latestVersion, installedVersion) == .orderedDescending
        }()
        let subtitle: String = {
            var parts: [String] = []
            if !pkg.authors.isEmpty { parts.append("by \(pkg.authors)") }
            if let dl = NuGetFormatters.formatDownloads(pkg.totalDownloads) {
                parts.append("\(dl) downloads")
            }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
            return pkg.description
        }()

        let rowAccessibilityLabel: String = {
            var parts = [pkg.packageID, pkg.latestVersion]
            if let installedVersion {
                parts.append("installed \(installedVersion)")
            }
            if !subtitle.isEmpty {
                parts.append(subtitle)
            }
            return parts.joined(separator: ", ")
        }()

        return NuGetSelectablePackageRow(
            isSelected: isSelected,
            accessibilityLabel: rowAccessibilityLabel,
            identifier: "nuget.browse.result.\(pkg.packageID)"
        ) {
            controller.selectBrowsePackage(id: pkg.packageID)
        } content: {
            HStack(spacing: 10) {
                NuGetPackageIcon(size: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        MinkCrispText(
                            pkg.packageID,
                            size: 13,
                            weight: .semibold,
                            color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                            lineLimit: 1,
                            truncationMode: .tail,
                            accessibilityHidden: true
                        )
                        if isPrerelease {
                            NuGetBadge(text: "Prerelease", tone: .warning)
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
                    if let installedVersion {
                        HStack(spacing: 3) {
                            MinkIcon(
                                .check,
                                size: 10.5,
                                accessibilityLabel: nil,
                                appliesBakedRotation: false,
                                tint: MinkPalette.pass.color
                            )
                            MinkCrispText(
                                installedVersion,
                                size: 11.5,
                                weight: .semibold,
                                color: MinkPalette.pass.color,
                                lineLimit: 1,
                                accessibilityHidden: true
                            )
                        }
                        if hasNewerVersion {
                            HStack(spacing: 2) {
                                MinkIcon(
                                    .arrowUp,
                                    size: 10,
                                    accessibilityLabel: nil,
                                    appliesBakedRotation: false,
                                    tint: MinkPalette.link.color
                                )
                                MinkCrispText(
                                    pkg.latestVersion,
                                    size: 10.5,
                                    weight: .semibold,
                                    color: MinkPalette.link.color,
                                    lineLimit: 1,
                                    accessibilityHidden: true
                                )
                            }
                        }
                    } else {
                        MinkCrispText(
                            pkg.latestVersion,
                            size: 12,
                            weight: .semibold,
                            color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                    }
                }
            }
        }
    }

    // MARK: - Right Detail & Action Pane

    private func browseDetailPane(_ pkg: NuGetSearchPackage, sourceKey: String) -> some View {
        let versions = pkg.availableVersions.isEmpty ? [pkg.latestVersion] : pkg.availableVersions
        let selectedVersion = controller.selectedBrowseVersion ?? pkg.latestVersion
        let isSolutionMode = controller.selectedProject == nil

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(alignment: .center, spacing: 12) {
                    NuGetPackageIcon(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            MinkCrispText(
                                pkg.packageID,
                                size: 18,
                                weight: .semibold,
                                color: MinkPalette.ink.color,
                                lineLimit: 1,
                                truncationMode: .tail
                            )
                            NuGetBadge(text: sourceKey, tone: .info)
                        }
                        if !pkg.authors.isEmpty {
                            MinkCrispText(
                                "by \(pkg.authors)",
                                size: 12,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Pinned Visual Studio Action Panel
                if isSolutionMode {
                    solutionActionPanel(pkg: pkg, versions: versions, selectedVersion: selectedVersion, sourceKey: sourceKey)
                } else if let project = controller.selectedProject {
                    singleProjectActionPanel(
                        pkg: pkg,
                        project: project,
                        versions: versions,
                        selectedVersion: selectedVersion,
                        sourceKey: sourceKey
                    )
                }

                // Description
                if !pkg.description.isEmpty {
                    MinkCrispText(
                        pkg.description,
                        size: 12.5,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }

                // Structured Metadata Grid
                VStack(alignment: .leading, spacing: 0) {
                    NuGetMetadataRow(label: "Version", value: selectedVersion)
                    if !pkg.authors.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        NuGetMetadataRow(label: "Author(s)", value: pkg.authors)
                    }
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    NuGetMetadataRow(label: "Source", value: sourceKey)
                    if let license = pkg.licenseExpression, !license.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        NuGetMetadataRow(label: "License", value: license)
                    }
                    if let downloads = NuGetFormatters.formatDownloads(pkg.totalDownloads) {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        NuGetMetadataRow(label: "Downloads", value: downloads)
                    }
                    if let projectURL = pkg.projectURL, !projectURL.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        NuGetMetadataRow(label: "Project URL", value: projectURL)
                    }
                    if let repoURL = pkg.repositoryURL, !repoURL.isEmpty {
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
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.browse.detail")
    }

    private func singleProjectActionPanel(
        pkg: NuGetSearchPackage,
        project: NuGetProjectItem,
        versions: [String],
        selectedVersion: String,
        sourceKey: String
    ) -> some View {
        let directRef = controller.referencesByProjectPath[project.path]?.directReferences.first {
            $0.packageID.caseInsensitiveCompare(pkg.packageID) == .orderedSame
        }
        let installedVersion = directRef.flatMap { $0.resolvedVersion ?? $0.declaredVersion }

        return VStack(alignment: .leading, spacing: 10) {
            // Row 1: Installed + Uninstall
            HStack(spacing: 10) {
                MinkCrispText("Installed:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                MinkCrispText(
                    installedVersion ?? (directRef != nil ? "Unresolved" : "Not installed"),
                    size: 13,
                    weight: installedVersion != nil ? .semibold : .regular,
                    color: directRef?.provenance == .unresolved
                        ? MinkPalette.fail.color
                        : (installedVersion != nil ? MinkPalette.ink.color : MinkPalette.sub.color),
                    lineLimit: 1
                )

                Spacer(minLength: 8)

                if let directRef, directRef.isEditableDirect {
                    NuGetActionButton(
                        title: "Uninstall",
                        icon: .trash2,
                        role: .destructive,
                        identifier: "nuget.browse.uninstall"
                    ) {
                        controller.requestRemove(packageID: pkg.packageID, projectPath: project.path)
                    }
                }
            }

            // Row 2: Compact Version dropdown + Install / Update / Downgrade
            HStack(spacing: 10) {
                MinkCrispText("Version:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                NuGetVersionDropdown(
                    selectedVersion: selectedVersion,
                    versions: versions,
                    latestStableVersion: pkg.latestVersion.contains("-") ? nil : pkg.latestVersion,
                    installedVersion: installedVersion,
                    onSelect: { version in
                        controller.selectBrowsePackage(id: pkg.packageID)
                        controller.selectBrowseVersion(version)
                    }
                )

                if let installedVersion {
                    let isSame = installedVersion.caseInsensitiveCompare(selectedVersion) == .orderedSame
                    let isDowngrade = NuGetFormatters.compareVersions(selectedVersion, installedVersion) == .orderedAscending
                    NuGetActionButton(
                        title: isSame ? "Installed" : (isDowngrade ? "Downgrade" : "Update"),
                        icon: isSame ? .check : .circleArrowUp,
                        role: .primary,
                        identifier: isSame ? "nuget.browse.install" : "nuget.browse.update",
                        isEnabled: !isSame && !selectedVersion.isEmpty
                    ) {
                        controller.requestUpdate(
                            packageID: pkg.packageID,
                            projectPath: project.path,
                            targetVersion: selectedVersion,
                            sourceKey: sourceKey
                        )
                    }
                } else {
                    NuGetActionButton(
                        title: "Install",
                        icon: .arrowDownToLine,
                        role: .primary,
                        identifier: "nuget.browse.install",
                        isEnabled: !selectedVersion.isEmpty
                    ) {
                        controller.requestInstall(
                            packageID: pkg.packageID,
                            version: selectedVersion,
                            destinationProjectPath: project.path
                        )
                    }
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
        pkg: NuGetSearchPackage,
        versions: [String],
        selectedVersion: String,
        sourceKey: String
    ) -> some View {
        let targetProjectPath = selectedSolutionProjectPath ?? controller.projects.first?.path
        let targetProject = controller.projects.first { $0.path == targetProjectPath }
        let directRef = targetProject.flatMap { proj in
            controller.referencesByProjectPath[proj.path]?.directReferences.first {
                $0.packageID.caseInsensitiveCompare(pkg.packageID) == .orderedSame
            }
        }
        let targetInstalled = directRef.flatMap { $0.resolvedVersion ?? $0.declaredVersion }

        return VStack(alignment: .leading, spacing: 10) {
            NuGetSolutionProjectTable(
                projects: controller.projects,
                packageID: pkg.packageID,
                referencesByProjectPath: controller.referencesByProjectPath,
                selectedProjectPath: targetProject?.path,
                targetVersion: selectedVersion,
                onSelectProject: { selectedSolutionProjectPath = $0 },
                onQuickInstall: { project, version in
                    controller.requestInstall(
                        packageID: pkg.packageID,
                        version: version,
                        destinationProjectPath: project.path
                    )
                },
                onQuickUpdate: { project, version in
                    controller.requestUpdate(
                        packageID: pkg.packageID,
                        projectPath: project.path,
                        targetVersion: version,
                        sourceKey: sourceKey
                    )
                },
                onQuickUninstall: { project in
                    controller.requestRemove(packageID: pkg.packageID, projectPath: project.path)
                }
            )

            HStack(spacing: 10) {
                MinkCrispText("Version:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .leading)

                NuGetVersionDropdown(
                    selectedVersion: selectedVersion,
                    versions: versions,
                    latestStableVersion: pkg.latestVersion.contains("-") ? nil : pkg.latestVersion,
                    installedVersion: targetInstalled,
                    onSelect: { version in
                        controller.selectBrowsePackage(id: pkg.packageID)
                        controller.selectBrowseVersion(version)
                    }
                )

                if let targetProject {
                    if let targetInstalled {
                        let isSame = targetInstalled.caseInsensitiveCompare(selectedVersion) == .orderedSame
                        let isDowngrade = NuGetFormatters.compareVersions(selectedVersion, targetInstalled) == .orderedAscending
                        NuGetActionButton(
                            title: isSame ? "Installed" : (isDowngrade ? "Downgrade" : "Update"),
                            role: .primary,
                            identifier: "nuget.browse.install",
                            isEnabled: !isSame && !selectedVersion.isEmpty
                        ) {
                            controller.requestUpdate(
                                packageID: pkg.packageID,
                                projectPath: targetProject.path,
                                targetVersion: selectedVersion,
                                sourceKey: sourceKey
                            )
                        }
                    } else {
                        NuGetActionButton(
                            title: "Install",
                            icon: .arrowDownToLine,
                            role: .primary,
                            identifier: "nuget.browse.install",
                            isEnabled: !selectedVersion.isEmpty
                        ) {
                            controller.requestInstall(
                                packageID: pkg.packageID,
                                version: selectedVersion,
                                destinationProjectPath: targetProject.path
                            )
                        }
                    }
                }

                Spacer(minLength: 4)

                if let targetProject, let directRef, directRef.isEditableDirect {
                    NuGetActionButton(
                        title: "Uninstall",
                        icon: .trash2,
                        role: .destructive,
                        identifier: "nuget.browse.uninstall"
                    ) {
                        controller.requestRemove(packageID: pkg.packageID, projectPath: targetProject.path)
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

    // MARK: - Compact Non-Result States

    private func emptyStateView(sourceKey: String, query: String) -> some View {
        NuGetEmptyCenterState(
            icon: .search,
            tone: .neutral,
            title: "No packages found",
            subtitle: query.isEmpty
                ? "\(sourceKey) returned no packages."
                : "No packages on \(sourceKey) matched “\(query)”.",
            identifier: "nuget.browse.state.empty"
        ) {
            NuGetActionButton(
                title: "Clear Search",
                role: .secondary,
                identifier: "nuget.browse.action.clearQuery"
            ) {
                controller.browseQuery = ""
                controller.browseSelectedSourceIfTrusted(query: "")
            }
        }
    }

    private func authFailedStateView(
        sourceKey: String,
        query: String,
        sanitizedURL: String,
        message: String
    ) -> some View {
        let detailText = sanitizedURL.isEmpty
            ? "\(message) (credentials stripped)"
            : "\(message) · \(sanitizedURL) (credentials stripped)"

        return NuGetEmptyCenterState(
            icon: .lockKeyhole,
            tone: .danger,
            title: "Authentication failed",
            subtitle: "\(sourceKey) rejected the stored credentials.",
            detail: detailText,
            identifier: "nuget.browse.state.authFailed"
        ) {
            NuGetActionButton(
                title: "Open NuGet.config",
                icon: .fileCode,
                role: .secondary,
                identifier: "nuget.browse.action.openConfig"
            ) {
                if let path = workspaceConfigPath {
                    onOpenFile?(path)
                } else {
                    controller.selectedSection = .sources
                }
            }
            NuGetActionButton(
                title: "Retry",
                icon: .refreshCw,
                role: .primary,
                identifier: "nuget.browse.action.retry"
            ) {
                controller.search(query: query)
            }
        }
    }

    private func cancelledStateView(sourceKey: String, query: String) -> some View {
        NuGetEmptyCenterState(
            icon: .x,
            tone: .neutral,
            title: "Search cancelled",
            subtitle: "Cancelled the search on \(sourceKey) before results completed.",
            identifier: "nuget.browse.state.cancelled"
        ) {
            NuGetActionButton(
                title: "Search Again",
                icon: .search,
                role: .primary,
                identifier: "nuget.browse.action.searchAgain"
            ) {
                controller.search(query: query)
            }
            NuGetActionButton(
                title: "Clear Search",
                role: .secondary,
                identifier: "nuget.browse.action.clearQuery"
            ) {
                controller.browseQuery = ""
                controller.browseSelectedSourceIfTrusted(query: "")
            }
        }
    }

    private func sourceUnavailableStateView(sourceKey: String, reason: String) -> some View {
        let displayKey = sourceKey.isEmpty ? "Selected source" : sourceKey
        return NuGetEmptyCenterState(
            icon: .triangleAlert,
            tone: .warning,
            title: "Source ‘\(displayKey)’ is disabled",
            subtitle: reason.isEmpty ? "Enable the source in NuGet.config or switch to another enabled feed." : reason,
            identifier: "nuget.browse.state.sourceUnavailable"
        ) {
            NuGetActionButton(
                title: "Package Sources",
                icon: .settings,
                role: .secondary,
                identifier: "nuget.browse.action.manageSources"
            ) {
                controller.selectedSection = .sources
            }
            if let fallback = fallbackEnabledSource {
                NuGetActionButton(
                    title: "Switch to \(fallback.key)",
                    role: .primary,
                    identifier: "nuget.browse.action.useFallbackSource"
                ) {
                    controller.selectedSourceKey = fallback.key
                    controller.browseSelectedSourceIfTrusted()
                }
            }
        }
    }

    private func errorStateView(sourceKey: String, query: String, message: String) -> some View {
        NuGetEmptyCenterState(
            icon: .circleX,
            tone: .danger,
            title: "Search failed on \(sourceKey)",
            subtitle: "The package source returned an error.",
            detail: message,
            identifier: "nuget.browse.state.error"
        ) {
            NuGetActionButton(
                title: "Retry",
                icon: .refreshCw,
                role: .primary,
                identifier: "nuget.browse.action.retry"
            ) {
                controller.search(query: query)
            }
        }
    }

    // MARK: - Helpers

    private func installedVersionForScope(packageID: String) -> String? {
        if let project = controller.selectedProject {
            return controller.referencesByProjectPath[project.path]?.directReferences
                .first { $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame }
                .flatMap { $0.resolvedVersion ?? $0.declaredVersion }
        }
        for project in controller.projects {
            if let version = controller.referencesByProjectPath[project.path]?.directReferences
                .first(where: { $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame })
                .flatMap({ $0.resolvedVersion ?? $0.declaredVersion }) {
                return version
            }
        }
        return nil
    }
}
