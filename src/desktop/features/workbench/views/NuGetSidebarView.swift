import MinkDesignSystem
import SwiftUI

// MARK: - Shared NuGet UI chrome helpers

enum NuGetTone {
    case neutral
    case info
    case success
    case warning
    case danger

    var foreground: Color {
        switch self {
        case .neutral: return MinkPalette.sub.color
        case .info: return MinkPalette.link.color
        case .success: return MinkPalette.pass.color
        case .warning: return MinkPalette.warn.color
        case .danger: return MinkPalette.fail.color
        }
    }

    var background: Color {
        switch self {
        case .neutral: return MinkPalette.controlFace.color
        case .info: return MinkPalette.link.color.opacity(0.14)
        case .success: return MinkPalette.pass.color.opacity(0.15)
        case .warning: return MinkPalette.warn.color.opacity(0.16)
        case .danger: return MinkPalette.fail.color.opacity(0.15)
        }
    }

    var border: Color {
        switch self {
        case .neutral: return MinkPalette.controlBorder.color
        case .info: return MinkPalette.link.color.opacity(0.28)
        case .success: return MinkPalette.pass.color.opacity(0.30)
        case .warning: return MinkPalette.warn.color.opacity(0.32)
        case .danger: return MinkPalette.fail.color.opacity(0.32)
        }
    }
}

@MainActor
struct NuGetBadge: View {
    let text: String
    var tone: NuGetTone = .neutral

    var body: some View {
        MinkCrispText(
            text,
            size: 11,
            weight: .semibold,
            color: tone.foreground,
            lineLimit: 1
        )
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(tone.background)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

@MainActor
struct NuGetActionButton: View {
    enum Role {
        case primary
        case secondary
        case destructive
    }

    let title: String
    var icon: MinkIconName? = nil
    var role: Role = .secondary
    var identifier: String
    var isEnabled: Bool = true
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    MinkIcon(
                        icon,
                        size: 13,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: labelColor
                    )
                    .accessibilityHidden(true)
                }
                MinkCrispText(
                    title,
                    size: 12,
                    weight: role == .primary ? .semibold : .medium,
                    color: labelColor,
                    horizontalAlignment: .center,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(backgroundView)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : MinkInteractionState.disabled.appearance.contentOpacity)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .help(helpText ?? title)
    }

    private var labelColor: Color {
        if !isEnabled {
            return MinkPalette.sub.color
        }
        switch role {
        case .primary:
            return MinkPalette.onPrimary.color
        case .secondary:
            return MinkPalette.ink.color
        case .destructive:
            return MinkPalette.fail.color
        }
    }

    @ViewBuilder
    private var backgroundView: some View {
        switch role {
        case .primary:
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isEnabled ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.controlInactiveFill.color)
        case .secondary, .destructive:
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered && isEnabled ? MinkPalette.controlHoverFill.color : MinkPalette.controlFace.color)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                )
        }
    }
}

@MainActor
struct NuGetToolStrip<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: String,
        subtitle: String,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            MinkCrispText(
                title,
                size: 16,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            MinkCrispText(
                subtitle,
                size: 12,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1,
                truncationMode: .tail
            )
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .frame(height: 55)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }
}

@MainActor
struct NuGetBanner<Trailing: View>: View {
    let icon: MinkIconName
    let tone: NuGetTone
    let title: String
    let detail: String
    var identifier: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    init(
        icon: MinkIconName,
        tone: NuGetTone,
        title: String,
        detail: String,
        identifier: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.tone = tone
        self.title = title
        self.detail = detail
        self.identifier = identifier
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            MinkIcon(
                icon,
                size: 16,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: tone.foreground
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                MinkCrispText(
                    title,
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                MinkCrispText(
                    detail,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tone.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tone.border, lineWidth: 1)
        )
        .modifier(OptionalIdentifierModifier(identifier: identifier))
    }
}

private struct OptionalIdentifierModifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

// MARK: - Consolidate drift calculation (shared by sidebar & manager)

struct NuGetConsolidateEntry: Identifiable, Equatable {
    struct ProjectVersion: Identifiable, Equatable {
        let projectPath: String
        let projectName: String
        let version: String
        let provenance: NuGetVersionProvenance

        var id: String { projectPath }
    }

    let packageID: String
    let authors: String?
    let projectVersions: [ProjectVersion]

    var id: String { packageID }

    var distinctVersions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in projectVersions {
            if seen.insert(entry.version).inserted {
                result.append(entry.version)
            }
        }
        return result
    }
}

@MainActor
enum NuGetConsolidateCalculator {
    static func driftEntries(in controller: NuGetController) -> [NuGetConsolidateEntry] {
        var byPackage: [String: (authors: String?, entries: [NuGetConsolidateEntry.ProjectVersion])] = [:]
        for project in controller.projects {
            guard let report = controller.referencesByProjectPath[project.path] else { continue }
            for ref in report.directReferences {
                let version = ref.resolvedVersion ?? ref.declaredVersion ?? "Unresolved"
                var bucket = byPackage[ref.packageID] ?? (authors: ref.authors, entries: [])
                if bucket.authors == nil { bucket.authors = ref.authors }
                bucket.entries.append(
                    NuGetConsolidateEntry.ProjectVersion(
                        projectPath: project.path,
                        projectName: project.name,
                        version: version,
                        provenance: ref.provenance
                    )
                )
                byPackage[ref.packageID] = bucket
            }
        }
        return byPackage.compactMap { packageID, value in
            let uniqueVersions = Set(value.entries.map(\.version))
            guard value.entries.count > 1, uniqueVersions.count > 1 else { return nil }
            return NuGetConsolidateEntry(
                packageID: packageID,
                authors: value.authors,
                projectVersions: value.entries
            )
        }
        .sorted { $0.packageID.localizedCaseInsensitiveCompare($1.packageID) == .orderedAscending }
    }
}

// MARK: - NuGetSidebarView (`khqBD` / `bY68k`)

/// 264pt NuGet sidebar matching the Pencil `06 NuGet` sidebar across all 16
/// Dark & Light screens.
@MainActor
public struct NuGetSidebarView: View {
    public static let width: CGFloat = 264

    @Bindable private var controller: NuGetController

    public init(controller: NuGetController) {
        self.controller = controller
    }

    private var installedCount: Int {
        controller.directReferences.count
    }

    private var availableUpdatesCount: Int {
        controller.updateCheckReport?.updateAvailableItems.count ?? 0
    }

    private var consolidateDriftCount: Int {
        NuGetConsolidateCalculator.driftEntries(in: controller).count
    }

    private var effectiveSources: [NuGetPackageSource] {
        (controller.sourcesReport?.sources ?? []).filter {
            $0.status == .enabled || $0.status == .disabled
        }
    }

    private var malformedCount: Int {
        controller.sourcesReport?.malformedEntries.count ?? 0
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sidebarHeader

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    packagesSection
                    projectsSection
                    sourcesSection
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }

            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)

            settingsFooter
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .trailing) {
            MinkHairlineDivider(axis: .vertical, color: MinkPalette.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sidebar")
    }

    // MARK: - Header

    private var sidebarHeader: some View {
        HStack(spacing: 8) {
            MinkIcon(
                .package,
                size: 16,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.iconNuGet.color
            )
            .accessibilityHidden(true)

            MinkCrispText(
                "NuGet Manager",
                size: 15,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }

    // MARK: - Packages section

    private var packagesSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionHeading("Packages")

            sidebarSectionRow(
                title: "Browse",
                icon: .search,
                section: .browse,
                badgeText: nil,
                badgeColor: MinkPalette.ink.color,
                identifier: "nuget.sidebar.section.browse"
            )

            sidebarSectionRow(
                title: "Installed",
                icon: .packageCheck,
                section: .installed,
                badgeText: "\(installedCount)",
                badgeColor: MinkPalette.ink.color,
                identifier: "nuget.sidebar.section.installed"
            )

            sidebarSectionRow(
                title: "Updates",
                icon: .circleArrowUp,
                section: .updates,
                badgeText: availableUpdatesCount > 0 ? "\(availableUpdatesCount)" : nil,
                badgeColor: MinkPalette.pass.color,
                identifier: "nuget.sidebar.section.updates"
            )

            sidebarSectionRow(
                title: "Consolidate",
                icon: .layers,
                section: .consolidate,
                badgeText: consolidateDriftCount > 0 ? "\(consolidateDriftCount)" : nil,
                badgeColor: MinkPalette.ink.color,
                identifier: "nuget.sidebar.section.consolidate"
            )
        }
    }

    // MARK: - Projects section

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionHeading("Projects")

            sidebarSelectableRow(
                title: "All Projects",
                icon: .boxes,
                iconTint: MinkPalette.iconSolution.color,
                isSelected: controller.selectedProjectPath == nil,
                identifier: "nuget.sidebar.project.all",
                helpText: "Show packages across all workspace projects"
            ) {
                controller.selectedProjectPath = nil
            } trailing: {
                EmptyView()
            }

            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(controller.projects) { project in
                    let isSelected = controller.selectedProjectPath == project.path
                    sidebarSelectableRow(
                        title: project.name,
                        icon: .box,
                        iconTint: MinkPalette.iconProject.color,
                        isSelected: isSelected,
                        identifier: "nuget.sidebar.project.\(project.name)",
                        helpText: "Scope NuGet views to \(project.name)"
                    ) {
                        controller.selectedProjectPath = project.path
                        if controller.referencesByProjectPath[project.path] == nil {
                            controller.loadReferencesOffline(forProjectPath: project.path)
                        }
                    } trailing: {
                        if let count = controller.referencesByProjectPath[project.path]?.directReferences.count {
                            MinkCrispText(
                                "\(count)",
                                size: 11,
                                weight: .medium,
                                color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                                lineLimit: 1,
                                accessibilityHidden: true
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Package Sources section

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                controller.selectedSection = .sources
            } label: {
                HStack(spacing: 6) {
                    MinkCrispText(
                        "Package Sources",
                        size: 12,
                        weight: .semibold,
                        color: controller.selectedSection == .sources ? MinkPalette.link.color : MinkPalette.sub.color,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    Spacer(minLength: 4)
                    if malformedCount > 0 {
                        HStack(spacing: 3) {
                            MinkIcon(
                                .triangleAlert,
                                size: 11,
                                accessibilityLabel: nil,
                                appliesBakedRotation: false,
                                tint: MinkPalette.fail.color
                            )
                            MinkCrispText(
                                "\(malformedCount)",
                                size: 10,
                                weight: .semibold,
                                color: MinkPalette.fail.color,
                                lineLimit: 1,
                                accessibilityHidden: true
                            )
                        }
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(MinkPalette.fail.color.opacity(0.15))
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(malformedCount > 0
                ? "Package Sources, \(malformedCount) malformed"
                : "Package Sources")
            .accessibilityIdentifier("nuget.sidebar.sourcesHeading")
            .help("Inspect offline resolved package sources")

            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(effectiveSources) { source in
                    let isSelected = controller.selectedSourceKey == source.key
                    let isDisabled = source.status == .disabled
                    sidebarSelectableRow(
                        title: source.key,
                        accessibilityTitle: isDisabled ? "\(source.key), off" : source.key,
                        icon: source.isLocal ? .folder : .globe,
                        iconTint: isDisabled ? MinkPalette.sub.color : MinkPalette.iconNuGet.color,
                        isSelected: isSelected && controller.selectedSection == .browse,
                        identifier: "nuget.sidebar.source.\(source.key)",
                        helpText: isDisabled
                            ? "\(source.key) is disabled in NuGet.config"
                            : "Browse packages from \(source.key)"
                    ) {
                        controller.selectedSourceKey = source.key
                        if isDisabled {
                            controller.selectedSection = .sources
                        } else {
                            controller.selectedSection = .browse
                        }
                    } trailing: {
                        if isDisabled {
                            MinkCrispText(
                                "off",
                                size: 10,
                                weight: .semibold,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                            .padding(.horizontal, 6)
                            .frame(height: 17)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.controlFace.color)
                            )
                        }
                    }
                }

                if let malformedEntries = controller.sourcesReport?.malformedEntries, !malformedEntries.isEmpty {
                    ForEach(malformedEntries) { entry in
                        sidebarSelectableRow(
                            title: entry.entryName,
                            accessibilityTitle: "\(entry.entryName), malformed error",
                            icon: .triangleAlert,
                            iconTint: MinkPalette.fail.color,
                            isSelected: controller.selectedSection == .sources,
                            identifier: "nuget.sidebar.malformed.\(entry.entryName)",
                            helpText: "Malformed source entry — click to inspect"
                        ) {
                            controller.selectedSection = .sources
                        } trailing: {
                            MinkCrispText(
                                "error",
                                size: 10,
                                weight: .semibold,
                                color: MinkPalette.fail.color,
                                lineLimit: 1
                            )
                            .padding(.horizontal, 6)
                            .frame(height: 17)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(MinkPalette.fail.color.opacity(0.15))
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var settingsFooter: some View {
        Button {
            controller.selectedSection = .sources
        } label: {
            HStack(spacing: 8) {
                MinkIcon(
                    .settings,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: controller.selectedSection == .sources ? MinkPalette.link.color : MinkPalette.sub.color
                )
                .accessibilityHidden(true)

                MinkCrispText(
                    "NuGet Settings…",
                    size: 13,
                    weight: controller.selectedSection == .sources ? .semibold : .regular,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("NuGet Settings…")
        .accessibilityIdentifier("nuget.sidebar.settings")
        .help("Open Package Sources & NuGet Settings")
    }

    // MARK: - Row primitives

    private func sectionHeading(_ title: String) -> some View {
        MinkCrispText(
            title,
            size: 12,
            weight: .semibold,
            color: MinkPalette.sub.color,
            lineLimit: 1
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func sidebarSectionRow(
        title: String,
        icon: MinkIconName,
        section: NuGetSection,
        badgeText: String?,
        badgeColor: Color,
        identifier: String
    ) -> some View {
        let isSelected = controller.selectedSection == section
        return sidebarSelectableRow(
            title: title,
            accessibilityTitle: badgeText.map { "\(title), \($0)" } ?? title,
            icon: icon,
            iconTint: isSelected ? MinkPalette.link.color : MinkPalette.sub.color,
            isSelected: isSelected,
            identifier: identifier,
            helpText: "Open \(title)"
        ) {
            controller.selectedSection = section
        } trailing: {
            if let badgeText {
                MinkCrispText(
                    badgeText,
                    size: 12,
                    weight: .medium,
                    color: badgeColor,
                    lineLimit: 1
                )
            }
        }
    }

    private func sidebarSelectableRow<Trailing: View>(
        title: String,
        accessibilityTitle: String? = nil,
        icon: MinkIconName,
        iconTint: Color,
        isSelected: Bool,
        identifier: String,
        helpText: String,
        action: @escaping () -> Void,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                MinkIcon(
                    icon,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: iconTint
                )
                .accessibilityHidden(true)

                MinkCrispText(
                    title,
                    size: 13,
                    weight: isSelected ? .semibold : .regular,
                    color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                Spacer(minLength: 6)
                trailing()
            }
            .padding(.horizontal, 8)
            .frame(height: 27)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? MinkPalette.selection.color : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
        .help(helpText)
    }
}
