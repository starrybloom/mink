import MinkDesignSystem
import SwiftUI

/// Top-level Visual Studio-style NuGet Package Manager host with a single
/// cohesive top chrome (tabs, project scope, package source selector, gear,
/// search/filter bar) and the modal sheet overlay from `NuGetSheetsView`.
@MainActor
public struct NuGetManagerView: View {
    @Bindable private var controller: NuGetController
    public let onRestorePackages: (() -> Void)?
    public let onOpenFile: ((String) -> Void)?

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
    }

    private var installedCount: Int {
        controller.installedPackageGroups.count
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
                headerTabRow
                if controller.selectedSection != .sources {
                    headerSearchRow
                }
                activeSectionView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MinkPalette.canvas.color)

            NuGetSheetsView(controller: controller)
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

    // MARK: - Header Row 1: Visual Studio Tabs + Project Scope + Package Source + Gear

    private var headerTabRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) {
                vsTabButton(
                    title: "Browse",
                    section: .browse,
                    badge: nil,
                    badgeTone: .neutral,
                    identifier: "nuget.tab.browse"
                )
                vsTabButton(
                    title: "Installed",
                    section: .installed,
                    badge: "\(installedCount)",
                    badgeTone: .neutral,
                    identifier: "nuget.tab.installed"
                )
                vsTabButton(
                    title: "Updates",
                    section: .updates,
                    badge: availableUpdatesCount > 0 ? "\(availableUpdatesCount)" : nil,
                    badgeTone: .info,
                    identifier: "nuget.tab.updates"
                )
                vsTabButton(
                    title: "Consolidate",
                    section: .consolidate,
                    badge: consolidateDriftCount > 0 ? "\(consolidateDriftCount)" : nil,
                    badgeTone: .warning,
                    identifier: "nuget.tab.consolidate"
                )
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                projectScopeMenu

                HStack(spacing: 5) {
                    MinkCrispText(
                        "Package source:",
                        size: 11.5,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    packageSourceMenu
                }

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
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }

    private func vsTabButton(
        title: String,
        section: NuGetSection,
        badge: String?,
        badgeTone: NuGetTone,
        identifier: String
    ) -> some View {
        let isActive = controller.selectedSection == section
        return Button {
            controller.selectedSection = section
            if section == .browse, case .idle = controller.browseState {
                controller.browseSelectedSourceIfTrusted()
            }
        } label: {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    MinkCrispText(
                        title,
                        size: 12.5,
                        weight: isActive ? .semibold : .medium,
                        color: isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    if let badge {
                        MinkCrispText(
                            badge,
                            size: 10.5,
                            weight: .semibold,
                            color: badgeTone == .neutral ? MinkPalette.sub.color : badgeTone.foreground,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(
                            Capsule()
                                .fill(badgeTone == .neutral ? MinkPalette.controlFace.color : badgeTone.background)
                        )
                    }
                }
                .padding(.horizontal, 10)
                Spacer(minLength: 0)
                Rectangle()
                    .fill(isActive ? MinkPalette.link.color : Color.clear)
                    .frame(height: 2)
            }
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var projectScopeMenu: some View {
        let currentLabel = controller.selectedProject?.name ?? "All Projects"
        return Menu {
            Button {
                controller.selectedProjectPath = nil
            } label: {
                Text(controller.selectedProjectPath == nil ? "✓ All Projects" : "All Projects")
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
            HStack(spacing: 5) {
                MinkIcon(
                    controller.selectedProject == nil ? .boxes : .box,
                    size: 12,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: controller.selectedProject == nil
                        ? MinkPalette.iconSolution.color
                        : MinkPalette.iconProject.color
                )
                .accessibilityHidden(true)

                MinkCrispText(
                    currentLabel,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )

                MinkIcon(
                    .chevronDown,
                    size: 10.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.controlFace.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Project scope: \(currentLabel)")
        .accessibilityIdentifier("nuget.header.projectSelector")
        .help("Switch between Solution-level (All Projects) and a single project")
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
            HStack(spacing: 5) {
                MinkCrispText(
                    activeSourceKey,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                MinkIcon(
                    .chevronDown,
                    size: 10.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 110, maxWidth: 180, minHeight: 25, maxHeight: 25)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.controlFace.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Package source: \(activeSourceKey)")
        .accessibilityIdentifier("nuget.header.sourceSelector")
        .help("Select active package source")
    }

    // MARK: - Header Row 2: Visual Studio Search & Filter Bar

    private var headerSearchRow: some View {
        let isBrowse = controller.selectedSection == .browse
        let queryBinding = isBrowse ? $controller.browseQuery : $controller.filterQuery
        let currentQuery = isBrowse ? controller.browseQuery : controller.filterQuery
        let placeholder = isBrowse
            ? "Search \(activeSourceKey)…"
            : "Filter packages…"

        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                MinkIcon(
                    .search,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)

                TextField(placeholder, text: queryBinding)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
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
                        .scaleEffect(0.75)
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
                            size: 12,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier("nuget.searchClear")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .frame(maxWidth: 440)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.filterFieldBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )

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

            Spacer(minLength: 8)

            contextualActions
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(MinkPalette.canvas.color)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }

    @ViewBuilder
    private var contextualActions: some View {
        switch controller.selectedSection {
        case .browse:
            if isBrowseSearching {
                NuGetActionButton(
                    title: "Cancel",
                    icon: .x,
                    role: .secondary,
                    identifier: "nuget.browse.cancelSearch",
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
            HStack(spacing: 6) {
                NuGetActionButton(
                    title: "Restore",
                    icon: .arrowDownToLine,
                    role: .secondary,
                    identifier: "nuget.installed.restore",
                    isEnabled: !isSelectedProjectEmpty,
                    helpText: "Restore packages"
                ) {
                    onRestorePackages?()
                }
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
            }

        case .updates:
            HStack(spacing: 6) {
                if controller.isCheckingUpdates {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
                NuGetActionButton(
                    title: controller.isCheckingUpdates ? "Checking…" : "Check for Updates",
                    icon: .refreshCw,
                    role: .primary,
                    identifier: "nuget.updates.check",
                    isEnabled: !controller.isCheckingUpdates,
                    helpText: "Check enabled feeds for newer versions without modifying project files"
                ) {
                    controller.checkForUpdates()
                }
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
            NuGetBrowseView(controller: controller, onOpenFile: onOpenFile)
        case .updates:
            NuGetUpdatesView(controller: controller, onOpenFile: onOpenFile)
        case .consolidate:
            NuGetConsolidateView(controller: controller)
        }
    }
}

// MARK: - Consolidate 2-column Visual Studio split view

@MainActor
private struct NuGetConsolidateView: View {
    @Bindable var controller: NuGetController
    @State private var selectedPackageID: String?
    @State private var selectedVersionByPackage: [String: String] = [:]
    @State private var selectedTargetProjectPath: String?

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
                    let versionRange = entry.distinctVersions.joined(separator: ", ")
                    NuGetSelectablePackageRow(
                        isSelected: isSelected,
                        accessibilityLabel: "\(entry.packageID), \(entry.distinctVersions.count) versions across \(entry.projectVersions.count) projects",
                        identifier: "nuget.consolidate.package.\(entry.packageID)"
                    ) {
                        selectedPackageID = entry.packageID
                    } content: {
                        HStack(spacing: 10) {
                            NuGetPackageIcon(size: 28)

                            VStack(alignment: .leading, spacing: 2) {
                                MinkCrispText(
                                    entry.packageID,
                                    size: 13,
                                    weight: .semibold,
                                    color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                                    lineLimit: 1,
                                    truncationMode: .tail,
                                    accessibilityHidden: true
                                )
                                MinkCrispText(
                                    "\(entry.distinctVersions.count) versions across \(entry.projectVersions.count) projects",
                                    size: 11,
                                    weight: .regular,
                                    color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                                    lineLimit: 1,
                                    accessibilityHidden: true
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            NuGetBadge(text: versionRange, tone: .warning)
                        }
                    }
                }
            }
        }
    }

    private func consolidateDetailPane(_ entry: NuGetConsolidateEntry) -> some View {
        let versions = mergedVersions(for: entry)
        let targetVersion = selectedVersionByPackage[entry.packageID] ?? versions.first ?? ""
        let targetProjectPath = selectedTargetProjectPath
            ?? entry.projectVersions.first?.projectPath
            ?? controller.projects.first?.path
        let targetProject = controller.projects.first { $0.path == targetProjectPath }
        let sourceKey = controller.selectedSourceKey ?? "nuget.org"

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(alignment: .center, spacing: 12) {
                    NuGetPackageIcon(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            MinkCrispText(
                                entry.packageID,
                                size: 18,
                                weight: .semibold,
                                color: MinkPalette.ink.color,
                                lineLimit: 1
                            )
                            NuGetBadge(text: "\(entry.distinctVersions.count) versions", tone: .warning)
                        }
                        if let authors = entry.authors, !authors.isEmpty {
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

                // VS Consolidate Action Panel with Project Table
                VStack(alignment: .leading, spacing: 10) {
                    NuGetSolutionProjectTable(
                        projects: controller.projects,
                        packageID: entry.packageID,
                        referencesByProjectPath: controller.referencesByProjectPath,
                        selectedProjectPath: targetProject?.path,
                        targetVersion: targetVersion,
                        onSelectProject: { selectedTargetProjectPath = $0 },
                        onQuickInstall: { project, version in
                            controller.requestInstall(
                                packageID: entry.packageID,
                                version: version,
                                destinationProjectPath: project.path
                            )
                        },
                        onQuickUpdate: { project, version in
                            controller.requestUpdate(
                                packageID: entry.packageID,
                                projectPath: project.path,
                                targetVersion: version,
                                sourceKey: sourceKey
                            )
                        },
                        onQuickUninstall: { project in
                            controller.requestRemove(packageID: entry.packageID, projectPath: project.path)
                        }
                    )

                    HStack(spacing: 10) {
                        MinkCrispText("Version:", size: 12, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                            .frame(width: 72, alignment: .leading)

                        NuGetVersionDropdown(
                            selectedVersion: targetVersion,
                            versions: versions,
                            onSelect: { selectedVersionByPackage[entry.packageID] = $0 }
                        )

                        if let project = targetProject, !targetVersion.isEmpty {
                            let existing = controller.referencesByProjectPath[project.path]?.directReferences.first {
                                $0.packageID.caseInsensitiveCompare(entry.packageID) == .orderedSame
                            }
                            NuGetActionButton(
                                title: existing != nil ? "Update" : "Install",
                                role: .primary,
                                identifier: "nuget.consolidate.update.\(entry.packageID)",
                                isEnabled: existing.flatMap { $0.resolvedVersion ?? $0.declaredVersion } != targetVersion
                            ) {
                                if existing != nil {
                                    controller.requestUpdate(
                                        packageID: entry.packageID,
                                        projectPath: project.path,
                                        targetVersion: targetVersion,
                                        sourceKey: sourceKey
                                    )
                                } else {
                                    controller.requestInstall(
                                        packageID: entry.packageID,
                                        version: targetVersion,
                                        destinationProjectPath: project.path
                                    )
                                }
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

                // Quick per-project inspect links
                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        "Projects with differing versions",
                        size: 12,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    ForEach(entry.projectVersions) { proj in
                        HStack(spacing: 8) {
                            MinkCrispText(proj.projectName, size: 12, weight: .medium, color: MinkPalette.ink.color, lineLimit: 1)
                            MinkCrispText(proj.version, size: 12, weight: .semibold, color: MinkPalette.link.color, lineLimit: 1)
                            Spacer(minLength: 4)
                            NuGetActionButton(
                                title: "Inspect",
                                role: .secondary,
                                identifier: "nuget.consolidate.inspect.\(entry.packageID).\(proj.projectName)",
                                compact: true
                            ) {
                                controller.selectedProjectPath = proj.projectPath
                                controller.selectedSection = .installed
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.consolidate.detail")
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
