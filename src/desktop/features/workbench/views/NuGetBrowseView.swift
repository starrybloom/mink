import MinkDesignSystem
import SwiftUI

/// #102 Visual Studio for Windows–fidelity Browse view:
/// auto-loads packages on trusted workspaces, shows rich VS package rows with
/// icons, verified checkmarks, owners, downloads, descriptions, and green ✓ /
/// blue ↑ overlays, paired with the shared `NuGetPackageDetailView`.
@MainActor
public struct NuGetBrowseView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?
    let initialDetailTab: NuGetDetailTab

    public init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
        self.initialDetailTab = .details
    }

    init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil,
        initialDetailTab: NuGetDetailTab
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
        self.initialDetailTab = initialDetailTab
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
            case let .results(sourceKey, _, packages, _):
                resultsSplitView(sourceKey: sourceKey, packages: packages)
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
                        HStack(spacing: 11) {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(MinkPalette.controlFace.color)
                                .frame(width: 32, height: 32)
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.controlFace.color)
                                    .frame(width: 185, height: 11)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.controlFace.color.opacity(0.6))
                                    .frame(width: 240, height: 9)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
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
        packages: [NuGetSearchPackage]
    ) -> some View {
        let activePackage = controller.selectedBrowsePackage ?? packages.first

        return NuGetSplitPane {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(packages) { pkg in
                        browsePackageRow(pkg, isSelected: activePackage?.id == pkg.id)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Browse results from \(sourceKey)")
            .accessibilityIdentifier("nuget.browse.results")
        } right: {
            if let pkg = activePackage {
                let versions = pkg.availableVersions.isEmpty ? [pkg.latestVersion] : pkg.availableVersions
                let selectedVersion = controller.selectedBrowseVersion ?? pkg.latestVersion
                NuGetPackageDetailView(
                    controller: controller,
                    surface: .browse,
                    packageID: pkg.packageID,
                    sourceKey: sourceKey,
                    versions: versions,
                    selectedVersion: selectedVersion,
                    latestStableVersion: pkg.latestVersion.contains("-") ? nil : pkg.latestVersion,
                    browsePackage: pkg,
                    initialDetailTab: initialDetailTab,
                    onSelectVersion: { version in
                        controller.selectBrowsePackage(id: pkg.packageID)
                        controller.selectBrowseVersion(version)
                    },
                    onOpenFile: onOpenFile
                )
            } else {
                Color.clear
            }
        }
    }

    private func browsePackageRow(_ pkg: NuGetSearchPackage, isSelected: Bool) -> some View {
        let installedVersion = installedVersionForScope(packageID: pkg.packageID)
        let isPrerelease = NuGetFormatters.isPrerelease(pkg.latestVersion)
        let hasNewerVersion: Bool = {
            guard let installedVersion, !pkg.latestVersion.isEmpty else { return false }
            return NuGetFormatters.compareVersions(pkg.latestVersion, installedVersion) == .orderedDescending
        }()
        let iconBadge: NuGetPackageIconBadge = {
            if installedVersion == nil { return .none }
            return hasNewerVersion ? .updateAvailable : .installedUpToDate
        }()
        let ownersOrAuthors = pkg.owners.isEmpty ? pkg.authors : pkg.owners
        let downloadsText = NuGetFormatters.formatDownloads(pkg.totalDownloads)
        let offlineMeta = controller.resolvedMetadata(forPackageID: pkg.packageID, version: pkg.latestVersion)

        let trailingVersion: NuGetRowTrailingVersion = {
            if let installedVersion, hasNewerVersion {
                return .stacked(installed: installedVersion, latest: pkg.latestVersion)
            }
            return .single(pkg.latestVersion)
        }()

        let rowAccessibilityLabel: String = {
            var parts = [pkg.packageID, pkg.latestVersion]
            if let installedVersion {
                parts.append("installed \(installedVersion)")
            }
            if !ownersOrAuthors.isEmpty {
                parts.append("by \(ownersOrAuthors)")
            }
            if let downloadsText {
                parts.append("\(downloadsText) downloads")
            }
            if !pkg.description.isEmpty {
                parts.append(pkg.description)
            }
            return parts.joined(separator: ", ")
        }()

        return NuGetPackageListRow(
            packageID: pkg.packageID,
            ownersOrAuthors: ownersOrAuthors.isEmpty ? nil : ownersOrAuthors,
            downloadsText: downloadsText,
            verified: pkg.verified,
            descriptionText: pkg.description.isEmpty ? offlineMeta?.description : pkg.description,
            localIconPath: offlineMeta?.iconPath,
            iconURL: pkg.iconURL,
            iconBadge: iconBadge,
            isPrerelease: isPrerelease,
            provenancePill: nil,
            trailingVersion: trailingVersion,
            isSelected: isSelected,
            accessibilityLabel: rowAccessibilityLabel,
            identifier: "nuget.browse.result.\(pkg.packageID)"
        ) {
            controller.selectBrowsePackage(id: pkg.packageID)
        }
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
