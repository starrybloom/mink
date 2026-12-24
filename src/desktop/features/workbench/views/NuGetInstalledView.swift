import MinkDesignSystem
import SwiftUI

/// #101 & #106 Installed packages view matching Pencil `khqBD`/`bY68k`,
/// `WNzzt`/`gGjlA`, `AvJ96`/`sgyWq`, and `IRvGG`/`IvZvQ`.
@MainActor
public struct NuGetInstalledView: View {
    @Bindable private var controller: NuGetController
    public let onRestorePackages: (() -> Void)?
    public let onOpenFile: ((String) -> Void)?

    @State private var searchQuery = ""
    @State private var selectedDirectID: String?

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

    private var directReferences: [NuGetDirectPackageReference] {
        controller.directReferences
    }

    private var transitiveDependencies: [NuGetTransitiveDependency] {
        controller.transitiveDependencies
    }

    private var filteredDirect: [NuGetDirectPackageReference] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return directReferences }
        return directReferences.filter {
            $0.packageID.localizedCaseInsensitiveContains(trimmed)
                || ($0.authors?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    private var filteredTransitive: [NuGetTransitiveDependency] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return transitiveDependencies }
        return transitiveDependencies.filter {
            $0.packageID.localizedCaseInsensitiveContains(trimmed)
                || $0.requiredBy.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var selectedDirectReference: NuGetDirectPackageReference? {
        if let selectedDirectID,
           let match = filteredDirect.first(where: { $0.id == selectedDirectID || $0.packageID == selectedDirectID }) {
            return match
        }
        return filteredDirect.first
    }

    private var centralCount: Int {
        directReferences.filter(\.isCentrallyManaged).count
    }

    private var conditionalCount: Int {
        directReferences.filter { $0.provenance == .conditional }.count
    }

    private var unresolvedCount: Int {
        directReferences.filter { $0.provenance == .unresolved }.count
    }

    private var toolStripSubtitle: String {
        if let notice = controller.postRemovalNotice, notice.remainedTransitive {
            return "\(notice.projectName) · post-removal state · \(notice.packageID) remains transitive"
        }
        return "\(projectLabel) · \(directReferences.count) direct PackageReferences · offline"
    }

    private var isProjectEmpty: Bool {
        guard controller.selectedProjectPath != nil else { return false }
        if let error = controller.selectedReferencesReport?.error, !error.isEmpty {
            return false
        }
        return controller.isSelectedProjectEmpty && transitiveDependencies.isEmpty
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NuGetToolStrip(title: "Installed", subtitle: toolStripSubtitle) {
                HStack(spacing: 8) {
                    NuGetActionButton(
                        title: "Restore Packages",
                        icon: .arrowDownToLine,
                        role: .secondary,
                        identifier: "nuget.installed.restore",
                        isEnabled: !isProjectEmpty,
                        helpText: "Restore packages for \(projectLabel)"
                    ) {
                        onRestorePackages?()
                    }
                    NuGetActionButton(
                        title: "Refresh",
                        icon: .refreshCw,
                        role: .secondary,
                        identifier: "nuget.installed.refresh",
                        helpText: "Re-inspect project references offline"
                    ) {
                        refreshSelectedProjects()
                    }
                }
            }

            if isProjectEmpty {
                emptyProjectState
            } else {
                mainInstalledBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.installed")
    }

    // MARK: - Empty Project State (`AvJ96` / `sgyWq`)

    private var emptyProjectState: some View {
        let projectName = controller.selectedProject?.name ?? "Project"
        let projectFileName = controller.selectedProject.map {
            ($0.path as NSString).lastPathComponent
        } ?? "\(projectName).csproj"

        return VStack(spacing: 14) {
            Spacer(minLength: 24)

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(NuGetTone.info.background)
                MinkIcon(
                    .package,
                    size: 28,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.link.color
                )
            }
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)

            MinkCrispText(
                "No direct package references in \(projectName)",
                size: 20,
                weight: .semibold,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center,
                lineLimit: nil
            )

            MinkCrispText(
                "Offline inspection succeeded: \(projectFileName) declares no direct PackageReference entries.",
                size: 13,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .center,
                lineLimit: nil
            )
            .frame(maxWidth: 560)

            HStack(spacing: 10) {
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

            Spacer(minLength: 24)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.installed.empty")
    }

    // MARK: - Main split layout

    private var mainInstalledBody: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                    detail: "The removal succeeded. \(notice.packageID) still resolves transitively through another dependency, so direct removal is unavailable rather than failed.",
                    identifier: "nuget.installed.postRemovalBanner"
                )
            } else {
                provenanceHeaderBanner
            }

            summaryChipsRow

            HStack(alignment: .top, spacing: 14) {
                packageListPane
                    .frame(width: 400)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var provenanceHeaderBanner: some View {
        let centralInfo = controller.selectedReferencesReport?.managesVersionsCentrally == true
            ? " and Directory.Packages.props"
            : ""
        return NuGetBanner(
            icon: .info,
            tone: .info,
            title: "Offline project inspection · \(projectLabel)",
            detail: "Read from project files\(centralInfo). No restore or network check was run; provenance shows where each declared version comes from.",
            identifier: "nuget.installed.provenanceBanner"
        )
    }

    private var summaryChipsRow: some View {
        HStack(spacing: 8) {
            NuGetBadge(text: "\(directReferences.count) direct references", tone: .info)
            if centralCount > 0 {
                NuGetBadge(text: "\(centralCount) centrally managed", tone: .neutral)
            }
            if conditionalCount > 0 {
                NuGetBadge(text: "\(conditionalCount) conditional", tone: .warning)
            }
            if unresolvedCount > 0 {
                NuGetBadge(text: "\(unresolvedCount) unresolved version", tone: .danger)
                MinkCrispText(
                    "Unresolved version is not a missing dependency",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Left list pane

    private var packageListPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                MinkIcon(
                    .search,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)

                TextField("Search installed packages", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityIdentifier("nuget.installed.search")
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(MinkPalette.filterFieldBackground.color)
            .overlay(alignment: .bottom) {
                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
            }

            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    listSectionHeading("DIRECT DEPENDENCIES · \(filteredDirect.count)")

                    ForEach(Array(filteredDirect.enumerated()), id: \.element.id) { index, ref in
                        if index > 0 {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        }
                        directPackageRow(ref)
                    }

                    if !filteredTransitive.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        listSectionHeading("TRANSITIVE DEPENDENCIES · \(filteredTransitive.count)")

                        ForEach(Array(filteredTransitive.enumerated()), id: \.element.id) { index, dep in
                            if index > 0 {
                                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            }
                            transitivePackageRow(dep)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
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

    private func listSectionHeading(_ text: String) -> some View {
        MinkCrispText(
            text,
            size: 10,
            weight: .semibold,
            color: MinkPalette.sub.color,
            lineLimit: 1
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MinkPalette.bar.color)
    }

    private func directPackageRow(_ ref: NuGetDirectPackageReference) -> some View {
        let isSelected = controller.selectedTransitiveDependency == nil
            && selectedDirectReference?.id == ref.id
        let versionDisplay = ref.resolvedVersion ?? ref.declaredVersion ?? "Unresolved"
        let declaredSource: String = {
            if let line = ref.declaredLine, !ref.declaredFileName.isEmpty {
                return "\(ref.declaredFileName) · line \(line)"
            }
            return ref.declaredFileName
        }()

        return Button {
            selectedDirectID = ref.id
            controller.selectTransitivePackage(nil)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        ref.packageID,
                        size: 13,
                        weight: .semibold,
                        color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                        lineLimit: 1,
                        truncationMode: .tail,
                        accessibilityHidden: true
                    )
                    HStack(spacing: 6) {
                        if let authors = ref.authors, !authors.isEmpty {
                            MinkCrispText(
                                authors,
                                size: 11,
                                weight: .regular,
                                color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                                lineLimit: 1,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )
                        }
                        if !declaredSource.isEmpty {
                            MinkCrispText(
                                declaredSource,
                                size: 10,
                                weight: .regular,
                                color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                                lineLimit: 1,
                                truncationMode: .tail,
                                accessibilityHidden: true
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 3) {
                    MinkCrispText(
                        versionDisplay,
                        size: 12,
                        weight: .semibold,
                        color: ref.provenance == .unresolved
                            ? MinkPalette.fail.color
                            : (isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color),
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    NuGetBadge(
                        text: provenanceBadgeTitle(ref.provenance),
                        tone: provenanceBadgeTone(ref.provenance)
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 58)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? MinkPalette.selection.color : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(ref.packageID), \(versionDisplay), \(provenanceBadgeTitle(ref.provenance))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("nuget.installed.direct.\(ref.packageID)")
    }

    private func transitivePackageRow(_ dep: NuGetTransitiveDependency) -> some View {
        let isSelected = controller.selectedTransitivePackageID == dep.packageID
        return Button {
            controller.selectTransitivePackage(dep.packageID)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        dep.packageID,
                        size: 13,
                        weight: .semibold,
                        color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    MinkCrispText(
                        "via \(dep.requiredBy)",
                        size: 11,
                        weight: .regular,
                        color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 3) {
                    MinkCrispText(
                        dep.resolvedVersion,
                        size: 12,
                        weight: .medium,
                        color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    NuGetBadge(text: "Transitive", tone: .warning)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? MinkPalette.selection.color : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(dep.packageID), \(dep.resolvedVersion), Transitive")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("nuget.installed.transitive.\(dep.packageID)")
    }

    // MARK: - Right detail pane

    @ViewBuilder
    private var detailPane: some View {
        if let transitive = controller.selectedTransitiveDependency {
            transitiveDetailPane(transitive)
        } else if let direct = selectedDirectReference {
            directDetailPane(direct)
        } else {
            VStack(spacing: 8) {
                Spacer(minLength: 20)
                MinkCrispText(
                    "Select a package to inspect its provenance and version details.",
                    size: 13,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .center,
                    lineLimit: nil
                )
                Spacer(minLength: 20)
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
        }
    }

    // MARK: - Direct package detail (`khqBD` / `WNzzt`)

    private func directDetailPane(_ ref: NuGetDirectPackageReference) -> some View {
        let projectPath = projectPathForDirectReference(ref)
        let matchingUpdate = controller.updateCheckReport?.updateAvailableItems.first {
            $0.packageID == ref.packageID && (projectPath == nil || $0.projectPath == projectPath)
        }
        let versionText = ref.resolvedVersion ?? ref.declaredVersion ?? "Unresolved"
        let snippet: String = {
            if let v = ref.declaredVersion, !v.isEmpty {
                return "<PackageReference Include=\"\(ref.packageID)\" Version=\"\(v)\" />"
            }
            return "<PackageReference Include=\"\(ref.packageID)\" />"
        }()

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        MinkCrispText(
                            ref.packageID,
                            size: 22,
                            weight: .semibold,
                            color: MinkPalette.ink.color,
                            lineLimit: 1
                        )
                        if let authors = ref.authors, !authors.isEmpty {
                            MinkCrispText(
                                "by \(authors) · Package ID \(ref.packageID)",
                                size: 12,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    NuGetBadge(
                        text: provenanceBadgeTitle(ref.provenance),
                        tone: provenanceBadgeTone(ref.provenance)
                    )
                }

                // Version management actions
                VStack(alignment: .leading, spacing: 10) {
                    MinkCrispText(
                        "Manage version",
                        size: 14,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            MinkCrispText(
                                "Current declared version",
                                size: 11,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                            MinkCrispText(
                                versionText,
                                size: 14,
                                weight: .semibold,
                                color: ref.provenance == .unresolved ? MinkPalette.fail.color : MinkPalette.ink.color,
                                lineLimit: 1
                            )
                        }
                        Spacer(minLength: 8)

                        if let update = matchingUpdate, let latest = update.latestVersion, let targetProjectPath = projectPath {
                            NuGetActionButton(
                                title: "Update to \(latest)…",
                                icon: .circleArrowUp,
                                role: .primary,
                                identifier: "nuget.installed.detail.updateDirect",
                                helpText: "Preview update for \(ref.packageID) to \(latest)"
                            ) {
                                controller.requestUpdate(
                                    packageID: ref.packageID,
                                    projectPath: targetProjectPath,
                                    targetVersion: latest,
                                    sourceKey: update.sourceKey ?? controller.selectedSourceKey ?? "nuget.org"
                                )
                            }
                        }

                        NuGetActionButton(
                            title: "Remove Dependency",
                            icon: .trash2,
                            role: .destructive,
                            identifier: "nuget.installed.detail.removeDirect",
                            isEnabled: ref.isEditableDirect && projectPath != nil,
                            helpText: ref.isEditableDirect
                                ? "Remove direct PackageReference \(ref.packageID)"
                                : "\(ref.packageID) cannot be removed directly from this file"
                        ) {
                            if let targetProjectPath = projectPath {
                                controller.requestRemove(packageID: ref.packageID, projectPath: targetProjectPath)
                            }
                        }
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MinkPalette.bar.color)
                )

                // Declaration metadata
                VStack(alignment: .leading, spacing: 0) {
                    metadataRow(
                        label: "Declared in",
                        value: ref.declaredLine.map { "\(ref.declaredFileName) · line \($0)" } ?? ref.declaredFileName,
                        note: ref.provenanceDetail
                    )
                    if let condition = ref.condition, !condition.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        metadataRow(
                            label: "Condition",
                            value: condition,
                            note: ref.isConditionActive == true ? "Active for current target framework" : "Inactive condition"
                        )
                    }
                    if !ref.sharedProjectNames.isEmpty {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        metadataRow(
                            label: "Shared across",
                            value: ref.sharedProjectNames.joined(separator: ", "),
                            note: ref.isCentrallyManaged
                                ? "Centrally managed in Directory.Packages.props"
                                : "Project-local declaration"
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MinkPalette.bar.color)
                )

                // XML snippet
                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        "Package reference",
                        size: 12,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        snippet,
                        size: 12,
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
                            .fill(MinkPalette.canvas.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
                }
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.installed.detail.direct")
    }

    // MARK: - Transitive-only detail (`IRvGG` / `IvZvQ`)

    private func transitiveDetailPane(_ dep: NuGetTransitiveDependency) -> some View {
        let projectFileName = controller.selectedProject.map {
            ($0.path as NSString).lastPathComponent
        } ?? "project file"
        let matchingNotice = controller.postRemovalNotice?.packageID == dep.packageID
            ? controller.postRemovalNotice
            : nil

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        MinkCrispText(
                            dep.packageID,
                            size: 22,
                            weight: .semibold,
                            color: MinkPalette.ink.color,
                            lineLimit: 1
                        )
                        MinkCrispText(
                            dep.authors.map { "by \($0) · Package ID \(dep.packageID)" } ?? "Package ID \(dep.packageID)",
                            size: 12,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    NuGetBadge(text: "Transitive only", tone: .warning)
                }

                if let notice = matchingNotice {
                    NuGetBanner(
                        icon: .circleCheck,
                        tone: .success,
                        title: "Direct reference removed successfully",
                        detail: "\(notice.declarationFileName) no longer declares \(dep.packageID). The package remains because another dependency requires it."
                    )
                }

                // Resolution breadcrumb chain
                VStack(alignment: .leading, spacing: 6) {
                    MinkCrispText(
                        "RESOLVED TRANSITIVELY THROUGH",
                        size: 10,
                        weight: .semibold,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    HStack(spacing: 6) {
                        let chain = dep.resolutionChain.isEmpty
                            ? [projectLabel, dep.requiredBy, "\(dep.packageID) \(dep.resolvedVersion)"]
                            : dep.resolutionChain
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
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MinkPalette.bar.color)
                )

                // Key-value facts
                VStack(alignment: .leading, spacing: 0) {
                    metadataRow(
                        label: "Declaration",
                        value: "None",
                        note: "No direct PackageReference exists in \(projectFileName)"
                    )
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    metadataRow(
                        label: "Resolved version",
                        value: dep.resolvedVersion,
                        note: "Included transitively in the resolved graph"
                    )
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    metadataRow(
                        label: "Required by",
                        value: dep.requiredBy,
                        note: dep.requiredByDetail.isEmpty ? "Transitive parent dependency" : dep.requiredByDetail
                    )
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    metadataRow(
                        label: "Direct removal",
                        value: "Unavailable",
                        note: "No direct declaration to edit or remove"
                    )
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MinkPalette.bar.color)
                )

                // Disabled Remove Dependency + Inspect parent
                HStack(spacing: 10) {
                    NuGetActionButton(
                        title: "Remove Dependency",
                        icon: .trash2,
                        role: .secondary,
                        identifier: "nuget.installed.detail.removeTransitive",
                        isEnabled: false,
                        helpText: "Direct removal is disabled because there is no direct PackageReference to remove."
                    ) {}

                    NuGetActionButton(
                        title: "Inspect \(dep.requiredBy)",
                        icon: .arrowRight,
                        role: .secondary,
                        identifier: "nuget.installed.detail.inspectParent",
                        helpText: "Inspect \(dep.requiredBy) in direct dependencies"
                    ) {
                        if let parent = directReferences.first(where: { $0.packageID == dep.requiredBy }) {
                            selectedDirectID = parent.id
                        }
                        controller.selectTransitivePackage(nil)
                    }
                }

                MinkCrispText(
                    "Direct removal is disabled because there is no direct PackageReference to remove.",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.installed.detail.transitive")
    }

    // MARK: - Helpers

    private func metadataRow(label: String, value: String, note: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            MinkCrispText(
                label,
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            .frame(width: 110, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    value,
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                if !note.isEmpty {
                    MinkCrispText(
                        note,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
    }

    private func provenanceBadgeTitle(_ provenance: NuGetVersionProvenance) -> String {
        switch provenance {
        case .inline: return "Inline"
        case .centralInherited: return "Central · inherited"
        case .centralOverride: return "Central override"
        case .conditional: return "Conditional"
        case .unresolved: return "Unresolved version"
        }
    }

    private func provenanceBadgeTone(_ provenance: NuGetVersionProvenance) -> NuGetTone {
        switch provenance {
        case .inline: return .info
        case .centralInherited: return .neutral
        case .centralOverride: return .info
        case .conditional: return .warning
        case .unresolved: return .danger
        }
    }

    private func projectPathForDirectReference(_ ref: NuGetDirectPackageReference) -> String? {
        if let selected = controller.selectedProjectPath {
            return selected
        }
        for project in controller.projects {
            if controller.referencesByProjectPath[project.path]?.directReferences.contains(where: { $0.id == ref.id }) == true {
                return project.path
            }
        }
        return controller.projects.first?.path
    }

    private func refreshSelectedProjects() {
        if let projectPath = controller.selectedProjectPath {
            controller.loadReferencesOffline(forProjectPath: projectPath)
        } else {
            for project in controller.projects {
                controller.loadReferencesOffline(forProjectPath: project.path)
            }
        }
    }
}
