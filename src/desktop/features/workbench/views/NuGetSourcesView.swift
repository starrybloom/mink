import MinkDesignSystem
import SwiftUI

/// #100 Package sources view matching Pencil `K9EPK` / `vT9oz`
/// (Offline resolved sources in priority order, credential stripping, and
/// malformed entries alongside valid alternatives).
@MainActor
public struct NuGetSourcesView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?

    public init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
    }

    private var report: NuGetSourcesReport {
        controller.sourcesReport ?? NuGetSourcesReport(workspacePath: controller.workspacePath)
    }

    private var resolvedCount: Int {
        report.sources.count
    }

    private var malformedCount: Int {
        report.malformedEntries.count
    }

    private var toolStripSubtitle: String {
        "\(resolvedCount) resolved · \(malformedCount) malformed · offline"
    }

    private var validAlternatives: [NuGetPackageSource] {
        report.sources.filter { $0.priority != nil }
            .sorted { ($0.priority ?? Int.max) < ($1.priority ?? Int.max) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NuGetToolStrip(title: "Package Sources", subtitle: toolStripSubtitle) {
                NuGetActionButton(
                    title: "Refresh Offline",
                    icon: .refreshCw,
                    role: .secondary,
                    identifier: "nuget.sources.refresh",
                    helpText: "Reload user and workspace NuGet.config files offline"
                ) {
                    controller.loadSourcesOffline()
                }
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    NuGetBanner(
                        icon: .shieldCheck,
                        tone: .info,
                        title: "Effective sources resolved offline in priority order",
                        detail: "User NuGet.config → workspace NuGet.config precedence applied. No network requests were made. Credentials are stripped from displayed addresses and errors.",
                        identifier: "nuget.sources.offlineBanner"
                    )

                    effectiveSourcesSection

                    if !report.malformedEntries.isEmpty {
                        malformedEntriesSection
                    }

                    footerCards
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sources")
    }

    // MARK: - Effective sources list

    private var effectiveSourcesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MinkCrispText(
                    "Effective source list",
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    "Priority 1 is tried first · <clear /> and overrides applied",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }

            if report.sources.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    MinkCrispText(
                        "No package sources configured",
                        size: 13,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        "Add a package source in user or workspace NuGet.config, then refresh offline.",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: nil
                    )
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MinkPalette.console.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(report.sources.enumerated()), id: \.element.id) { index, source in
                        if index > 0 {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        }
                        sourceRow(source)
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
            }
        }
    }

    private func sourceRow(_ source: NuGetPackageSource) -> some View {
        let priorityText = source.priority.map(String.init) ?? "—"
        let configProvenance: String = {
            if let line = source.line, !source.configFileLabel.isEmpty {
                return "\(source.configFileLabel) · line \(line)"
            }
            return source.configFileLabel.isEmpty ? source.scope.rawValue.capitalized : source.configFileLabel
        }()
        let detailText: String = {
            if !source.statusDetail.isEmpty {
                return source.statusDetail
            }
            if source.hasCredentials {
                return "Credentials configured · stripped from display"
            }
            switch source.status {
            case .enabled: return "Active source"
            case .disabled: return "Disabled in config · skipped"
            case .cleared: return "Removed by <clear />"
            case .overridden: return "Overridden by workspace source"
            }
        }()

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(MinkPalette.controlFace.color)
                MinkCrispText(
                    priorityText,
                    size: 11,
                    weight: .semibold,
                    color: source.priority != nil ? MinkPalette.link.color : MinkPalette.sub.color,
                    horizontalAlignment: .center,
                    lineLimit: 1
                )
            }
            .frame(width: 26, height: 26)
            .overlay(
                Circle().strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    MinkCrispText(
                        source.key,
                        size: 13,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    if source.hasCredentials {
                        NuGetBadge(text: "Credentials stripped", tone: .neutral)
                    }
                }
                MinkCrispText(
                    source.displayURL,
                    size: 11,
                    weight: .regular,
                    family: .monospaced,
                    color: MinkPalette.sub.color,
                    lineLimit: 1,
                    truncationMode: .middle
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                MinkCrispText(
                    configProvenance,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                MinkCrispText(
                    detailText,
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
            }
            .frame(width: 240, alignment: .leading)

            NuGetBadge(text: statusTitle(for: source.status), tone: statusTone(for: source.status))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 52)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sources.row.\(source.key)")
    }

    private func statusTitle(for status: NuGetSourceStatus) -> String {
        switch status {
        case .enabled: return "Enabled"
        case .disabled: return "Disabled"
        case .cleared: return "Cleared"
        case .overridden: return "Overridden"
        }
    }

    private func statusTone(for status: NuGetSourceStatus) -> NuGetTone {
        switch status {
        case .enabled: return .success
        case .disabled: return .neutral
        case .cleared, .overridden: return .warning
        }
    }

    // MARK: - Malformed entries

    private var malformedEntriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(report.malformedEntries) { entry in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        MinkIcon(
                            .triangleAlert,
                            size: 15,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.fail.color
                        )
                        .accessibilityHidden(true)

                        MinkCrispText(
                            "Malformed entry skipped: \(entry.entryName)",
                            size: 13,
                            weight: .semibold,
                            color: MinkPalette.fail.color,
                            lineLimit: 1
                        )
                        NuGetBadge(text: "Malformed", tone: .danger)
                        Spacer(minLength: 8)
                        if let onOpenFile, !entry.configFilePath.isEmpty {
                            NuGetActionButton(
                                title: "Open NuGet.config",
                                icon: .fileCode,
                                role: .secondary,
                                identifier: "nuget.sources.malformed.open.\(entry.entryName)"
                            ) {
                                onOpenFile(entry.configFilePath)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        MinkCrispText(
                            malformedLocationLine(for: entry),
                            size: 12,
                            weight: .regular,
                            color: MinkPalette.ink.color,
                            horizontalAlignment: .leading,
                            lineLimit: nil
                        )
                        if let address = entry.sanitizedAddress, !address.isEmpty {
                            MinkCrispText(
                                "Displayed address: \(address)  ·  Credentials stripped",
                                size: 11,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                horizontalAlignment: .leading,
                                lineLimit: nil
                            )
                        } else {
                            MinkCrispText(
                                "Credentials stripped from displayed diagnostics.",
                                size: 11,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                horizontalAlignment: .leading,
                                lineLimit: nil
                            )
                        }
                    }

                    if !validAlternatives.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                MinkCrispText(
                                    "Valid alternatives in priority order:",
                                    size: 11,
                                    weight: .semibold,
                                    color: MinkPalette.ink.color,
                                    lineLimit: 1
                                )
                                ForEach(validAlternatives) { alt in
                                    let rank = alt.priority.map(String.init) ?? "•"
                                    let suffix = alt.status == .disabled ? " (disabled)" : ""
                                    NuGetBadge(text: "\(rank) \(alt.key)\(suffix)", tone: .info)
                                }
                            }
                            MinkCrispText(
                                "Malformed entries never hide valid sources. Resolution continues with the remaining enabled sources in priority order.",
                                size: 11,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                horizontalAlignment: .leading,
                                lineLimit: nil
                            )
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("nuget.sources.alternatives")
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(NuGetTone.danger.background)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(NuGetTone.danger.border, lineWidth: 1)
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("nuget.sources.malformed.\(entry.entryName)")
            }
        }
    }

    private func malformedLocationLine(for entry: NuGetMalformedSource) -> String {
        if let line = entry.line, !entry.configFileLabel.isEmpty {
            return "\(entry.reason) (\(entry.configFileLabel) · line \(line))"
        }
        return entry.reason
    }

    // MARK: - Footer cards

    private var footerCards: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                MinkCrispText(
                    "Config files read",
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                if report.configFiles.isEmpty {
                    MinkCrispText(
                        "No NuGet.config files reported.",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: nil
                    )
                } else {
                    ForEach(report.configFiles) { file in
                        HStack(spacing: 6) {
                            MinkCrispText(
                                "\(file.displayName) · \(file.summary)",
                                size: 11,
                                weight: .regular,
                                color: MinkPalette.sub.color,
                                horizontalAlignment: .leading,
                                lineLimit: nil
                            )
                            Spacer(minLength: 4)
                            if let onOpenFile, !file.path.isEmpty {
                                Button("Open") {
                                    onOpenFile(file.path)
                                }
                                .buttonStyle(.plain)
                                .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                                .foregroundStyle(MinkPalette.link.color)
                                .accessibilityIdentifier("nuget.sources.configFile.open.\(file.displayName)")
                            }
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("nuget.sources.configFiles")

            VStack(alignment: .leading, spacing: 4) {
                MinkCrispText(
                    "Credential handling",
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    "Stripped from displayed addresses",
                    size: 11,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    "Username, password, PAT and Authorization headers are never shown in source lists or error diagnostics.",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .leading,
                    lineLimit: nil
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("nuget.sources.credentials")
        }
    }
}
