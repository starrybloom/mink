import AppKit
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Local Package Icon Image Cache

@MainActor
private enum NuGetLocalIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    static func image(atPath path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: path),
              let loaded = NSImage(contentsOfFile: path),
              loaded.isValid,
              loaded.size.width > 0,
              loaded.size.height > 0 else {
            return nil
        }
        cache.setObject(loaded, forKey: key)
        return loaded
    }
}

// MARK: - Shared Visual Studio Package Icon

enum NuGetPackageIconBadge: Equatable {
    case none
    case installedUpToDate
    case updateAvailable
}

/// Visual Studio–style 32×32 package icon with 3-tier loading
/// (local cache image → remote iconURL → crisp `.NET` / monogram fallback),
/// bottom-right green ✓ / blue ↑ overlay badge, and optional `Prerelease` label.
@MainActor
struct NuGetPackageIconView: View {
    let packageID: String
    var localIconPath: String? = nil
    var iconURL: String? = nil
    var size: CGFloat = 32
    var badge: NuGetPackageIconBadge = .none
    var isPrerelease: Bool = false
    var isSelected: Bool = false

    private var remoteURL: URL? {
        guard let iconURL, !iconURL.isEmpty,
              let url = URL(string: iconURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }

    var body: some View {
        VStack(spacing: 2) {
            ZStack(alignment: .bottomTrailing) {
                iconGraphic
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                if badge != .none {
                    badgeOverlay
                        .offset(x: 3, y: 3)
                }
            }
            .frame(width: size, height: size)

            if isPrerelease {
                MinkCrispText(
                    "Prerelease",
                    size: 9,
                    weight: .regular,
                    color: isSelected ? MinkPalette.onPrimary.color.opacity(0.92) : MinkPalette.sub.color,
                    horizontalAlignment: .center,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
        }
        .frame(width: isPrerelease ? max(size, 44) : size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var iconGraphic: some View {
        if let nsImage = NuGetLocalIconCache.image(atPath: localIconPath) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .background(Color.white.opacity(0.06))
        } else if let remoteURL {
            AsyncImage(url: remoteURL) { phase in
                switch phase {
                case let .success(image):
                    image
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                case .empty, .failure:
                    fallbackTile
                @unknown default:
                    fallbackTile
                }
            }
        } else {
            fallbackTile
        }
    }

    @ViewBuilder
    private var fallbackTile: some View {
        let lower = packageID.lowercased()
        if lower.hasPrefix("microsoft.") || lower.hasPrefix("system.") || lower.hasPrefix("entityframework") {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(red: 0.318, green: 0.169, blue: 0.831)) // Official .NET purple #512BD4
                Text(".NET")
                    .font(.system(size: size * 0.30, weight: .bold, design: .default))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        } else if lower.hasPrefix("newtonsoft.") {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(red: 0.13, green: 0.15, blue: 0.20))
                MinkIcon(
                    .rocket,
                    size: size * 0.54,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: .white
                )
            }
        } else {
            let style = Self.fallbackStyle(for: packageID)
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(style.fill)
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(style.border, lineWidth: 1)
                Text(Self.monogram(for: packageID))
                    .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
                    .foregroundStyle(style.foreground)
                    .lineLimit(1)
            }
        }
    }

    private var badgeOverlay: some View {
        let fill: Color = badge == .installedUpToDate
            ? Color(red: 0.08, green: 0.56, blue: 0.20)
            : Color(red: 0.04, green: 0.47, blue: 0.84)
        let icon: MinkIconName = badge == .installedUpToDate ? .check : .arrowUp
        return ZStack {
            Circle()
                .fill(isSelected ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.canvas.color)
                .frame(width: 15, height: 15)
            Circle()
                .fill(fill)
                .frame(width: 13, height: 13)
            MinkIcon(
                icon,
                size: 8.5,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: .white
            )
        }
    }

    private static func monogram(for packageID: String) -> String {
        let parts = packageID
            .split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" })
            .map(String.init)
            .filter { !$0.isEmpty }
        if parts.count >= 2 {
            let a = parts[0].prefix(1).uppercased()
            let b = parts[1].prefix(1).uppercased()
            return "\(a)\(b)"
        }
        if let first = parts.first {
            return String(first.prefix(2)).uppercased()
        }
        return "PK"
    }

    private static func fallbackStyle(for packageID: String) -> (fill: Color, border: Color, foreground: Color) {
        let palette: [(Color, Color)] = [
            (Color(red: 0.11, green: 0.45, blue: 0.76), Color(red: 0.08, green: 0.36, blue: 0.62)),
            (Color(red: 0.09, green: 0.53, blue: 0.44), Color(red: 0.06, green: 0.42, blue: 0.35)),
            (Color(red: 0.58, green: 0.35, blue: 0.10), Color(red: 0.46, green: 0.27, blue: 0.07)),
            (Color(red: 0.48, green: 0.24, blue: 0.65), Color(red: 0.38, green: 0.18, blue: 0.52)),
            (Color(red: 0.68, green: 0.22, blue: 0.29), Color(red: 0.54, green: 0.16, blue: 0.22)),
            (Color(red: 0.18, green: 0.42, blue: 0.48), Color(red: 0.13, green: 0.33, blue: 0.38)),
        ]
        var hash: UInt64 = 5381
        for byte in packageID.lowercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        let chosen = palette[Int(hash % UInt64(palette.count))]
        return (chosen.0, chosen.1, .white)
    }
}

// MARK: - Visual Studio Package List Row

enum NuGetRowTrailingVersion {
    case single(String, color: Color? = nil)
    case stacked(installed: String, latest: String)
    case unknown
}

/// Visual Studio–fidelity package list row shared across Browse, Installed,
/// Updates, and Consolidate.
@MainActor
struct NuGetPackageListRow: View {
    let packageID: String
    var ownersOrAuthors: String? = nil
    var downloadsText: String? = nil
    var verified: Bool = false
    var descriptionText: String? = nil
    var localIconPath: String? = nil
    var iconURL: String? = nil
    var iconBadge: NuGetPackageIconBadge = .none
    var isPrerelease: Bool = false
    var provenancePill: (String, NuGetTone)? = nil
    var trailingVersion: NuGetRowTrailingVersion
    var isSelected: Bool
    var accessibilityLabel: String
    var identifier: String
    let action: () -> Void

    @State private var isHovered = false

    private var primaryColor: Color {
        isSelected ? MinkPalette.onPrimary.color : MinkPalette.ink.color
    }

    private var secondaryColor: Color {
        isSelected ? MinkPalette.onPrimary.color.opacity(0.86) : MinkPalette.sub.color
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                NuGetPackageIconView(
                    packageID: packageID,
                    localIconPath: localIconPath,
                    iconURL: iconURL,
                    size: 32,
                    badge: iconBadge,
                    isPrerelease: isPrerelease,
                    isSelected: isSelected
                )
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    // Line 1: PackageID + verified checkmark + by owners + downloads + optional pill
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        headerMetadataLine
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let pill = provenancePill {
                            rowProvenancePill(pill.0, tone: pill.1)
                        }
                    }

                    // Line 2: Description (1–2 lines)
                    if let descriptionText, !descriptionText.isEmpty {
                        Text(descriptionText)
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                            .foregroundStyle(secondaryColor)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                trailingVersionColumn
                    .padding(.top, 1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            .background(rowBackground)
            .overlay(alignment: .bottom) {
                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    .opacity(isSelected ? 0.25 : 0.65)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var rowBackground: Color {
        if isSelected { return MinkPalette.dialogPrimaryButtonFill.color }
        if isHovered { return MinkPalette.hoverHighlightFill.color }
        return Color.clear
    }

    @ViewBuilder
    private var headerMetadataLine: some View {
        HStack(alignment: .center, spacing: 4) {
            Text(packageID)
                .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                .foregroundStyle(primaryColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(2)

            if verified {
                MinkIcon(
                    .circleCheck,
                    size: 12,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: isSelected ? MinkPalette.onPrimary.color : MinkPalette.link.color
                )
                .accessibilityHidden(true)
                .layoutPriority(2)
            }

            if let metaLine = composedAuthorsDownloadsText {
                metaLine
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
            }
        }
        .accessibilityHidden(true)
    }

    private var composedAuthorsDownloadsText: Text? {
        let cleanAuthors = ownersOrAuthors?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanDownloads = downloadsText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanAuthors.isEmpty || !cleanDownloads.isEmpty else { return nil }

        var pieces: [Text] = []
        if !cleanAuthors.isEmpty {
            pieces.append(
                Text("by ")
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                    .foregroundColor(secondaryColor)
            )
            pieces.append(
                Text(cleanAuthors)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                    .foregroundColor(isSelected ? MinkPalette.onPrimary.color.opacity(0.92) : MinkPalette.link.color)
            )
        }
        if !cleanDownloads.isEmpty {
            if !cleanAuthors.isEmpty {
                pieces.append(
                    Text(", ")
                        .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                        .foregroundColor(secondaryColor)
                )
            }
            pieces.append(
                Text(cleanDownloads)
                    .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                    .foregroundColor(primaryColor)
            )
            pieces.append(
                Text(" downloads")
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                    .foregroundColor(secondaryColor)
            )
        }
        return pieces.reduce(Text(""), +)
    }

    private func rowProvenancePill(_ text: String, tone: NuGetTone) -> some View {
        MinkCrispText(
            text,
            size: 10,
            weight: .semibold,
            color: isSelected ? MinkPalette.onPrimary.color : tone.foreground,
            lineLimit: 1,
            accessibilityHidden: true
        )
        .padding(.horizontal, 5)
        .frame(height: 17)
        .background(
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(isSelected ? Color.white.opacity(0.22) : tone.background)
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var trailingVersionColumn: some View {
        switch trailingVersion {
        case let .single(version, customColor):
            Text(version)
                .font(MinkTypography.font(size: 12.5, weight: .medium, family: .ui).monospacedDigit())
                .foregroundStyle(isSelected ? MinkPalette.onPrimary.color : (customColor ?? MinkPalette.ink.color))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)

        case let .stacked(installed, latest):
            VStack(alignment: .trailing, spacing: 3) {
                Text(installed)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui).monospacedDigit())
                    .foregroundStyle(isSelected ? MinkPalette.onPrimary.color.opacity(0.88) : MinkPalette.sub.color)
                    .lineLimit(1)
                Text(latest)
                    .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui).monospacedDigit())
                    .foregroundStyle(isSelected ? MinkPalette.onPrimary.color : MinkPalette.ink.color)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityHidden(true)

        case .unknown:
            HStack(spacing: 3) {
                MinkIcon(
                    .triangleAlert,
                    size: 11,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: isSelected ? MinkPalette.onPrimary.color : MinkPalette.warn.color
                )
                Text("Unknown")
                    .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                    .foregroundStyle(isSelected ? MinkPalette.onPrimary.color : MinkPalette.warn.color)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Native Markdown Renderer for Package README

@MainActor
struct NuGetMarkdownView: View {
    let markdown: String

    private enum Block: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case codeBlock(id: Int, code: String)
        case bullet(id: Int, text: String)
        case paragraph(id: Int, text: String)
        case divider(id: Int)

        var id: Int {
            switch self {
            case let .heading(id, _, _),
                 let .codeBlock(id, _),
                 let .bullet(id, _),
                 let .paragraph(id, _),
                 let .divider(id):
                return id
            }
        }
    }

    private var blocks: [Block] {
        Self.parseBlocks(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case let .heading(_, level, text):
                    let size: CGFloat = level == 1 ? 18 : (level == 2 ? 15 : 13.5)
                    VStack(alignment: .leading, spacing: 4) {
                        inlineMarkdownText(text, size: size, weight: .semibold)
                        if level == 1 {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        }
                    }
                    .padding(.top, level == 1 ? 2 : 6)

                case let .codeBlock(_, code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                            .foregroundStyle(MinkPalette.code.color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.bar.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )

                case let .bullet(_, text):
                    HStack(alignment: .top, spacing: 7) {
                        Text("•")
                            .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                            .foregroundStyle(MinkPalette.sub.color)
                        inlineMarkdownText(text, size: 12.5, weight: .regular)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 6)

                case let .paragraph(_, text):
                    inlineMarkdownText(text, size: 12.5, weight: .regular)
                        .frame(maxWidth: .infinity, alignment: .leading)

                case .divider:
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func inlineMarkdownText(_ raw: String, size: CGFloat, weight: MinkTypography.Weight) -> some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: raw, options: options) {
            Text(attributed)
                .font(MinkTypography.font(size: size, weight: weight, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .tint(MinkPalette.link.color)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(raw)
                .font(MinkTypography.font(size: size, weight: weight, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func parseBlocks(_ source: String) -> [Block] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [Block] = []
        var nextID = 0
        var inCodeFence = false
        var codeBuffer: [String] = []
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphBuffer.removeAll()
            guard !joined.isEmpty else { return }
            result.append(.paragraph(id: nextID, text: joined))
            nextID += 1
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    result.append(.codeBlock(id: nextID, code: codeBuffer.joined(separator: "\n")))
                    nextID += 1
                    codeBuffer.removeAll()
                    inCodeFence = false
                } else {
                    flushParagraph()
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeBuffer.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                result.append(.divider(id: nextID))
                nextID += 1
                continue
            }

            if trimmed.hasPrefix("### ") {
                flushParagraph()
                result.append(.heading(id: nextID, level: 3, text: String(trimmed.dropFirst(4))))
                nextID += 1
                continue
            }
            if trimmed.hasPrefix("## ") {
                flushParagraph()
                result.append(.heading(id: nextID, level: 2, text: String(trimmed.dropFirst(3))))
                nextID += 1
                continue
            }
            if trimmed.hasPrefix("# ") {
                flushParagraph()
                result.append(.heading(id: nextID, level: 1, text: String(trimmed.dropFirst(2))))
                nextID += 1
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                result.append(.bullet(id: nextID, text: String(trimmed.dropFirst(2))))
                nextID += 1
                continue
            }

            // Skip raw HTML badge images / pure markdown image-only lines gracefully
            if trimmed.hasPrefix("[![") && trimmed.hasSuffix(")") {
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        if inCodeFence && !codeBuffer.isEmpty {
            result.append(.codeBlock(id: nextID, code: codeBuffer.joined(separator: "\n")))
            nextID += 1
        }
        flushParagraph()
        return result
    }
}

// MARK: - Expandable Visual Studio Dependencies Tree

@MainActor
struct NuGetDependenciesTreeView: View {
    let groups: [NuGetDependencyGroup]
    var isLoading: Bool = false

    @State private var isRootExpanded = true
    @State private var collapsedFrameworks: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                isRootExpanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(
                        isRootExpanded ? .chevronDown : .chevronRight,
                        size: 11,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.sub.color
                    )
                    .accessibilityHidden(true)

                    MinkCrispText(
                        "Dependencies",
                        size: 12,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("nuget.detail.dependenciesToggle")

            if isRootExpanded {
                if isLoading && groups.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                        MinkCrispText(
                            "Loading dependencies…",
                            size: 11.5,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1
                        )
                    }
                    .padding(.leading, 18)
                } else if groups.isEmpty {
                    MinkCrispText(
                        "No dependencies",
                        size: 11.5,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    .padding(.leading, 18)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                            let tfm = group.targetFramework.isEmpty ? "Any,Version=v0.0" : group.targetFramework
                            let isGroupExpanded = !collapsedFrameworks.contains(tfm)

                            VStack(alignment: .leading, spacing: 2) {
                                Button {
                                    if collapsedFrameworks.contains(tfm) {
                                        collapsedFrameworks.remove(tfm)
                                    } else {
                                        collapsedFrameworks.insert(tfm)
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        MinkIcon(
                                            isGroupExpanded ? .chevronDown : .chevronRight,
                                            size: 10,
                                            accessibilityLabel: nil,
                                            appliesBakedRotation: false,
                                            tint: MinkPalette.sub.color
                                        )
                                        .accessibilityHidden(true)

                                        MinkCrispText(
                                            tfm,
                                            size: 11.5,
                                            weight: .medium,
                                            color: MinkPalette.ink.color,
                                            lineLimit: 1
                                        )
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if isGroupExpanded {
                                    if group.dependencies.isEmpty {
                                        MinkCrispText(
                                            "No dependencies",
                                            size: 11.5,
                                            weight: .regular,
                                            color: MinkPalette.sub.color,
                                            lineLimit: 1
                                        )
                                        .padding(.leading, 18)
                                    } else {
                                        VStack(alignment: .leading, spacing: 2) {
                                            ForEach(group.dependencies, id: \.self) { dep in
                                                let line = dep.versionRange.isEmpty
                                                    ? dep.packageID
                                                    : "\(dep.packageID) (\(dep.versionRange))"
                                                MinkCrispText(
                                                    line,
                                                    size: 11.5,
                                                    weight: .regular,
                                                    color: MinkPalette.ink.color,
                                                    lineLimit: 1,
                                                    truncationMode: .tail
                                                )
                                            }
                                        }
                                        .padding(.leading, 18)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.leading, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.detail.dependencies")
    }
}

// MARK: - Visual Studio Solution Project Checklist Table

@MainActor
struct NuGetVSProjectChecklistTable: View {
    let projects: [NuGetProjectItem]
    let packageID: String
    let referencesByProjectPath: [String: NuGetProjectReferencesReport]
    @Binding var checkedProjectPaths: Set<String>
    @Binding var activeProjectPath: String?

    private var distinctInstalledCount: Int {
        var versions = Set<String>()
        for project in projects {
            if let ref = directReference(for: project) {
                versions.insert(ref.resolvedVersion ?? ref.declaredVersion ?? "Unresolved")
            }
        }
        return versions.count
    }

    private var allChecked: Bool {
        !projects.isEmpty && projects.allSatisfy { checkedProjectPaths.contains($0.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MinkCrispText(
                "Versions: \(distinctInstalledCount)",
                size: 11.5,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )

            VStack(alignment: .leading, spacing: 0) {
                // Header row
                HStack(spacing: 0) {
                    Button {
                        if allChecked {
                            checkedProjectPaths.removeAll()
                        } else {
                            checkedProjectPaths = Set(projects.map(\.path))
                        }
                    } label: {
                        checkboxGlyph(isChecked: allChecked)
                            .frame(width: 28, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(allChecked ? "Deselect all projects" : "Select all projects")
                    .accessibilityIdentifier("nuget.detail.projectTable.selectAll")

                    MinkHairlineDivider(axis: .vertical, color: MinkPalette.line)
                    headerCell("Project")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    MinkHairlineDivider(axis: .vertical, color: MinkPalette.line)
                    headerCell("Version")
                        .frame(width: 72, alignment: .leading)
                    MinkHairlineDivider(axis: .vertical, color: MinkPalette.line)
                    headerCell("Installed")
                        .frame(width: 74, alignment: .leading)
                    MinkHairlineDivider(axis: .vertical, color: MinkPalette.line)
                    headerCell("Package Level")
                        .frame(width: 92, alignment: .leading)
                }
                .frame(height: 24)
                .background(MinkPalette.bar.color)
                .overlay(alignment: .bottom) {
                    MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                }

                // Rows
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(projects) { project in
                            projectRow(project)
                        }
                    }
                }
                .frame(minHeight: min(CGFloat(max(projects.count, 1)) * 26, 156), maxHeight: 170)
            }
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("nuget.detail.projectTable")
        }
    }

    private func headerCell(_ title: String) -> some View {
        MinkCrispText(
            title,
            size: 11,
            weight: .medium,
            color: MinkPalette.ink.color,
            lineLimit: 1
        )
        .padding(.horizontal, 7)
    }

    private func projectRow(_ project: NuGetProjectItem) -> some View {
        let isChecked = checkedProjectPaths.contains(project.path)
        let isActive = activeProjectPath == project.path
        let directRef = directReference(for: project)
        let transitiveRef = directRef == nil ? transitiveReference(for: project) : nil
        let declaredText = directRef?.declaredVersion ?? ""
        let installedText = directRef?.resolvedVersion
            ?? directRef?.declaredVersion
            ?? transitiveRef?.resolvedVersion
            ?? ""
        let levelText: String = {
            if let directRef {
                switch directRef.provenance {
                case .inline: return "Top-level"
                case .centralInherited, .centralOverride: return "Central"
                case .conditional: return "Conditional"
                case .unresolved: return "Unresolved"
                }
            }
            if transitiveRef != nil { return "Transitive" }
            return ""
        }()
        let frameworkHint = project.frameworks.first

        return HStack(spacing: 0) {
            Button {
                if isChecked {
                    checkedProjectPaths.remove(project.path)
                } else {
                    checkedProjectPaths.insert(project.path)
                }
                activeProjectPath = project.path
            } label: {
                checkboxGlyph(isChecked: isChecked)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(project.name), \(isChecked ? "selected" : "unselected")")
            .accessibilityIdentifier("nuget.detail.projectCheck.\(project.name)")

            Button {
                activeProjectPath = project.path
                if !checkedProjectPaths.contains(project.path) {
                    checkedProjectPaths.insert(project.path)
                }
            } label: {
                HStack(spacing: 0) {
                    HStack(spacing: 5) {
                        MinkCrispText(
                            project.name,
                            size: 12,
                            weight: isActive ? .semibold : .regular,
                            color: MinkPalette.ink.color,
                            lineLimit: 1,
                            truncationMode: .tail
                        )
                        if let frameworkHint, !frameworkHint.isEmpty {
                            MinkCrispText(
                                frameworkHint,
                                size: 10.5,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                lineLimit: 1
                            )
                        }
                    }
                    .padding(.horizontal, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    MinkCrispText(
                        declaredText,
                        size: 11.5,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    .padding(.horizontal, 7)
                    .frame(width: 72, alignment: .leading)

                    MinkCrispText(
                        installedText,
                        size: 11.5,
                        weight: .regular,
                        color: directRef?.provenance == .unresolved ? MinkPalette.fail.color : MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    .padding(.horizontal, 7)
                    .frame(width: 74, alignment: .leading)

                    MinkCrispText(
                        levelText,
                        size: 11.5,
                        weight: .regular,
                        color: directRef?.provenance == .unresolved
                            ? MinkPalette.fail.color
                            : (transitiveRef != nil ? MinkPalette.warn.color : MinkPalette.sub.color),
                        lineLimit: 1
                    )
                    .padding(.horizontal, 7)
                    .frame(width: 92, alignment: .leading)
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(project.name)\(frameworkHint.map { ", \($0)" } ?? ""), \(installedText.isEmpty ? "not installed" : installedText)\(levelText.isEmpty ? "" : ", \(levelText)")")
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityIdentifier("nuget.detail.projectRow.\(project.name)")
        }
        .frame(height: 26)
        .background(isActive ? MinkPalette.selection.color.opacity(0.55) : Color.clear)
    }

    private func checkboxGlyph(isChecked: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(isChecked ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.controlFace.color)
                .frame(width: 14, height: 14)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(
                    isChecked ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.controlBorder.color,
                    lineWidth: 1
                )
                .frame(width: 14, height: 14)
            if isChecked {
                MinkIcon(
                    .check,
                    size: 9.5,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: .white
                )
            }
        }
        .accessibilityHidden(true)
    }

    private func directReference(for project: NuGetProjectItem) -> NuGetDirectPackageReference? {
        referencesByProjectPath[project.path]?.directReferences.first {
            $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
        }
    }

    private func transitiveReference(for project: NuGetProjectItem) -> NuGetTransitiveDependency? {
        referencesByProjectPath[project.path]?.transitiveDependencies.first {
            $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
        }
    }
}

// MARK: - Unified Visual Studio Package Detail & Action Pane

enum NuGetDetailTab: String, Equatable {
    case readme
    case details
}

enum NuGetDetailSurfaceKind {
    case browse
    case installedDirect
    case installedTransitive
    case updates
    case consolidate

    var detailAccessibilityIdentifier: String {
        switch self {
        case .browse: return "nuget.browse.detail"
        case .installedDirect: return "nuget.installed.detail.direct"
        case .installedTransitive: return "nuget.installed.detail.transitive"
        case .updates: return "nuget.updates.detail"
        case .consolidate: return "nuget.consolidate.detail"
        }
    }
}

/// Unified Visual Studio for Windows Right Detail & Action Panel shared across
/// Browse, Installed, Updates, and Consolidate.
@MainActor
struct NuGetPackageDetailView: View {
    @Bindable var controller: NuGetController
    let surface: NuGetDetailSurfaceKind
    let packageID: String
    var sourceKey: String
    var versions: [String]
    var selectedVersion: String
    var latestStableVersion: String? = nil
    var browsePackage: NuGetSearchPackage? = nil
    var directReference: NuGetDirectPackageReference? = nil
    var transitiveDependency: NuGetTransitiveDependency? = nil
    var updateItem: NuGetPackageUpdateItem? = nil
    var updateReport: NuGetUpdateCheckReport? = nil
    var forceSolutionTable: Bool = false
    var initialDetailTab: NuGetDetailTab = .details
    var onSelectVersion: ((String) -> Void)? = nil
    var onOpenFile: ((String) -> Void)? = nil
    var onInspectParent: ((String) -> Void)? = nil

    @State private var activeTab: NuGetDetailTab
    @State private var isOptionsExpanded = false
    @State private var checkedProjectPaths: Set<String> = []
    @State private var activeSolutionProjectPath: String?
    @State private var initializedForPackageID: String?

    init(
        controller: NuGetController,
        surface: NuGetDetailSurfaceKind,
        packageID: String,
        sourceKey: String,
        versions: [String],
        selectedVersion: String,
        latestStableVersion: String? = nil,
        browsePackage: NuGetSearchPackage? = nil,
        directReference: NuGetDirectPackageReference? = nil,
        transitiveDependency: NuGetTransitiveDependency? = nil,
        updateItem: NuGetPackageUpdateItem? = nil,
        updateReport: NuGetUpdateCheckReport? = nil,
        forceSolutionTable: Bool = false,
        initialDetailTab: NuGetDetailTab = .details,
        onSelectVersion: ((String) -> Void)? = nil,
        onOpenFile: ((String) -> Void)? = nil,
        onInspectParent: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.surface = surface
        self.packageID = packageID
        self.sourceKey = sourceKey
        self.versions = versions
        self.selectedVersion = selectedVersion
        self.latestStableVersion = latestStableVersion
        self.browsePackage = browsePackage
        self.directReference = directReference
        self.transitiveDependency = transitiveDependency
        self.updateItem = updateItem
        self.updateReport = updateReport
        self.forceSolutionTable = forceSolutionTable
        self.initialDetailTab = initialDetailTab
        self.onSelectVersion = onSelectVersion
        self.onOpenFile = onOpenFile
        self.onInspectParent = onInspectParent
        _activeTab = State(initialValue: initialDetailTab)
    }

    private var isSolutionMode: Bool {
        forceSolutionTable || controller.selectedProject == nil
    }

    private var effectiveVersionForMetadata: String {
        if !selectedVersion.isEmpty { return selectedVersion }
        if let v = directReference?.resolvedVersion ?? directReference?.declaredVersion, !v.isEmpty {
            return v
        }
        if let v = transitiveDependency?.resolvedVersion, !v.isEmpty {
            return v
        }
        if let v = updateItem?.latestVersion ?? updateItem?.installedVersion, !v.isEmpty {
            return v
        }
        return browsePackage?.latestVersion ?? ""
    }

    private var detailLoadKey: String {
        "\(packageID.lowercased())@\(effectiveVersionForMetadata.lowercased())"
    }

    private var resolvedMetadata: NuGetPackageMetadata? {
        controller.resolvedMetadata(forPackageID: packageID, version: effectiveVersionForMetadata)
            ?? directReference?.metadata
            ?? transitiveDependency?.metadata
    }

    private var cachedSearch: NuGetSearchPackage? {
        browsePackage ?? controller.cachedMetadata(forPackageID: packageID)
    }

    private var isLoadingMetadata: Bool {
        controller.loadingDetailsKey == detailLoadKey
    }

    private var isVerified: Bool {
        cachedSearch?.verified ?? false
    }

    private var resolvedAuthors: String? {
        let candidates: [String?] = [
            resolvedMetadata?.authors,
            cachedSearch?.authors,
            directReference?.authors,
            transitiveDependency?.authors,
            updateItem?.authors,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }

    private var resolvedOwners: String? {
        let candidates: [String?] = [
            resolvedMetadata?.owners,
            cachedSearch?.owners,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }

    private var resolvedDescription: String? {
        let candidates: [String?] = [
            resolvedMetadata?.description,
            cachedSearch?.description,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }

    private var resolvedLicense: String? {
        let candidates: [String?] = [
            resolvedMetadata?.licenseExpression,
            cachedSearch?.licenseExpression,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }

    private var resolvedLicenseURL: String? {
        let candidates: [String?] = [
            resolvedMetadata?.licenseURL,
            cachedSearch?.licenseURL,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }

    private var resolvedProjectURL: String? {
        let candidates: [String?] = [
            resolvedMetadata?.projectURL,
            cachedSearch?.projectURL,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }

    private var resolvedRepositoryURL: String? {
        let candidates: [String?] = [
            resolvedMetadata?.repositoryURL,
            cachedSearch?.repositoryURL,
        ]
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
    }

    private var resolvedTags: [String] {
        if let tags = resolvedMetadata?.tags, !tags.isEmpty { return tags }
        if let tags = cachedSearch?.tags, !tags.isEmpty { return tags }
        return []
    }

    private var checkedOrderedProjects: [NuGetProjectItem] {
        let checked = controller.projects.filter { checkedProjectPaths.contains($0.path) }
        if !checked.isEmpty { return checked }
        if let activeSolutionProjectPath,
           let match = controller.projects.first(where: { $0.path == activeSolutionProjectPath }) {
            return [match]
        }
        return controller.projects.first.map { [$0] } ?? []
    }

    /// Primary project used for single-project mutations & confirmation clarity.
    private var primaryTargetProject: NuGetProjectItem? {
        if !isSolutionMode {
            if let selected = controller.selectedProject { return selected }
            if let path = updateItem?.projectPath,
               let match = controller.projects.first(where: { $0.path == path }) {
                return match
            }
            return nil
        }
        if let activeSolutionProjectPath,
           checkedProjectPaths.contains(activeSolutionProjectPath),
           let match = controller.projects.first(where: { $0.path == activeSolutionProjectPath }) {
            return match
        }
        return checkedOrderedProjects.first
    }

    private var activeDirectReference: NuGetDirectPackageReference? {
        if let directReference, !isSolutionMode { return directReference }
        if let project = primaryTargetProject {
            return controller.referencesByProjectPath[project.path]?.directReferences.first {
                $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
            } ?? directReference
        }
        return directReference
    }

    /// Installed summary string for the VS `Installed:` read-only recessed box.
    private var installedBoxInfo: (text: String, isInstalled: Bool, isUnresolved: Bool) {
        if surface == .installedTransitive, let dep = transitiveDependency {
            return ("\(dep.resolvedVersion) (Transitive only)", true, false)
        }
        if isSolutionMode {
            var versions: [String] = []
            var anyUnresolved = false
            for project in controller.projects {
                if let ref = controller.referencesByProjectPath[project.path]?.directReferences.first(where: {
                    $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
                }) {
                    if ref.provenance == .unresolved {
                        anyUnresolved = true
                    }
                    let v = ref.resolvedVersion ?? ref.declaredVersion ?? "Unresolved"
                    if !versions.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
                        versions.append(v)
                    }
                }
            }
            if versions.isEmpty {
                return ("not installed", false, false)
            }
            if versions.count > 1 {
                return ("multiple versions installed", true, anyUnresolved)
            }
            return (versions[0], true, anyUnresolved)
        }
        if let ref = activeDirectReference {
            let v = ref.resolvedVersion ?? ref.declaredVersion
            if ref.provenance == .unresolved {
                return (v ?? "Unresolved", true, true)
            }
            return (v ?? "Unresolved", true, v == nil)
        }
        if let installed = updateItem?.installedVersion, !installed.isEmpty {
            return (installed, true, false)
        }
        return ("not installed", false, false)
    }

    private var showsInstalledRow: Bool {
        if surface == .installedTransitive { return true }
        if isSolutionMode { return true }
        return installedBoxInfo.isInstalled
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                headerRow

                if isSolutionMode && surface != .installedTransitive {
                    NuGetVSProjectChecklistTable(
                        projects: controller.projects,
                        packageID: packageID,
                        referencesByProjectPath: controller.referencesByProjectPath,
                        checkedProjectPaths: $checkedProjectPaths,
                        activeProjectPath: $activeSolutionProjectPath
                    )
                }

                actionRowsSection

                statusLineSection

                optionsDisclosureSection

                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    .padding(.top, 2)

                detailTabsStrip

                if activeTab == .readme {
                    readmeTabBody
                } else {
                    packageDetailsTabBody
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .onAppear {
            syncProjectSelectionIfNeeded()
        }
        .onChange(of: packageID) { _, _ in
            syncProjectSelectionIfNeeded(force: true)
        }
        .task(id: detailLoadKey) {
            guard !packageID.isEmpty, !effectiveVersionForMetadata.isEmpty else { return }
            controller.loadPackageDetailsIfNeeded(
                packageID: packageID,
                version: effectiveVersionForMetadata,
                sourceKey: sourceKey
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(surface.detailAccessibilityIdentifier)
    }

    // MARK: - 1. Top Header Row

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            NuGetPackageIconView(
                packageID: packageID,
                localIconPath: resolvedMetadata?.iconPath,
                iconURL: cachedSearch?.iconURL,
                size: 32
            )

            HStack(alignment: .center, spacing: 6) {
                MinkCrispText(
                    packageID,
                    size: 17,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )

                if isVerified {
                    MinkIcon(
                        .circleCheck,
                        size: 14,
                        accessibilityLabel: "Verified package owner",
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                }

                if surface == .installedTransitive {
                    NuGetBadge(text: "Transitive only", tone: .warning)
                } else if updateItem?.status == .unknown {
                    NuGetBadge(text: "Unknown", tone: .warning)
                }
            }

            Spacer(minLength: 8)

            if !sourceKey.isEmpty {
                Button {
                    openSourceLink()
                } label: {
                    HStack(spacing: 5) {
                        MinkIcon(
                            .globe,
                            size: 13,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.link.color
                        )
                        .accessibilityHidden(true)

                        MinkCrispText(
                            sourceKey,
                            size: 12,
                            weight: .regular,
                            color: MinkPalette.link.color,
                            lineLimit: 1
                        )
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Source: \(sourceKey)")
                .accessibilityIdentifier("nuget.detail.sourceLink")
                .help(sourceKey.caseInsensitiveCompare("nuget.org") == .orderedSame
                    ? "Open \(packageID) on nuget.org"
                    : "Inspect \(sourceKey) in Package Sources")
            }
        }
    }

    // MARK: - 2. Flat Visual Studio Action Rows

    private var actionRowsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsInstalledRow {
                installedActionRow
            }

            if surface != .installedTransitive && updateItem?.status != .unknown {
                versionActionRow
            }

            if isSolutionMode && checkedOrderedProjects.count > 1, let target = primaryTargetProject {
                MinkCrispText(
                    "Target: \(target.name) (+\(checkedOrderedProjects.count - 1) more)",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                .padding(.leading, 80)
                .padding(.top, -3)
            }
        }
    }

    private var installedActionRow: some View {
        let info = installedBoxInfo
        let uninstallTarget: (project: NuGetProjectItem, ref: NuGetDirectPackageReference)? = {
            guard surface != .installedTransitive else { return nil }
            if !isSolutionMode {
                if let project = primaryTargetProject, let ref = activeDirectReference, ref.isEditableDirect {
                    return (project, ref)
                }
                return nil
            }
            for project in checkedOrderedProjects {
                if let ref = controller.referencesByProjectPath[project.path]?.directReferences.first(where: {
                    $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame && $0.isEditableDirect
                }) {
                    return (project, ref)
                }
            }
            return nil
        }()

        let uninstallID: String = {
            switch surface {
            case .browse: return "nuget.browse.uninstall"
            case .installedDirect: return "nuget.installed.detail.removeDirect"
            case .installedTransitive: return "nuget.installed.detail.removeTransitive"
            case .updates: return "nuget.updates.uninstall.\(packageID)"
            case .consolidate: return "nuget.consolidate.uninstall.\(packageID)"
            }
        }()

        return HStack(spacing: 8) {
            MinkCrispText(
                "Installed:",
                size: 12,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .frame(width: 72, alignment: .leading)

            HStack {
                MinkCrispText(
                    info.text,
                    size: 12,
                    weight: .regular,
                    color: info.isUnresolved
                        ? MinkPalette.fail.color
                        : (info.isInstalled ? MinkPalette.ink.color : MinkPalette.sub.color),
                    lineLimit: 1,
                    truncationMode: .tail
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.bar.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )

            vsActionButton(
                title: "Uninstall",
                isPrimary: false,
                isEnabled: uninstallTarget != nil,
                identifier: uninstallID,
                helpText: surface == .installedTransitive
                    ? "Direct removal is disabled because there is no direct PackageReference to remove."
                    : (uninstallTarget != nil ? "Remove direct PackageReference \(packageID)" : "No direct PackageReference to remove")
            ) {
                if let target = uninstallTarget {
                    controller.requestRemove(packageID: packageID, projectPath: target.project.path)
                }
            }
        }
    }

    private var versionActionRow: some View {
        let effectiveVersions: [String] = {
            if !versions.isEmpty { return versions }
            if !selectedVersion.isEmpty { return [selectedVersion] }
            return []
        }()

        // Determine target project for Install / Update / Downgrade
        let targetInfo: (project: NuGetProjectItem, existingRef: NuGetDirectPackageReference?, installedVersion: String?)? = {
            if !isSolutionMode {
                guard let project = primaryTargetProject else { return nil }
                let existing = activeDirectReference
                let installed = existing.flatMap { $0.resolvedVersion ?? $0.declaredVersion }
                    ?? updateItem?.installedVersion
                return (project, existing, installed)
            }
            // Prefer first checked project whose current version differs from selectedVersion
            for project in checkedOrderedProjects {
                let ref = controller.referencesByProjectPath[project.path]?.directReferences.first {
                    $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
                }
                let installed = ref.flatMap { $0.resolvedVersion ?? $0.declaredVersion }
                if installed == nil || installed?.caseInsensitiveCompare(selectedVersion) != .orderedSame {
                    return (project, ref, installed)
                }
            }
            guard let first = primaryTargetProject else { return nil }
            let ref = controller.referencesByProjectPath[first.path]?.directReferences.first {
                $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
            }
            return (first, ref, ref.flatMap { $0.resolvedVersion ?? $0.declaredVersion })
        }()

        let isInstalledInTarget = targetInfo?.existingRef != nil || (surface == .updates && targetInfo?.installedVersion != nil)
        let isSameVersion: Bool = {
            guard isInstalledInTarget,
                  let installed = targetInfo?.installedVersion,
                  !selectedVersion.isEmpty else { return false }
            return installed.caseInsensitiveCompare(selectedVersion) == .orderedSame
        }()
        let isDowngrade: Bool = {
            guard isInstalledInTarget,
                  let installed = targetInfo?.installedVersion,
                  !selectedVersion.isEmpty else { return false }
            return NuGetFormatters.compareVersions(selectedVersion, installed) == .orderedAscending
        }()

        let buttonTitle: String = {
            if !isInstalledInTarget { return "Install" }
            if isDowngrade { return "Downgrade" }
            return "Update"
        }()

        let isEnabled = targetInfo != nil && !selectedVersion.isEmpty && !isSameVersion

        let actionID: String = {
            switch surface {
            case .browse:
                return isInstalledInTarget && !isSameVersion ? "nuget.browse.update" : "nuget.browse.install"
            case .installedDirect, .installedTransitive:
                return "nuget.installed.detail.updateDirect"
            case .updates:
                return "nuget.updates.action.\(packageID)"
            case .consolidate:
                return "nuget.consolidate.update.\(packageID)"
            }
        }()

        return HStack(spacing: 8) {
            MinkCrispText(
                "Version:",
                size: 12,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .frame(width: 72, alignment: .leading)

            NuGetVersionDropdown(
                selectedVersion: selectedVersion,
                versions: effectiveVersions,
                latestStableVersion: latestStableVersion,
                installedVersion: targetInfo?.installedVersion,
                expandsFullWidth: true,
                identifier: "nuget.detail.versionPicker",
                onSelect: { version in
                    onSelectVersion?(version)
                }
            )

            vsActionButton(
                title: buttonTitle,
                isPrimary: isEnabled,
                isEnabled: isEnabled,
                identifier: actionID,
                helpText: "\(buttonTitle) \(packageID) \(selectedVersion)"
            ) {
                guard let targetInfo else { return }
                if isInstalledInTarget {
                    controller.requestUpdate(
                        packageID: packageID,
                        projectPath: targetInfo.project.path,
                        targetVersion: selectedVersion,
                        sourceKey: sourceKey.isEmpty ? (controller.selectedSourceKey ?? "nuget.org") : sourceKey
                    )
                } else {
                    controller.requestInstall(
                        packageID: packageID,
                        version: selectedVersion,
                        destinationProjectPath: targetInfo.project.path
                    )
                }
            }
        }
    }

    private func vsActionButton(
        title: String,
        isPrimary: Bool,
        isEnabled: Bool,
        identifier: String,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            MinkCrispText(
                title,
                size: 12,
                weight: isPrimary && isEnabled ? .semibold : .regular,
                color: !isEnabled
                    ? MinkPalette.sub.color
                    : (isPrimary ? MinkPalette.onPrimary.color : MinkPalette.ink.color),
                horizontalAlignment: .center,
                lineLimit: 1,
                accessibilityHidden: true
            )
            .frame(width: 96, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(
                        !isEnabled
                            ? MinkPalette.bar.color
                            : (isPrimary ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.controlFace.color)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isPrimary && isEnabled ? Color.clear : MinkPalette.controlBorder.color,
                        lineWidth: 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.65)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .help(helpText)
    }

    // MARK: - 3. Compact Source / Provenance Status Line

    @ViewBuilder
    private var statusLineSection: some View {
        if surface == .installedTransitive, let dep = transitiveDependency {
            HStack(alignment: .top, spacing: 7) {
                MinkIcon(
                    .triangleAlert,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.warn.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    MinkCrispText(
                        "Transitive dependency via \(dep.requiredBy). Direct removal is disabled because there is no direct PackageReference to remove.",
                        size: 11.5,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )

                    Button {
                        onInspectParent?(dep.requiredBy)
                    } label: {
                        MinkCrispText(
                            "Inspect \(dep.requiredBy)",
                            size: 11.5,
                            weight: .medium,
                            color: MinkPalette.link.color,
                            lineLimit: 1
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Inspect \(dep.requiredBy)")
                    .accessibilityIdentifier("nuget.installed.detail.inspectParent")
                }
            }
        } else if let item = updateItem, item.status == .unknown {
            let matchingFailure = updateReport?.failedFeeds.first { failure in
                guard let key = item.sourceKey else { return false }
                return failure.sourceKey.caseInsensitiveCompare(key) == .orderedSame
            } ?? updateReport?.failedFeeds.first

            HStack(alignment: .top, spacing: 7) {
                MinkIcon(
                    .triangleAlert,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.warn.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    MinkCrispText(
                        "Latest version unknown — kept separate from Up to date.",
                        size: 11.5,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    if !item.statusDetail.isEmpty {
                        MinkCrispText(
                            item.statusDetail,
                            size: 11.5,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            horizontalAlignment: .leading,
                            lineLimit: nil
                        )
                    }
                    if let failure = matchingFailure {
                        Button("Recheck \(failure.sourceKey)") {
                            controller.recheckFailedFeed(sourceKey: failure.sourceKey)
                        }
                        .buttonStyle(.plain)
                        .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                        .accessibilityIdentifier("nuget.updates.detail.recheck.\(failure.sourceKey)")
                    }
                }
            }
        } else if let ref = activeDirectReference, !ref.declaredFileName.isEmpty {
            let linePart = ref.declaredLine.map { ":\($0)" } ?? ""
            let provLabel = NuGetFormatters.fullProvenanceBadge(ref.provenance).0
            HStack(spacing: 6) {
                MinkIcon(
                    ref.provenance == .unresolved ? .triangleAlert : .circleCheck,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: ref.provenance == .unresolved ? MinkPalette.fail.color : MinkPalette.pass.color
                )
                .accessibilityHidden(true)

                Button {
                    if !ref.declaredFilePath.isEmpty {
                        onOpenFile?(ref.declaredFilePath)
                    }
                } label: {
                    MinkCrispText(
                        "Declared in \(ref.declaredFileName)\(linePart) · \(provLabel).",
                        size: 11.5,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                }
                .buttonStyle(.plain)
                .disabled(ref.declaredFilePath.isEmpty)

                Button("Configure sources") {
                    controller.selectedSection = .sources
                }
                .buttonStyle(.plain)
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.link.color)
                .accessibilityIdentifier("nuget.detail.configureSources")
            }
        } else {
            HStack(spacing: 6) {
                MinkIcon(
                    .circleCheck,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.pass.color
                )
                .accessibilityHidden(true)

                MinkCrispText(
                    "Package source: \(sourceKey.isEmpty ? "nuget.org" : sourceKey).",
                    size: 11.5,
                    weight: .regular,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )

                Button("Configure") {
                    controller.selectedSection = .sources
                }
                .buttonStyle(.plain)
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.link.color)
                .accessibilityIdentifier("nuget.detail.configureSources")
            }
        }
    }

    // MARK: - 4. Collapsible Visual Studio Options Disclosure

    private var optionsDisclosureSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isOptionsExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                            .frame(width: 16, height: 16)
                        MinkIcon(
                            isOptionsExpanded ? .chevronUp : .chevronDown,
                            size: 10,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.sub.color
                        )
                    }
                    .accessibilityHidden(true)

                    MinkCrispText(
                        "Options",
                        size: 12,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("nuget.detail.optionsToggle")

            if isOptionsExpanded {
                HStack(spacing: 7) {
                    Toggle(isOn: .constant(true)) {
                        MinkCrispText(
                            "Show preview / confirmation window before modifying project files",
                            size: 11.5,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: nil
                        )
                    }
                    .toggleStyle(.checkbox)
                    .disabled(true)
                }
                .padding(.leading, 22)
            }
        }
    }

    // MARK: - 5. Visual Studio Detail Tabs (README | Package Details)

    private var detailTabsStrip: some View {
        HStack(spacing: 18) {
            detailTabButton(
                title: "README",
                tab: .readme,
                identifier: "nuget.detail.tab.readme"
            )
            detailTabButton(
                title: "Package Details",
                tab: .details,
                identifier: "nuget.detail.tab.details"
            )
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }

    private func detailTabButton(title: String, tab: NuGetDetailTab, identifier: String) -> some View {
        let isActive = activeTab == tab
        return Button {
            activeTab = tab
        } label: {
            VStack(spacing: 6) {
                MinkCrispText(
                    title,
                    size: 13,
                    weight: isActive ? .semibold : .regular,
                    color: isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Rectangle()
                    .fill(isActive ? MinkPalette.link.color : Color.clear)
                    .frame(height: 2)
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Tab 1: README

    @ViewBuilder
    private var readmeTabBody: some View {
        if isLoadingMetadata && (resolvedMetadata?.readmeContent?.isEmpty ?? true) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                MinkCrispText(
                    "Loading README…",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }
            .padding(.vertical, 12)
            .accessibilityIdentifier("nuget.detail.readmeLoading")
        } else if let readme = resolvedMetadata?.readmeContent,
                  !readme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            NuGetMarkdownView(markdown: readme)
                .padding(.top, 4)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("nuget.detail.readmeContent")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                MinkCrispText(
                    "This package does not include a README.",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: nil
                )
                if sourceKey.caseInsensitiveCompare("nuget.org") == .orderedSame {
                    Button("View on NuGet.org") {
                        openNuGetOrgPackagePage()
                    }
                    .buttonStyle(.plain)
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)
                    .accessibilityIdentifier("nuget.detail.viewOnNuGetOrg")
                }
            }
            .padding(.vertical, 10)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("nuget.detail.readmeEmpty")
        }
    }

    // MARK: - Tab 2: Package Details

    private var packageDetailsTabBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Description
            if let description = resolvedDescription {
                VStack(alignment: .leading, spacing: 4) {
                    MinkCrispText(
                        "Description",
                        size: 12,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    Text(description)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Transitive Resolution Chain (#106)
            if surface == .installedTransitive, let dep = transitiveDependency {
                transitiveResolutionChainCard(dep)
            }

            // Aligned 2-column Visual Studio Metadata Table
            VStack(alignment: .leading, spacing: 5) {
                vsMetadataRow(
                    label: "Version:",
                    value: effectiveVersionForMetadata.isEmpty ? "Unresolved" : effectiveVersionForMetadata,
                    valueColor: activeDirectReference?.provenance == .unresolved ? MinkPalette.fail.color : nil,
                    note: activeDirectReference?.provenance == .unresolved
                        ? "Unresolved version is not a missing dependency."
                        : nil
                )

                if let owners = resolvedOwners {
                    vsMetadataRow(label: "Owner(s):", value: owners, valueColor: MinkPalette.link.color)
                }

                if let authors = resolvedAuthors {
                    vsMetadataRow(label: "Author(s):", value: authors)
                }

                if let license = resolvedLicense {
                    vsMetadataRow(
                        label: "License:",
                        value: license,
                        onLinkTap: resolvedLicenseURL.flatMap(URL.init(string:)).map { url in
                            { NSWorkspace.shared.open(url) }
                        }
                    )
                }

                if let readme = resolvedMetadata?.readmeContent,
                   !readme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    vsMetadataRow(
                        label: "Readme:",
                        value: "View Readme",
                        linkIdentifier: "nuget.detail.viewReadmeLink",
                        onLinkTap: { activeTab = .readme }
                    )
                }

                if let exactDownloads = NuGetFormatters.formatExactDownloads(cachedSearch?.totalDownloads) {
                    vsMetadataRow(label: "Downloads:", value: exactDownloads)
                }

                if let published = resolvedMetadata?.published, !published.isEmpty {
                    vsMetadataRow(label: "Date published:", value: published)
                }

                if let projectURL = resolvedProjectURL {
                    vsMetadataRow(
                        label: "Project URL:",
                        value: projectURL,
                        onLinkTap: URL(string: projectURL).map { url in
                            { NSWorkspace.shared.open(url) }
                        }
                    )
                }

                if let repoURL = resolvedRepositoryURL {
                    vsMetadataRow(
                        label: "Repository:",
                        value: repoURL,
                        onLinkTap: URL(string: repoURL).map { url in
                            { NSWorkspace.shared.open(url) }
                        }
                    )
                }

                if !resolvedTags.isEmpty {
                    vsMetadataRow(label: "Tags:", value: resolvedTags.joined(separator: ", "))
                }

                if let ref = activeDirectReference, !ref.declaredFileName.isEmpty {
                    let declText = ref.declaredLine.map { "\(ref.declaredFileName) · line \($0)" } ?? ref.declaredFileName
                    vsMetadataRow(
                        label: "Declared in:",
                        value: declText,
                        note: ref.provenanceDetail.isEmpty ? nil : ref.provenanceDetail,
                        linkIdentifier: "nuget.detail.openDeclaration",
                        onLinkTap: ref.declaredFilePath.isEmpty ? nil : {
                            onOpenFile?(ref.declaredFilePath)
                        }
                    )
                }

                if let condition = activeDirectReference?.condition, !condition.isEmpty {
                    vsMetadataRow(
                        label: "Condition:",
                        value: condition,
                        note: activeDirectReference?.isConditionActive == true
                            ? "Active for current target framework"
                            : "Inactive condition"
                    )
                }

                if let shared = activeDirectReference?.sharedProjectNames, shared.count > 1 || (activeDirectReference?.isCentrallyManaged == true && !shared.isEmpty) {
                    vsMetadataRow(
                        label: "Shared across:",
                        value: shared.joined(separator: ", "),
                        note: activeDirectReference?.isCentrallyManaged == true
                            ? "Centrally managed in Directory.Packages.props"
                            : nil
                    )
                }

                if let dep = transitiveDependency, surface == .installedTransitive {
                    vsMetadataRow(
                        label: "Required by:",
                        value: dep.requiredBy,
                        note: dep.requiredByDetail.isEmpty ? "Transitive parent dependency" : dep.requiredByDetail
                    )
                }

                if let item = updateItem, !item.statusDetail.isEmpty {
                    vsMetadataRow(label: "Status:", value: item.statusDetail)
                }
            }

            // Expandable Dependencies Tree
            NuGetDependenciesTreeView(
                groups: resolvedMetadata?.dependencyGroups ?? [],
                isLoading: isLoadingMetadata
            )

            // Compact PackageReference XML when installed directly
            if surface != .installedTransitive, let ref = activeDirectReference {
                let xmlSnippet: String = {
                    if let v = ref.declaredVersion, !v.isEmpty {
                        return "<PackageReference Include=\"\(ref.packageID)\" Version=\"\(v)\" />"
                    }
                    return "<PackageReference Include=\"\(ref.packageID)\" />"
                }()

                VStack(alignment: .leading, spacing: 4) {
                    MinkCrispText(
                        "PackageReference",
                        size: 11.5,
                        weight: .semibold,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        xmlSnippet,
                        size: 11.5,
                        weight: .regular,
                        family: .monospaced,
                        color: MinkPalette.code.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MinkPalette.bar.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                    )
                }
                .padding(.top, 2)
            }
        }
        .padding(.top, 2)
    }

    private func vsMetadataRow(
        label: String,
        value: String,
        valueColor: Color? = nil,
        note: String? = nil,
        linkIdentifier: String? = nil,
        onLinkTap: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            MinkCrispText(
                label,
                size: 12,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .frame(width: 115, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                if let onLinkTap {
                    Button(action: onLinkTap) {
                        Text(value)
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                            .foregroundStyle(MinkPalette.link.color)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(label) \(value)")
                    .accessibilityIdentifier(linkIdentifier ?? "nuget.detail.metaLink.\(label)")
                } else {
                    Text(value)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(valueColor ?? MinkPalette.ink.color)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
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
    }

    private func transitiveResolutionChainCard(_ dep: NuGetTransitiveDependency) -> some View {
        let projectLabel = controller.selectedProject?.name ?? "All Projects"
        let chain = dep.resolutionChain.isEmpty
            ? [projectLabel, dep.requiredBy, "\(dep.packageID) \(dep.resolvedVersion)"]
            : dep.resolutionChain

        return VStack(alignment: .leading, spacing: 6) {
            MinkCrispText(
                "RESOLVED TRANSITIVELY THROUGH",
                size: 10.5,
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
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.bar.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }

    // MARK: - Helpers

    private func syncProjectSelectionIfNeeded(force: Bool = false) {
        guard force || initializedForPackageID != packageID else { return }
        initializedForPackageID = packageID

        let installedPaths = controller.projects.compactMap { project -> String? in
            let hasDirect = controller.referencesByProjectPath[project.path]?.directReferences.contains {
                $0.packageID.caseInsensitiveCompare(packageID) == .orderedSame
            } ?? false
            return hasDirect ? project.path : nil
        }

        if !installedPaths.isEmpty {
            checkedProjectPaths = Set(installedPaths)
            activeSolutionProjectPath = updateItem?.projectPath ?? installedPaths.first
        } else {
            checkedProjectPaths = Set(controller.projects.map(\.path))
            activeSolutionProjectPath = updateItem?.projectPath ?? controller.projects.first?.path
        }
    }

    private func openSourceLink() {
        if sourceKey.caseInsensitiveCompare("nuget.org") == .orderedSame {
            openNuGetOrgPackagePage()
        } else {
            controller.selectedSection = .sources
        }
    }

    private func openNuGetOrgPackagePage() {
        let encodedID = packageID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? packageID
        let urlString: String
        if !effectiveVersionForMetadata.isEmpty {
            let encodedVer = effectiveVersionForMetadata.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? effectiveVersionForMetadata
            urlString = "https://www.nuget.org/packages/\(encodedID)/\(encodedVer)"
        } else {
            urlString = "https://www.nuget.org/packages/\(encodedID)"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
