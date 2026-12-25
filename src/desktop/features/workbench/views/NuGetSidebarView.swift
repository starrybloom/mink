import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Shared Visual Studio NuGet UI Primitives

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

enum NuGetFormatters {
    static func formatDownloads(_ count: UInt64?) -> String? {
        guard let count, count > 0 else { return nil }
        if count >= 1_000_000_000 {
            return formatCompact(Double(count) / 1_000_000_000.0, suffix: "B")
        }
        if count >= 1_000_000 {
            return formatCompact(Double(count) / 1_000_000.0, suffix: "M")
        }
        if count >= 1_000 {
            return formatCompact(Double(count) / 1_000.0, suffix: "K")
        }
        return "\(count)"
    }

    static func formatExactDownloads(_ count: UInt64?) -> String? {
        guard let count, count > 0 else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    static func isPrerelease(_ version: String?) -> Bool {
        guard let version, !version.isEmpty else { return false }
        return version.contains("-")
    }

    private static func formatCompact(_ value: Double, suffix: String) -> String {
        if value < 10 {
            let hundredths = (value * 100).rounded() / 100
            if hundredths.truncatingRemainder(dividingBy: 1) == 0 {
                return "\(Int(hundredths))\(suffix)"
            }
            if ((hundredths * 10).rounded() / 10) == hundredths {
                return String(format: "%.1f%@", hundredths, suffix)
            }
            return String(format: "%.2f%@", hundredths, suffix)
        }
        if value < 100 {
            let tenths = (value * 10).rounded() / 10
            if tenths.truncatingRemainder(dividingBy: 1) == 0 {
                return "\(Int(tenths))\(suffix)"
            }
            return String(format: "%.1f%@", tenths, suffix)
        }
        return "\(Int(value.rounded()))\(suffix)"
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        if lhs.caseInsensitiveCompare(rhs) == .orderedSame { return .orderedSame }
        let lhsParts = splitSemVer(lhs)
        let rhsParts = splitSemVer(rhs)
        let maxCount = max(lhsParts.numeric.count, rhsParts.numeric.count)
        for index in 0..<maxCount {
            let a = index < lhsParts.numeric.count ? lhsParts.numeric[index] : 0
            let b = index < rhsParts.numeric.count ? rhsParts.numeric[index] : 0
            if a != b {
                return a < b ? .orderedAscending : .orderedDescending
            }
        }
        switch (lhsParts.prerelease, rhsParts.prerelease) {
        case (nil, nil): return .orderedSame
        case (.some, nil): return .orderedAscending
        case (nil, .some): return .orderedDescending
        case let (.some(a), .some(b)):
            return a.localizedStandardCompare(b)
        }
    }

    private static func splitSemVer(_ version: String) -> (numeric: [Int], prerelease: String?) {
        let clean = version.split(separator: "+", maxSplits: 1).first.map(String.init) ?? version
        let dashParts = clean.split(separator: "-", maxSplits: 1)
        let core = String(dashParts[0])
        let pre = dashParts.count > 1 ? String(dashParts[1]) : nil
        let nums = core.split(separator: ".").map { Int($0) ?? 0 }
        return (nums, pre)
    }

    /// Returns a compact pill only for non-standard provenance (returns `nil`
    /// for standard inline references so rows stay visually quiet like VS).
    static func shortProvenanceBadge(_ provenance: NuGetVersionProvenance) -> (String, NuGetTone)? {
        switch provenance {
        case .inline: return nil
        case .centralInherited: return ("Central", .neutral)
        case .centralOverride: return ("Override", .info)
        case .conditional: return ("Conditional", .warning)
        case .unresolved: return ("Unresolved", .danger)
        }
    }

    static func fullProvenanceBadge(_ provenance: NuGetVersionProvenance) -> (String, NuGetTone) {
        switch provenance {
        case .inline: return ("Inline", .info)
        case .centralInherited: return ("Central · inherited", .neutral)
        case .centralOverride: return ("Central override", .info)
        case .conditional: return ("Conditional", .warning)
        case .unresolved: return ("Unresolved version", .danger)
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
            size: 10.5,
            weight: .semibold,
            color: tone.foreground,
            lineLimit: 1
        )
        .padding(.horizontal, 6)
        .frame(height: 19)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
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
    var compact: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 4 : 5) {
                if let icon {
                    MinkIcon(
                        icon,
                        size: compact ? 11.5 : 12.5,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: labelColor
                    )
                    .accessibilityHidden(true)
                }
                MinkCrispText(
                    title,
                    size: compact ? 11 : 12,
                    weight: role == .primary ? .semibold : .medium,
                    color: labelColor,
                    horizontalAlignment: .center,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .padding(.horizontal, compact ? 8 : 11)
            .frame(height: compact ? 23 : 26)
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
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isEnabled ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.controlInactiveFill.color)
        case .secondary, .destructive:
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(isHovered && isEnabled ? MinkPalette.controlHoverFill.color : MinkPalette.controlFace.color)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                )
        }
    }
}

@MainActor
struct NuGetIconButton: View {
    let icon: MinkIconName
    let label: String
    let identifier: String
    var isActive: Bool = false
    var isEnabled: Bool = true
    var showsAlertDot: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                MinkIcon(
                    icon,
                    size: 14,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: isActive ? MinkPalette.link.color : MinkPalette.ink.color
                )
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(backgroundColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            isActive ? MinkPalette.link.color.opacity(0.35) : Color.clear,
                            lineWidth: 1
                        )
                )
                .accessibilityHidden(true)

                if showsAlertDot {
                    ZStack {
                        Circle()
                            .fill(MinkPalette.bar.color)
                            .frame(width: 8, height: 8)
                        Circle()
                            .fill(MinkPalette.fail.color)
                            .frame(width: 6, height: 6)
                    }
                    .offset(x: -2, y: 2)
                    .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : MinkInteractionState.disabled.appearance.contentOpacity)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .help(helpText ?? label)
    }

    private var backgroundColor: Color {
        if isActive {
            return MinkPalette.selection.color
        }
        if isHovered && isEnabled {
            return MinkPalette.hoverHighlightFill.color
        }
        return Color.clear
    }
}

@MainActor
struct NuGetPackageIcon: View {
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size >= 34 ? 7 : 6, style: .continuous)
                .fill(MinkPalette.controlFace.color)
            RoundedRectangle(cornerRadius: size >= 34 ? 7 : 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            MinkIcon(
                .package,
                size: size >= 34 ? 18 : 14,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.iconNuGet.color
            )
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@MainActor
struct NuGetBanner<Trailing: View>: View {
    let icon: MinkIconName
    let tone: NuGetTone
    let title: String
    let detail: String
    var identifier: String? = nil
    var dismissIdentifier: String? = nil
    var onDismiss: (() -> Void)? = nil
    @ViewBuilder let trailing: () -> Trailing

    init(
        icon: MinkIconName,
        tone: NuGetTone,
        title: String,
        detail: String,
        identifier: String? = nil,
        dismissIdentifier: String? = nil,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.icon = icon
        self.tone = tone
        self.title = title
        self.detail = detail
        self.identifier = identifier
        self.dismissIdentifier = dismissIdentifier
        self.onDismiss = onDismiss
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            MinkIcon(
                icon,
                size: 14,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: tone.foreground
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    title,
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
                if !detail.isEmpty {
                    MinkCrispText(
                        detail,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing()

            if let onDismiss {
                NuGetIconButton(
                    icon: .x,
                    label: "Dismiss",
                    identifier: dismissIdentifier ?? "nuget.banner.dismiss",
                    helpText: "Dismiss notice",
                    action: onDismiss
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.background)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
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

/// Proportional 2-column Visual Studio NuGet split pane (54% left package list /
/// 46% right detail pane separated by a crisp 1pt hairline divider).
@MainActor
struct NuGetSplitPane<Left: View, Right: View>: View {
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right

    var body: some View {
        GeometryReader { proxy in
            let listWidth: CGFloat = {
                let total = proxy.size.width
                if total < 700 {
                    return max(240, total * 0.5)
                }
                let maxLeft = min(660, total - 360)
                return min(maxLeft, max(340, total * 0.54))
            }()
            HStack(spacing: 0) {
                left()
                    .frame(width: listWidth, height: proxy.size.height, alignment: .topLeading)
                    .background(MinkPalette.canvas.color)

                MinkHairlineDivider(axis: .vertical, color: MinkPalette.line)

                right()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(MinkPalette.canvas.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Dense Visual Studio package list row with subtle bottom hairline, hover
/// highlight, selection tint, and crisp 2pt leading accent bar when selected.
@MainActor
struct NuGetSelectablePackageRow<Content: View>: View {
    let isSelected: Bool
    let accessibilityLabel: String
    let identifier: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(isSelected ? MinkPalette.link.color : Color.clear)
                    .frame(width: 2)
                    .accessibilityHidden(true)

                content()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            }
            .background(rowFill)
            .overlay(alignment: .bottom) {
                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    .opacity(0.65)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var rowFill: Color {
        if isSelected { return MinkPalette.selection.color }
        if isHovered { return MinkPalette.hoverHighlightFill.color }
        return Color.clear
    }
}

/// Compact native `Menu` version picker matching Visual Studio's Version dropdown.
@MainActor
struct NuGetVersionDropdown: View {
    let selectedVersion: String
    let versions: [String]
    var latestStableVersion: String? = nil
    var installedVersion: String? = nil
    var expandsFullWidth: Bool = false
    var identifier: String = "nuget.detail.versionPicker"
    let onSelect: (String) -> Void

    private var displayTitle: String {
        if selectedVersion.isEmpty { return "Select version" }
        if let latest = latestStableVersion,
           !latest.isEmpty,
           selectedVersion.caseInsensitiveCompare(latest) == .orderedSame {
            return "Latest stable \(selectedVersion)"
        }
        return selectedVersion
    }

    var body: some View {
        Menu {
            ForEach(versions, id: \.self) { version in
                Button {
                    onSelect(version)
                } label: {
                    Text(menuLabel(for: version))
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(displayTitle)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                MinkIcon(
                    .chevronDown,
                    size: 11,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(
                minWidth: expandsFullWidth ? 120 : 165,
                maxWidth: expandsFullWidth ? .infinity : 230,
                minHeight: 26,
                maxHeight: 26
            )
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
        .frame(maxWidth: expandsFullWidth ? .infinity : nil)
        .fixedSize(horizontal: !expandsFullWidth, vertical: false)
        .accessibilityLabel("Version: \(displayTitle)")
        .accessibilityIdentifier(identifier)
        .help("Choose package version")
    }

    private func menuLabel(for version: String) -> String {
        var tags: [String] = []
        if let latest = latestStableVersion,
           version.caseInsensitiveCompare(latest) == .orderedSame {
            tags.append("Latest stable")
        }
        if let installed = installedVersion,
           version.caseInsensitiveCompare(installed) == .orderedSame {
            tags.append("Installed")
        }
        if version.contains("-") {
            tags.append("Prerelease")
        }
        if tags.isEmpty { return version }
        return "\(version) (\(tags.joined(separator: ", ")))"
    }
}

/// Visual Studio Solution-level Project Table (`Project | Framework | Installed | Action`)
/// used whenever `All Projects` (`controller.selectedProject == nil`) is active.
@MainActor
struct NuGetSolutionProjectTable: View {
    let projects: [NuGetProjectItem]
    let packageID: String
    let referencesByProjectPath: [String: NuGetProjectReferencesReport]
    let selectedProjectPath: String?
    let targetVersion: String?
    let onSelectProject: (String) -> Void
    let onQuickInstall: (NuGetProjectItem, String) -> Void
    let onQuickUpdate: (NuGetProjectItem, String) -> Void
    let onQuickUninstall: (NuGetProjectItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row
            HStack(spacing: 8) {
                MinkCrispText("Project", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                MinkCrispText("Framework", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 68, alignment: .leading)
                MinkCrispText("Installed", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 96, alignment: .leading)
                MinkCrispText("Action", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                    .frame(width: 72, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(MinkPalette.console.color)

            ForEach(projects) { project in
                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                projectRow(project)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.canvas.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.detail.projectTable")
    }

    private func projectRow(_ project: NuGetProjectItem) -> some View {
        let isSelected = selectedProjectPath == project.path
        let ref = referencesByProjectPath[project.path]?.directReferences.first {
            $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
        }
        let installedVersion = ref.flatMap { $0.resolvedVersion ?? $0.declaredVersion }
        let frameworkLabel = project.frameworks.first ?? "—"
        let provenanceTag = ref.flatMap { NuGetFormatters.shortProvenanceBadge($0.provenance) }

        return HStack(spacing: 8) {
            Button {
                onSelectProject(project.path)
            } label: {
                HStack(spacing: 6) {
                    MinkIcon(
                        isSelected ? .circleCheck : .circle,
                        size: 12,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: isSelected ? MinkPalette.link.color : MinkPalette.sub.color
                    )
                    .accessibilityHidden(true)

                    MinkCrispText(
                        project.name,
                        size: 12,
                        weight: isSelected ? .semibold : .regular,
                        color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(project.name), \(installedVersion ?? "Not installed")")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("nuget.detail.projectRow.\(project.name)")

            MinkCrispText(
                frameworkLabel,
                size: 11,
                weight: .regular,
                color: isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color,
                lineLimit: 1
            )
            .frame(width: 68, alignment: .leading)

            HStack(spacing: 4) {
                if let ref {
                    MinkCrispText(
                        installedVersion ?? "Unresolved",
                        size: 11.5,
                        weight: .medium,
                        color: ref.provenance == .unresolved
                            ? MinkPalette.fail.color
                            : (isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color),
                        lineLimit: 1
                    )
                    if let tag = provenanceTag {
                        NuGetBadge(text: tag.0, tone: tag.1)
                    }
                } else {
                    MinkCrispText("—", size: 11.5, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                }
            }
            .frame(width: 96, alignment: .leading)

            Group {
                if let ref {
                    if let target = targetVersion,
                       !target.isEmpty,
                       let current = installedVersion,
                       current.caseInsensitiveCompare(target) != .orderedSame {
                        NuGetActionButton(
                            title: NuGetFormatters.compareVersions(target, current) == .orderedAscending ? "Downgrade" : "Update",
                            role: .secondary,
                            identifier: "nuget.detail.projectAction.update.\(project.name)",
                            compact: true
                        ) {
                            onQuickUpdate(project, target)
                        }
                    } else if ref.isEditableDirect {
                        NuGetActionButton(
                            title: "Uninstall",
                            role: .destructive,
                            identifier: "nuget.detail.projectAction.uninstall.\(project.name)",
                            compact: true
                        ) {
                            onQuickUninstall(project)
                        }
                    } else {
                        MinkCrispText("—", size: 11, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                    }
                } else if let target = targetVersion, !target.isEmpty {
                    NuGetActionButton(
                        title: "Install",
                        role: .secondary,
                        identifier: "nuget.detail.projectAction.install.\(project.name)",
                        compact: true
                    ) {
                        onQuickInstall(project, target)
                    }
                } else {
                    MinkCrispText("—", size: 11, weight: .regular, color: MinkPalette.sub.color, lineLimit: 1)
                }
            }
            .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 32)
        .background(isSelected ? MinkPalette.selection.color : Color.clear)
    }
}

@MainActor
struct NuGetMetadataRow: View {
    let label: String
    let value: String
    var note: String? = nil
    var linkIdentifier: String? = nil
    var onLinkTap: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            MinkCrispText(
                label,
                size: 11.5,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            .frame(width: 100, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                if let onLinkTap {
                    Button(action: onLinkTap) {
                        MinkCrispText(
                            value,
                            size: 12,
                            weight: .medium,
                            color: MinkPalette.link.color,
                            horizontalAlignment: .leading,
                            lineLimit: 2
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(label): \(value)")
                    .accessibilityIdentifier(linkIdentifier ?? "nuget.detail.link.\(label)")
                } else {
                    MinkCrispText(
                        value,
                        size: 12,
                        weight: .medium,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
                if let note, !note.isEmpty {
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
        .padding(.vertical, 5)
    }
}

@MainActor
struct NuGetEmptyCenterState<Actions: View>: View {
    let icon: MinkIconName
    var tone: NuGetTone = .info
    let title: String
    let subtitle: String
    var detail: String? = nil
    let identifier: String
    @ViewBuilder let actions: () -> Actions

    init(
        icon: MinkIconName,
        tone: NuGetTone = .info,
        title: String,
        subtitle: String,
        detail: String? = nil,
        identifier: String,
        @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }
    ) {
        self.icon = icon
        self.tone = tone
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.identifier = identifier
        self.actions = actions
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(tone.background)
                    MinkIcon(
                        icon,
                        size: 22,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: tone.foreground
                    )
                }
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)

                MinkCrispText(
                    title,
                    size: 16,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .center,
                    lineLimit: nil
                )
                .accessibilityIdentifier(identifier)

                MinkCrispText(
                    subtitle,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .center,
                    lineLimit: nil
                )
                .frame(maxWidth: 460)

                if let detail, !detail.isEmpty {
                    MinkCrispText(
                        detail,
                        size: 11,
                        weight: .regular,
                        family: .monospaced,
                        color: tone == .danger ? MinkPalette.fail.color : MinkPalette.sub.color,
                        horizontalAlignment: .center,
                        lineLimit: nil
                    )
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(tone == .danger ? NuGetTone.danger.background : MinkPalette.bar.color)
                    )
                    .frame(maxWidth: 520)
                }

                HStack(spacing: 8) {
                    actions()
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)

            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MinkPalette.canvas.color)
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

// MARK: - Responsive NuGetSidebarView

/// Slim, responsive NuGet sidebar synced with `NuGetManagerView`.
/// `width` provides the default preferred sidebar width for `WorkbenchView`,
/// while the view itself adapts cleanly to any width without clipping.
@MainActor
public struct NuGetSidebarView: View {
    public static let width: CGFloat = 240

    @Bindable private var controller: NuGetController

    public init(controller: NuGetController) {
        self.controller = controller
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
                VStack(alignment: .leading, spacing: 12) {
                    packagesSection
                    projectsSection
                    sourcesSection
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }

            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)

            settingsFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.bar.color)
        .overlay(alignment: .trailing) {
            MinkHairlineDivider(axis: .vertical, color: MinkPalette.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sidebar")
    }

    private var sidebarHeader: some View {
        HStack(spacing: 7) {
            MinkIcon(
                .package,
                size: 15,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.iconNuGet.color
            )
            .accessibilityHidden(true)

            MinkCrispText(
                "NuGet Manager",
                size: 13.5,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1,
                truncationMode: .tail
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }

    private var packagesSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            sectionHeading("Packages")

            sidebarSectionRow(
                title: "Browse",
                icon: .search,
                section: .browse,
                badgeText: nil,
                badgeColor: MinkPalette.sub.color,
                identifier: "nuget.sidebar.section.browse"
            )

            sidebarSectionRow(
                title: "Installed",
                icon: .packageCheck,
                section: .installed,
                badgeText: "\(installedCount)",
                badgeColor: MinkPalette.sub.color,
                identifier: "nuget.sidebar.section.installed"
            )

            sidebarSectionRow(
                title: "Updates",
                icon: .circleArrowUp,
                section: .updates,
                badgeText: availableUpdatesCount > 0 ? "\(availableUpdatesCount)" : nil,
                badgeColor: MinkPalette.link.color,
                identifier: "nuget.sidebar.section.updates"
            )

            sidebarSectionRow(
                title: "Consolidate",
                icon: .layers,
                section: .consolidate,
                badgeText: consolidateDriftCount > 0 ? "\(consolidateDriftCount)" : nil,
                badgeColor: MinkPalette.warn.color,
                identifier: "nuget.sidebar.section.consolidate"
            )
        }
    }

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            sectionHeading("Projects")

            sidebarSelectableRow(
                title: "All Projects",
                icon: .boxes,
                iconTint: MinkPalette.iconSolution.color,
                isSelected: controller.selectedProjectPath == nil,
                identifier: "nuget.sidebar.project.all",
                helpText: "Manage packages at solution level"
            ) {
                controller.selectedProjectPath = nil
            } trailing: {
                EmptyView()
            }

            LazyVStack(alignment: .leading, spacing: 1) {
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

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button {
                controller.selectedSection = .sources
            } label: {
                HStack(spacing: 6) {
                    MinkCrispText(
                        "Package Sources",
                        size: 11.5,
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
                                size: 10.5,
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

            LazyVStack(alignment: .leading, spacing: 1) {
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
                            controller.browseSelectedSourceIfTrusted()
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
                            .padding(.horizontal, 5)
                            .frame(height: 16)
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
                            .padding(.horizontal, 5)
                            .frame(height: 16)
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

    private var settingsFooter: some View {
        Button {
            controller.selectedSection = .sources
        } label: {
            HStack(spacing: 8) {
                MinkIcon(
                    .settings,
                    size: 13.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: controller.selectedSection == .sources ? MinkPalette.link.color : MinkPalette.sub.color
                )
                .accessibilityHidden(true)

                MinkCrispText(
                    "NuGet Settings…",
                    size: 12.5,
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

    private func sectionHeading(_ title: String) -> some View {
        MinkCrispText(
            title,
            size: 11.5,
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
                    size: 11.5,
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
            HStack(spacing: 7) {
                MinkIcon(
                    icon,
                    size: 13.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: iconTint
                )
                .accessibilityHidden(true)

                MinkCrispText(
                    title,
                    size: 12.5,
                    weight: isSelected ? .semibold : .regular,
                    color: isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                Spacer(minLength: 4)
                trailing()
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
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
