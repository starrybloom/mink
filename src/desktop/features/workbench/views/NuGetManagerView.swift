import MinkDesignSystem
import SwiftUI

/// Top-level Visual Studio for Windows–fidelity NuGet Package Manager host:
/// Row 1: Underline tabs (Browse, Installed, Updates, Consolidate) + right
///        title-selector menu (`Manage Packages for Solution` /
///        `NuGet Package Manager: <Project>`).
/// Row 2: Search box, Refresh, `Include prerelease`, contextual action on the
///        left; `Package source:` + dropdown + gear on the right.
@MainActor
public struct NuGetManagerView: View {
    @Bindable private var controller: NuGetController
    public let onRestorePackages: (() -> Void)?
    public let onOpenFile: ((String) -> Void)?
    let initialDetailTab: NuGetDetailTab

    @State private var previousPackageSection: NuGetSection = .installed
    @State private var lastObservedBrowseQuery: String?

    public init(
        controller: NuGetController,
        onRestorePackages: (() -> Void)? = nil,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onRestorePackages = onRestorePackages
        self.onOpenFile = onOpenFile
        self.initialDetailTab = .details
    }

    init(
        controller: NuGetController,
        onRestorePackages: (() -> Void)? = nil,
        onOpenFile: ((String) -> Void)? = nil,
        initialDetailTab: NuGetDetailTab
    ) {
        self.controller = controller
        self.onRestorePackages = onRestorePackages
        self.onOpenFile = onOpenFile
        self.initialDetailTab = initialDetailTab
    }

    private var hasUnresolvedInstalledVersion: Bool {
        controller.directReferences.contains { $0.provenance == .unresolved }
    }

    private var availableUpdatesCount: Int {
        controller.updateCheckReport?.updateAvailableItems.count ?? 0
    }

    private var consolidateDriftCount: Int {
        NuGetConsolidateCalculator.driftEntries(in: controller).count
    }

    private var availableSources: [NuGetPackageSource] {
        (controller.sourcesReport?.sources ?? [])
            .filter { $0.status == .enabled || $0.status == .disabled }
            .sorted { ($0.priority ?? Int.max) < ($1.priority ?? Int.max) }
    }

    private var activeSourceKey: String {
        controller.selectedSourceKey ?? availableSources.first?.key ?? "No source"
    }

    private var malformedCount: Int {
        controller.sourcesReport?.malformedEntries.count ?? 0
    }

    private var isBrowseSearching: Bool {
        if case .searching = controller.browseState { return true }
        return false
    }

    private var isSelectedProjectEmpty: Bool {
        guard controller.selectedProjectPath != nil else { return false }
        if let error = controller.selectedReferencesReport?.error, !error.isEmpty {
            return false
        }
        return controller.isSelectedProjectEmpty && controller.transitiveDependencies.isEmpty
    }

    private var browseDebounceKey: String {
        "\(controller.selectedSection.rawValue)::\(controller.browseQuery)"
    }

    public var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    headerTabRow
                    headerSearchRow
                }
                .background(MinkPalette.bar.color)
                .overlay(alignment: .bottom) {
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                }

                activeSectionView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MinkPalette.canvas.color)

            NuGetSheetsView(controller: controller, onOpenFile: onOpenFile)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MinkPalette.canvas.color)
        .onChange(of: controller.selectedSection) { oldValue, newValue in
            if oldValue != .sources {
                previousPackageSection = oldValue
            }
            if newValue == .browse, case .idle = controller.browseState {
                controller.browseSelectedSourceIfTrusted()
            }
        }
        .onChange(of: controller.includePrerelease) { _, _ in
            if controller.selectedSection == .browse {
                controller.browseSelectedSourceIfTrusted()
            }
        }
        .task(id: browseDebounceKey) {
            guard controller.selectedSection == .browse else { return }
            let currentQuery = controller.browseQuery
            if lastObservedBrowseQuery == nil {
                lastObservedBrowseQuery = currentQuery
                return
            }
            guard currentQuery != lastObservedBrowseQuery else { return }
            lastObservedBrowseQuery = currentQuery
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, controller.selectedSection == .browse else { return }
            controller.search(query: currentQuery)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.manager")
    }

    // MARK: - Header Row 1: Visual Studio Tabs + Right Title Selector

    private var headerTabRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 18) {
                vsTabButton(
                    title: "Browse",
                    section: .browse,
                    showsWarningTriangle: false,
                    countBadge: nil,
                    identifier: "nuget.tab.browse"
                )
                vsTabButton(
                    title: "Installed",
                    section: .installed,
                    showsWarningTriangle: hasUnresolvedInstalledVersion,
                    countBadge: nil,
                    identifier: "nuget.tab.installed"
                )
                vsTabButton(
                    title: "Updates",
                    section: .updates,
                    showsWarningTriangle: false,
                    countBadge: availableUpdatesCount > 0 ? availableUpdatesCount : nil,
                    identifier: "nuget.tab.updates"
                )
                vsTabButton(
                    title: "Consolidate",
                    section: .consolidate,
                    showsWarningTriangle: false,
                    countBadge: consolidateDriftCount > 0 ? consolidateDriftCount : nil,
                    identifier: "nuget.tab.consolidate"
                )
            }

            Spacer(minLength: 12)

            titleScopeMenu
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
    }

    private func vsTabButton(
        title: String,
        section: NuGetSection,
        showsWarningTriangle: Bool,
        countBadge: Int?,
        identifier: String
    ) -> some View {
        let isActive = controller.selectedSection == section
        let accessLabel: String = {
            if let countBadge { return "\(title), \(countBadge)" }
            if showsWarningTriangle { return "\(title), warnings" }
            return title
        }()

        return Button {
            controller.selectedSection = section
            if section == .browse, case .idle = controller.browseState {
                controller.browseSelectedSourceIfTrusted()
            }
        } label: {
            VStack(spacing: 4) {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    MinkCrispText(
                        title,
                        size: 13.5,
                        weight: isActive ? .semibold : .regular,
                        color: isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )

                    if showsWarningTriangle {
                        MinkIcon(
                            .triangleAlert,
                            size: 12,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.warn.color
                        )
                        .accessibilityHidden(true)
                    }

                    if let countBadge {
                        MinkCrispText(
                            "\(countBadge)",
                            size: 10.5,
                            weight: .semibold,
                            color: MinkPalette.onPrimary.color,
                            horizontalAlignment: .center,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16, maxHeight: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(MinkPalette.dialogPrimaryButtonFill.color)
                        )
                    }
                }
                Rectangle()
                    .fill(isActive ? MinkPalette.link.color : Color.clear)
                    .frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessLabel)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var titleScopeMenu: some View {
        let titleText: String = {
            if let project = controller.selectedProject {
                return "NuGet Package Manager: \(project.name)"
            }
            return "Manage Packages for Solution"
        }()

        return Menu {
            Button {
                controller.selectedProjectPath = nil
            } label: {
                Text(controller.selectedProjectPath == nil
                    ? "✓ Manage Packages for Solution (All Projects)"
                    : "Manage Packages for Solution (All Projects)")
            }

            if !controller.projects.isEmpty {
                Divider()
                ForEach(controller.projects) { project in
                    let isSelected = controller.selectedProjectPath == project.path
                    Button {
                        controller.selectedProjectPath = project.path
                        if controller.referencesByProjectPath[project.path] == nil {
                            controller.loadReferencesOffline(forProjectPath: project.path)
                        }
                    } label: {
                        Text(isSelected ? "✓ \(project.name)" : project.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(titleText)
                    .font(MinkTypography.font(size: 15, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                MinkIcon(
                    .chevronDown,
                    size: 11,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(titleText)
        .accessibilityIdentifier("nuget.header.projectSelector")
        .help("Switch between Manage Packages for Solution and a single project")
    }

    // MARK: - Header Row 2: Search + Refresh + Include Prerelease + Contextual Action | Package Source + Gear

    private var headerSearchRow: some View {
        let isBrowse = controller.selectedSection == .browse
        let isSources = controller.selectedSection == .sources
        let queryBinding = isBrowse ? $controller.browseQuery : $controller.filterQuery
        let currentQuery = isBrowse ? controller.browseQuery : controller.filterQuery
        let placeholder = isBrowse ? "Search (⌘L)" : "Search packages…"

        return HStack(spacing: 8) {
            if !isSources {
                // Search Box
                HStack(spacing: 6) {
                    TextField(placeholder, text: queryBinding)
                        .textFieldStyle(.plain)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .onSubmit {
                            if isBrowse {
                                lastObservedBrowseQuery = controller.browseQuery
                                controller.search(query: controller.browseQuery)
                            }
                        }
                        .accessibilityIdentifier("nuget.searchField")

                    if isBrowse && isBrowseSearching {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.72)
                            .accessibilityHidden(true)
                    }

                    if !currentQuery.isEmpty {
                        Button {
                            if isBrowse {
                                controller.browseQuery = ""
                                lastObservedBrowseQuery = ""
                                controller.browseSelectedSourceIfTrusted(query: "")
                            } else {
                                controller.filterQuery = ""
                            }
                        } label: {
                            MinkIcon(
                                .x,
                                size: 11.5,
                                accessibilityLabel: nil,
                                appliesBakedRotation: false,
                                tint: MinkPalette.sub.color
                            )
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("nuget.searchClear")
                    }

                    MinkIcon(
                        .search,
                        size: 12.5,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.sub.color
                    )
                    .accessibilityHidden(true)
                }
                .padding(.horizontal, 8)
                .frame(minWidth: 220, idealWidth: 290, maxWidth: 330)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.controlFace.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                )

                // Refresh icon button right beside search box
                refreshButton

                // Include prerelease checkbox right beside Refresh
                Toggle(isOn: $controller.includePrerelease) {
                    MinkCrispText(
                        "Include prerelease",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                }
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("nuget.header.includePrerelease")

                // Contextual action right beside checkbox
                contextualActions
            }

            Spacer(minLength: 8)

            // Right side: Package source label + dropdown + gear
            HStack(spacing: 6) {
                MinkCrispText(
                    "Package source:",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )

                packageSourceMenu

                NuGetIconButton(
                    icon: .settings,
                    label: malformedCount > 0
                        ? "Package Sources, \(malformedCount) malformed"
                        : "Package Sources",
                    identifier: "nuget.header.sourcesGear",
                    isActive: controller.selectedSection == .sources,
                    showsAlertDot: malformedCount > 0,
                    helpText: "Configure and inspect package sources"
                ) {
                    if controller.selectedSection == .sources {
                        controller.selectedSection = previousPackageSection
                    } else {
                        previousPackageSection = controller.selectedSection
                        controller.selectedSection = .sources
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
    }

    @ViewBuilder
    private var refreshButton: some View {
        switch controller.selectedSection {
        case .browse:
            if isBrowseSearching {
                NuGetActionButton(
                    title: "Cancel",
                    icon: .x,
                    role: .secondary,
                    identifier: "nuget.browse.cancelSearch",
                    compact: true,
                    helpText: "Cancel in-progress package search"
                ) {
                    controller.cancelSearch()
                }
            } else {
                NuGetIconButton(
                    icon: .refreshCw,
                    label: "Refresh source",
                    identifier: "nuget.browse.refresh",
                    helpText: "Reload sources and refresh package list"
                ) {
                    controller.loadSourcesOffline()
                    controller.browseSelectedSourceIfTrusted()
                }
            }

        case .installed:
            NuGetIconButton(
                icon: .refreshCw,
                label: "Refresh installed packages",
                identifier: "nuget.installed.refresh",
                helpText: "Re-inspect project references offline"
            ) {
                if let projectPath = controller.selectedProjectPath {
                    controller.loadReferencesOffline(forProjectPath: projectPath)
                } else {
                    for project in controller.projects {
                        controller.loadReferencesOffline(forProjectPath: project.path)
                    }
                }
            }

        case .updates:
            NuGetIconButton(
                icon: .refreshCw,
                label: "Check for Updates",
                identifier: "nuget.updates.refresh",
                isEnabled: !controller.isCheckingUpdates,
                helpText: "Check enabled feeds for newer versions"
            ) {
                controller.checkForUpdates()
            }

        case .consolidate:
            NuGetIconButton(
                icon: .refreshCw,
                label: "Refresh version drift",
                identifier: "nuget.consolidate.refresh",
                helpText: "Re-inspect all workspace projects offline"
            ) {
                for project in controller.projects {
                    controller.loadReferencesOffline(forProjectPath: project.path)
                }
            }

        case .sources:
            EmptyView()
        }
    }

    @ViewBuilder
    private var contextualActions: some View {
        switch controller.selectedSection {
        case .installed:
            NuGetActionButton(
                title: "Restore",
                icon: .arrowDownToLine,
                role: .secondary,
                identifier: "nuget.installed.restore",
                isEnabled: !isSelectedProjectEmpty,
                compact: true,
                helpText: "Restore packages"
            ) {
                onRestorePackages?()
            }

        case .updates:
            HStack(spacing: 6) {
                if controller.isCheckingUpdates {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.8)
                        .accessibilityHidden(true)
                }
                NuGetActionButton(
                    title: controller.isCheckingUpdates ? "Checking…" : "Check for Updates",
                    icon: .refreshCw,
                    role: .secondary,
                    identifier: "nuget.updates.check",
                    isEnabled: !controller.isCheckingUpdates,
                    compact: true,
                    helpText: "Check enabled feeds for newer versions without modifying project files"
                ) {
                    controller.checkForUpdates()
                }
            }

        case .browse, .consolidate, .sources:
            EmptyView()
        }
    }

    private var packageSourceMenu: some View {
        Menu {
            ForEach(availableSources) { source in
                let isSelected = controller.selectedSourceKey == source.key
                let label = source.status == .disabled ? "\(source.key) (disabled)" : source.key
                Button {
                    controller.selectedSourceKey = source.key
                    if controller.selectedSection == .browse {
                        controller.browseSelectedSourceIfTrusted()
                    }
                } label: {
                    Text(isSelected ? "✓ \(label)" : label)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(activeSourceKey)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                MinkIcon(
                    .chevronDown,
                    size: 10.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(minWidth: 144, maxWidth: 190, minHeight: 26, maxHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.controlFace.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Package source: \(activeSourceKey)")
        .accessibilityIdentifier("nuget.header.sourceSelector")
        .help("Select active package source")
    }

    // MARK: - Active section router

    @ViewBuilder
    private var activeSectionView: some View {
        switch controller.selectedSection {
        case .sources:
            NuGetSourcesView(
                controller: controller,
                onOpenFile: onOpenFile,
                onDone: { controller.selectedSection = previousPackageSection }
            )
        case .installed:
            NuGetInstalledView(
                controller: controller,
                onRestorePackages: onRestorePackages,
                onOpenFile: onOpenFile
            )
        case .browse:
            NuGetBrowseView(
                controller: controller,
                onOpenFile: onOpenFile,
                initialDetailTab: initialDetailTab
            )
        case .updates:
            NuGetUpdatesView(controller: controller, onOpenFile: onOpenFile)
        case .consolidate:
            NuGetConsolidateView(controller: controller, onOpenFile: onOpenFile)
        }
    }
}

// MARK: - Consolidate 2-column Visual Studio split view

@MainActor
private struct NuGetConsolidateView: View {
    @Bindable var controller: NuGetController
    let onOpenFile: ((String) -> Void)?

    @State private var selectedPackageID: String?
    @State private var selectedVersionByPackage: [String: String] = [:]

    private var entries: [NuGetConsolidateEntry] {
        let all = NuGetConsolidateCalculator.driftEntries(in: controller)
        let trimmed = controller.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.packageID.localizedCaseInsensitiveContains(trimmed)
                || ($0.authors?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    private var activeEntry: NuGetConsolidateEntry? {
        if let selectedPackageID,
           let match = entries.first(where: { $0.packageID == selectedPackageID }) {
            return match
        }
        return entries.first
    }

    var body: some View {
        Group {
            if entries.isEmpty {
                NuGetEmptyCenterState(
                    icon: .circleCheck,
                    tone: .success,
                    title: "No version drift across projects",
                    subtitle: "Every package referenced by multiple workspace projects uses the same version.",
                    identifier: "nuget.consolidate"
                )
            } else {
                NuGetSplitPane {
                    leftDriftList
                } right: {
                    if let entry = activeEntry {
                        consolidateDetailPane(entry)
                    } else {
                        Color.clear
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Consolidate")
                .accessibilityIdentifier("nuget.consolidate")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
    }

    private var leftDriftList: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entries) { entry in
                    let isSelected = activeEntry?.packageID == entry.packageID
                    let versions = mergedVersions(for: entry)
                    let highestVersion = versions.first ?? entry.distinctVersions.first ?? ""
                    let meta = controller.resolvedMetadata(forPackageID: entry.packageID, version: highestVersion)
                    let cached = controller.cachedMetadata(forPackageID: entry.packageID)
                    let descriptionText = meta?.description
                        ?? cached?.description
                        ?? "\(entry.distinctVersions.count) versions (\(entry.distinctVersions.joined(separator: ", "))) across \(entry.projectVersions.count) projects"

                    NuGetPackageListRow(
                        packageID: entry.packageID,
                        ownersOrAuthors: meta?.owners ?? cached?.owners ?? entry.authors,
                        downloadsText: NuGetFormatters.formatDownloads(cached?.totalDownloads),
                        verified: cached?.verified ?? false,
                        descriptionText: descriptionText,
                        localIconPath: meta?.iconPath,
                        iconURL: cached?.iconURL,
                        iconBadge: .installedUpToDate,
                        isPrerelease: NuGetFormatters.isPrerelease(highestVersion),
                        provenancePill: ("\(entry.distinctVersions.count) versions", .warning),
                        trailingVersion: .single(highestVersion),
                        isSelected: isSelected,
                        accessibilityLabel: "\(entry.packageID), \(entry.distinctVersions.joined(separator: ", ")) across \(entry.projectVersions.count) projects",
                        identifier: "nuget.consolidate.package.\(entry.packageID)"
                    ) {
                        selectedPackageID = entry.packageID
                    }
                }
            }
        }
    }

    private func consolidateDetailPane(_ entry: NuGetConsolidateEntry) -> some View {
        let versions = mergedVersions(for: entry)
        let targetVersion = selectedVersionByPackage[entry.packageID] ?? versions.first ?? ""
        let sourceKey = controller.cachedMetadata(forPackageID: entry.packageID)?.sourceKey
            ?? controller.selectedSourceKey
            ?? "nuget.org"

        return NuGetPackageDetailView(
            controller: controller,
            surface: .consolidate,
            packageID: entry.packageID,
            sourceKey: sourceKey,
            versions: versions,
            selectedVersion: targetVersion,
            latestStableVersion: versions.first(where: { !NuGetFormatters.isPrerelease($0) }),
            browsePackage: controller.cachedMetadata(forPackageID: entry.packageID),
            forceSolutionTable: true,
            onSelectVersion: { selectedVersionByPackage[entry.packageID] = $0 },
            onOpenFile: onOpenFile
        )
    }

    private func mergedVersions(for entry: NuGetConsolidateEntry) -> [String] {
        var result: [String] = []
        for version in entry.distinctVersions + controller.knownVersions(forPackageID: entry.packageID) {
            if !version.isEmpty,
               version != "Unresolved",
               !result.contains(where: { $0.caseInsensitiveCompare(version) == .orderedSame }) {
                result.append(version)
            }
        }
        return result.sorted { NuGetFormatters.compareVersions($0, $1) == .orderedDescending }
    }
}
