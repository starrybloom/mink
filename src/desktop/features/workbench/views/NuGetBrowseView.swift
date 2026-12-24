import MinkDesignSystem
import SwiftUI

/// #102 Single-source Browse view matching Pencil `ehFuo`/`ZEBDI`,
/// `yCY7P`/`BGHEE`, and `IvMNW`/`IILjw`.
@MainActor
public struct NuGetBrowseView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?

    @State private var queryText = ""
    @State private var destinationProjectPathOverride: String?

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

    private var availableSources: [NuGetPackageSource] {
        (controller.sourcesReport?.sources ?? []).filter {
            $0.status == .enabled || $0.status == .disabled
        }
    }

    private var fallbackEnabledSource: NuGetPackageSource? {
        controller.sourcesReport?.sources.first {
            $0.status == .enabled && $0.key != controller.selectedSourceKey
        } ?? controller.sourcesReport?.sources.first(where: { $0.status == .enabled })
    }

    private var isSearching: Bool {
        if case .searching = controller.browseState { return true }
        return false
    }

    private var toolStripSubtitle: String {
        switch controller.browseState {
        case .idle:
            return "\(activeSourceKey) · ready to search"
        case let .searching(_, sourceKey, _):
            return "\(sourceKey) · search in progress"
        case let .results(sourceKey, _, _, _):
            return "\(sourceKey) · search results"
        case let .empty(sourceKey, _):
            return "\(sourceKey) · no matching packages"
        case let .authFailed(sourceKey, _, _, _):
            return "\(sourceKey) · authentication failed"
        case let .cancelled(sourceKey, _):
            return "\(sourceKey) · search cancelled"
        case let .sourceUnavailable(sourceKey, _):
            return "\(sourceKey.isEmpty ? "Source" : sourceKey) · unavailable"
        case let .error(sourceKey, _, _):
            return "\(sourceKey) · search error"
        }
    }

    private var destinationProject: NuGetProjectItem? {
        if let selected = controller.selectedProject {
            return selected
        }
        if let overridePath = destinationProjectPathOverride,
           let match = controller.projects.first(where: { $0.path == overridePath }) {
            return match
        }
        return controller.projects.first
    }

    private var workspaceConfigPath: String? {
        controller.sourcesReport?.configFiles.first(where: { $0.scope == .workspace })?.path
            ?? controller.sourcesReport?.configFiles.first?.path
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NuGetToolStrip(title: "Browse", subtitle: toolStripSubtitle) {
                NuGetActionButton(
                    title: "Refresh source",
                    icon: .refreshCw,
                    role: .secondary,
                    identifier: "nuget.browse.refresh",
                    isEnabled: !isSearching,
                    helpText: "Reload configured sources and re-run active search"
                ) {
                    controller.loadSourcesOffline()
                    let trimmed = effectiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        controller.search(query: trimmed)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                controlsBar
                sourceBindingStrip
                contentBody
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.browse")
    }

    private var effectiveQuery: String {
        if !queryText.isEmpty { return queryText }
        switch controller.browseState {
        case let .searching(_, _, query),
             let .results(_, query, _, _),
             let .empty(_, query),
             let .authFailed(_, query, _, _),
             let .cancelled(_, query),
             let .error(_, query, _):
            return query
        case .idle, .sourceUnavailable:
            return ""
        }
    }

    // MARK: - Controls bar

    private var controlsBar: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(availableSources) { source in
                    Button {
                        controller.selectedSourceKey = source.key
                    } label: {
                        Text(source.status == .disabled ? "\(source.key) (disabled)" : source.key)
                    }
                    .accessibilityIdentifier("nuget.browse.source.\(source.key)")
                }
            } label: {
                HStack(spacing: 8) {
                    MinkIcon(
                        .globe,
                        size: 13,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 0) {
                        MinkCrispText(
                            activeSourceKey,
                            size: 12,
                            weight: .semibold,
                            color: MinkPalette.onSelected.color,
                            lineLimit: 1
                        )
                        MinkCrispText(
                            "selected source",
                            size: 10,
                            weight: .regular,
                            color: MinkPalette.onSelectedSecondary.color,
                            lineLimit: 1
                        )
                    }

                    MinkIcon(
                        .chevronDown,
                        size: 11,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.onSelectedSecondary.color
                    )
                    .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(MinkPalette.selection.color)
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Package source: \(activeSourceKey)")
            .accessibilityIdentifier("nuget.browse.sourceSelector")
            .help("Select a single package source to search")

            HStack(spacing: 8) {
                MinkIcon(
                    .search,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)

                TextField("Search packages on \(activeSourceKey)…", text: $queryText)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .onSubmit {
                        controller.search(query: queryText)
                    }
                    .accessibilityIdentifier("nuget.browse.searchField")
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.filterFieldBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            Toggle(isOn: $controller.includePrerelease) {
                MinkCrispText(
                    "Include prerelease",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("nuget.browse.includePrerelease")

            if isSearching {
                NuGetActionButton(
                    title: "Cancel",
                    icon: .x,
                    role: .secondary,
                    identifier: "nuget.browse.cancelSearch",
                    helpText: "Cancel the in-progress search"
                ) {
                    controller.cancelSearch()
                }
            } else {
                NuGetActionButton(
                    title: "Search",
                    icon: .search,
                    role: .primary,
                    identifier: "nuget.browse.searchSubmit",
                    helpText: "Search \(activeSourceKey)"
                ) {
                    controller.search(query: effectiveQuery)
                }
            }
        }
    }

    private var sourceBindingStrip: some View {
        HStack(spacing: 8) {
            MinkCrispText(
                "Search is scoped to \(activeSourceKey) only",
                size: 11,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            MinkCrispText(
                "· results, versions and installs are bound to this source. Switching source clears previous selection and cancels outstanding requests.",
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1,
                truncationMode: .tail
            )
            Spacer(minLength: 0)
        }
    }

    // MARK: - State router

    @ViewBuilder
    private var contentBody: some View {
        switch controller.browseState {
        case .idle:
            idleStateView
        case let .searching(_, sourceKey, query):
            searchingStateView(sourceKey: sourceKey, query: query)
        case let .results(sourceKey, query, packages, totalHits):
            resultsSplitView(sourceKey: sourceKey, query: query, packages: packages, totalHits: totalHits)
        case let .empty(sourceKey, query):
            emptyFeedbackCard(sourceKey: sourceKey, query: query)
        case let .authFailed(sourceKey, query, sanitizedURL, message):
            authFailedFeedbackCard(sourceKey: sourceKey, query: query, sanitizedURL: sanitizedURL, message: message)
        case let .cancelled(sourceKey, query):
            cancelledFeedbackCard(sourceKey: sourceKey, query: query)
        case let .sourceUnavailable(sourceKey, reason):
            sourceUnavailableFeedbackCard(sourceKey: sourceKey, reason: reason)
        case let .error(sourceKey, query, message):
            errorFeedbackCard(sourceKey: sourceKey, query: query, message: message)
        }
    }

    // MARK: - Idle state

    private var idleStateView: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 24)
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(NuGetTone.info.background)
                MinkIcon(
                    .search,
                    size: 24,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.link.color
                )
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)

            MinkCrispText(
                "Search \(activeSourceKey)",
                size: 17,
                weight: .semibold,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center,
                lineLimit: 1
            )
            MinkCrispText(
                "Enter a package name or keyword to search \(activeSourceKey). No network request is sent until you submit a search.",
                size: 12,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .center,
                lineLimit: nil
            )
            .frame(maxWidth: 480)
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.browse.state.idle")
    }

    // MARK: - Searching state (`yCY7P` / `BGHEE`)

    private func searchingStateView(sourceKey: String, query: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NuGetBanner(
                icon: .loaderCircle,
                tone: .info,
                title: "Searching \(sourceKey) for “\(query)”…",
                detail: "Outstanding request bound to \(sourceKey) and the current query. Switching sources or cancelling discards any in-flight response."
            ) {
                NuGetActionButton(
                    title: "Cancel search",
                    icon: .x,
                    role: .secondary,
                    identifier: "nuget.browse.searching.cancel"
                ) {
                    controller.cancelSearch()
                }
            }

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        MinkCrispText(
                            "Searching \(sourceKey)",
                            size: 13,
                            weight: .semibold,
                            color: MinkPalette.ink.color,
                            lineLimit: 1
                        )
                        MinkCrispText(
                            "Waiting for matching packages",
                            size: 11,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<4, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.controlFace.color)
                                    .frame(width: 180, height: 12)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.controlFace.color.opacity(0.65))
                                    .frame(width: 120, height: 10)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityHidden(true)

                    Spacer(minLength: 0)

                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)

                    MinkCrispText(
                        "Partial results are not displayed while a search is in progress.",
                        size: 10,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .frame(width: 414)
                .frame(maxHeight: .infinity, alignment: .topLeading)

                MinkHairlineDivider(axis: .vertical, color: MinkPalette.line)

                VStack(spacing: 10) {
                    Spacer(minLength: 20)
                    ProgressView()
                        .controlSize(.regular)
                        .accessibilityHidden(true)
                    MinkCrispText(
                        "Results for “\(query)” are on their way",
                        size: 16,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .center,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        "The package detail pane stays empty until the search completes. Cancel above or switch source to discard this request.",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .center,
                        lineLimit: nil
                    )
                    .frame(maxWidth: 420)
                    MinkCrispText(
                        "Bound to source \(sourceKey) · query “\(query)” · 1 request outstanding",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(MinkPalette.bar.color)
                    )
                    Spacer(minLength: 20)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.browse.searching")
    }

    // MARK: - Results split view (`ehFuo` / `ZEBDI`)

    private func resultsSplitView(
        sourceKey: String,
        query: String,
        packages: [NuGetSearchPackage],
        totalHits: UInt64
    ) -> some View {
        let activePackage = controller.selectedBrowsePackage ?? packages.first

        return HStack(spacing: 0) {
            // Left results list
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Results from \(sourceKey)",
                        size: 13,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        "\(packages.count) packages shown · query “\(query)” · \(totalHits) total",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)

                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(packages.enumerated()), id: \.element.id) { index, pkg in
                            if index > 0 {
                                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            }
                            searchResultRow(pkg, isSelected: activePackage?.id == pkg.id)
                        }
                    }
                }

                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)

                MinkCrispText(
                    "Versions listed from \(sourceKey) · no install until confirmed",
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(width: 414)
            .frame(maxHeight: .infinity, alignment: .topLeading)

            MinkHairlineDivider(axis: .vertical, color: MinkPalette.line)

            // Right details pane
            if let pkg = activePackage {
                browseDetailPane(pkg, sourceKey: sourceKey)
            } else {
                Spacer(minLength: 0)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.browse.results")
    }

    private func searchResultRow(_ pkg: NuGetSearchPackage, isSelected: Bool) -> some View {
        let isPrerelease = pkg.latestVersion.contains("-")
        return Button {
            controller.selectBrowsePackage(id: pkg.packageID)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        pkg.packageID,
                        size: 13,
                        weight: .semibold,
                        color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                        lineLimit: 1,
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                    if !pkg.authors.isEmpty {
                        MinkCrispText(
                            pkg.authors,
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

                VStack(alignment: .trailing, spacing: 1) {
                    MinkCrispText(
                        pkg.latestVersion,
                        size: 12,
                        weight: .semibold,
                        color: isSelected ? MinkPalette.link.color : MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    MinkCrispText(
                        isPrerelease ? "prerelease" : "stable",
                        size: 10,
                        weight: .regular,
                        color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? MinkPalette.selection.color : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(pkg.packageID), \(pkg.latestVersion)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("nuget.browse.result.\(pkg.packageID)")
    }

    private func browseDetailPane(_ pkg: NuGetSearchPackage, sourceKey: String) -> some View {
        let versions = pkg.availableVersions.isEmpty ? [pkg.latestVersion] : pkg.availableVersions
        let selectedVersion = controller.selectedBrowseVersion ?? pkg.latestVersion
        let destProject = destinationProject
        let declaredInDestination: String? = {
            guard let destProject else { return nil }
            return controller.referencesByProjectPath[destProject.path]?.directReferences
                .first(where: { $0.packageID == pkg.packageID })
                .flatMap { $0.resolvedVersion ?? $0.declaredVersion }
        }()

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        MinkCrispText(
                            pkg.packageID,
                            size: 22,
                            weight: .semibold,
                            color: MinkPalette.ink.color,
                            lineLimit: 1
                        )
                        MinkCrispText(
                            pkg.authors.isEmpty
                                ? "Package ID \(pkg.packageID)"
                                : "by \(pkg.authors) · Package ID \(pkg.packageID)",
                            size: 12,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    NuGetBadge(text: sourceKey, tone: .info)
                }

                if !pkg.description.isEmpty {
                    MinkCrispText(
                        pkg.description,
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }

                // Version choices
                HStack(spacing: 8) {
                    MinkCrispText(
                        "Available version choices",
                        size: 14,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        "from \(sourceKey)",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    NuGetBadge(text: "\(versions.count) versions", tone: .neutral)
                }

                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(versions, id: \.self) { version in
                        let isSelected = version == selectedVersion
                        let isDeclared = declaredInDestination == version
                        let note: String = {
                            if isDeclared, let destProject {
                                return "Currently declared in \(destProject.name)"
                            }
                            if isSelected && version == pkg.latestVersion {
                                return "Latest stable · selected for install"
                            }
                            if isSelected {
                                return "Selected for install"
                            }
                            return version.contains("-") ? "Prerelease" : "Older stable"
                        }()

                        Button {
                            controller.selectBrowsePackage(id: pkg.packageID)
                            controller.selectBrowseVersion(version)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    MinkCrispText(
                                        version,
                                        size: 13,
                                        weight: .semibold,
                                        color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                                        lineLimit: 1,
                                        accessibilityHidden: true
                                    )
                                    MinkCrispText(
                                        note,
                                        size: 11,
                                        weight: .regular,
                                        color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                                        lineLimit: 1,
                                        accessibilityHidden: true
                                    )
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if isSelected {
                                    NuGetBadge(text: "Selected", tone: .info)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isSelected ? MinkPalette.selection.color : MinkPalette.controlFace.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? MinkPalette.link.color.opacity(0.4) : MinkPalette.controlBorder.color,
                                        lineWidth: 1
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isSelected ? "\(version), Selected, \(note)" : "\(version), \(note)")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("nuget.browse.version.\(version)")
                    }
                }

                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)

                // Destination project & Install button
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        MinkCrispText(
                            "Install into destination project",
                            size: 11,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1
                        )
                        if let destProject {
                            MinkCrispText(
                                "\(destProject.name) · exact version \(selectedVersion) from \(sourceKey)",
                                size: 13,
                                weight: .semibold,
                                color: MinkPalette.ink.color,
                                lineLimit: 1,
                                truncationMode: .tail
                            )
                        } else {
                            MinkCrispText(
                                "No destination project available",
                                size: 13,
                                weight: .semibold,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if controller.projects.count > 1 && controller.selectedProject == nil {
                        Menu {
                            ForEach(controller.projects) { project in
                                Button(project.name) {
                                    destinationProjectPathOverride = project.path
                                }
                            }
                        } label: {
                            MinkCrispText(
                                destProject?.name ?? "Select project",
                                size: 12,
                                weight: .medium,
                                color: MinkPalette.ink.color,
                                lineLimit: 1
                            )
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(MinkPalette.controlFace.color)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .accessibilityIdentifier("nuget.browse.destinationProject")
                    }

                    NuGetActionButton(
                        title: "Install package…",
                        icon: .arrowDownToLine,
                        role: .primary,
                        identifier: "nuget.browse.install",
                        isEnabled: destProject != nil && !selectedVersion.isEmpty,
                        helpText: "Review and confirm installing \(pkg.packageID) \(selectedVersion)"
                    ) {
                        if let destProject {
                            controller.requestInstall(
                                packageID: pkg.packageID,
                                version: selectedVersion,
                                destinationProjectPath: destProject.path
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.browse.detail")
    }

    // MARK: - Distinct non-result feedback cards (`IvMNW` / `IILjw`)

    private func emptyFeedbackCard(sourceKey: String, query: String) -> some View {
        feedbackCard(
            identifier: "nuget.browse.state.empty",
            icon: .search,
            tone: .info,
            badges: [
                (sourceKey, .info),
                (query.isEmpty ? "empty query" : "query “\(query)”", .neutral),
            ],
            title: "No matching packages",
            description: "\(sourceKey) returned zero packages for “\(query)”. No packages were installed or changed.",
            detailTitle: "Observed result · 0 matches",
            detailBody: "Try a shorter query, check the spelling, or switch to another enabled source.",
            detailTone: .neutral
        ) {
            NuGetActionButton(
                title: "Clear query",
                role: .secondary,
                identifier: "nuget.browse.action.clearQuery"
            ) {
                queryText = ""
            }
            NuGetActionButton(
                title: "Search \(sourceKey)",
                role: .primary,
                identifier: "nuget.browse.action.searchAgain"
            ) {
                controller.search(query: query.isEmpty ? queryText : query)
            }
        }
    }

    private func authFailedFeedbackCard(
        sourceKey: String,
        query: String,
        sanitizedURL: String,
        message: String
    ) -> some View {
        let headerLine = sanitizedURL.isEmpty ? message : "\(message) · \(sanitizedURL)"
        return feedbackCard(
            identifier: "nuget.browse.state.authFailed",
            icon: .lockKeyhole,
            tone: .danger,
            badges: [
                (sourceKey, .danger),
                ("query “\(query)”", .neutral),
            ],
            title: "Authentication failed",
            description: "The source rejected the stored credentials, so no package metadata was loaded.",
            detailTitle: headerLine,
            detailBody: "Username, password, PAT and Authorization header were stripped from this error.",
            detailTone: .danger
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

    private func cancelledFeedbackCard(sourceKey: String, query: String) -> some View {
        feedbackCard(
            identifier: "nuget.browse.state.cancelled",
            icon: .x,
            tone: .neutral,
            badges: [
                (sourceKey, .info),
                ("query “\(query)”", .neutral),
            ],
            title: "Search cancelled",
            description: "The in-progress search was cancelled before completion. Any partial results were discarded.",
            detailTitle: "Discarded before display",
            detailBody: "Outstanding request stopped. No package detail or install target is selected.",
            detailTone: .neutral
        ) {
            NuGetActionButton(
                title: "Search again",
                icon: .search,
                role: .primary,
                identifier: "nuget.browse.action.searchAgain"
            ) {
                controller.search(query: query)
            }
            NuGetActionButton(
                title: "Clear query",
                role: .secondary,
                identifier: "nuget.browse.action.clearQuery"
            ) {
                queryText = ""
            }
        }
    }

    private func sourceUnavailableFeedbackCard(sourceKey: String, reason: String) -> some View {
        let displayKey = sourceKey.isEmpty ? "Selected source" : sourceKey
        return feedbackCard(
            identifier: "nuget.browse.state.sourceUnavailable",
            icon: .triangleAlert,
            tone: .warning,
            badges: [
                (displayKey, .warning),
                ("disabled", .neutral),
            ],
            title: "Source unavailable",
            description: "\(displayKey) is disabled or unavailable in NuGet.config. Browse cannot query a disabled source.",
            detailTitle: "Source disabled · skipped in priority order",
            detailBody: reason.isEmpty
                ? "Enabling the source in NuGet.config adds it back to the effective list."
                : reason,
            detailTone: .neutral
        ) {
            NuGetActionButton(
                title: "Manage sources",
                icon: .settings,
                role: .secondary,
                identifier: "nuget.browse.action.manageSources"
            ) {
                controller.selectedSection = .sources
            }
            if let fallback = fallbackEnabledSource {
                NuGetActionButton(
                    title: "Use \(fallback.key)",
                    role: .primary,
                    identifier: "nuget.browse.action.useFallbackSource"
                ) {
                    controller.selectedSourceKey = fallback.key
                }
            }
        }
    }

    private func errorFeedbackCard(sourceKey: String, query: String, message: String) -> some View {
        feedbackCard(
            identifier: "nuget.browse.state.error",
            icon: .circleX,
            tone: .danger,
            badges: [
                (sourceKey, .danger),
                ("query “\(query)”", .neutral),
            ],
            title: "Search failed",
            description: "The package source returned an error while searching.",
            detailTitle: "Observed error (credentials stripped)",
            detailBody: message,
            detailTone: .danger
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

    private func feedbackCard<Actions: View>(
        identifier: String,
        icon: MinkIconName,
        tone: NuGetTone,
        badges: [(String, NuGetTone)],
        title: String,
        description: String,
        detailTitle: String,
        detailBody: String,
        detailTone: NuGetTone,
        @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tone.background)
                    MinkIcon(
                        icon,
                        size: 18,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: tone.foreground
                    )
                }
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)

                ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                    NuGetBadge(text: badge.0, tone: badge.1)
                }
                Spacer(minLength: 0)
            }

            MinkCrispText(
                title,
                size: 17,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )

            MinkCrispText(
                description,
                size: 12,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                lineLimit: nil
            )

            VStack(alignment: .leading, spacing: 4) {
                MinkCrispText(
                    detailTitle,
                    size: 12,
                    weight: .semibold,
                    color: detailTone == .danger ? MinkPalette.fail.color : MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    detailBody,
                    size: 11,
                    weight: .regular,
                    color: detailTone == .danger ? MinkPalette.fail.color : MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(detailTone == .danger ? NuGetTone.danger.background : MinkPalette.bar.color)
            )

            HStack(spacing: 8) {
                actions()
            }
        }
        .padding(16)
        .frame(maxWidth: 640, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}
