import MinkDesignSystem
import SwiftUI

/// #100 Visual Studio-style Package Sources view toggled via the top-right gear
/// button: compact table in priority order, credential stripping, malformed
/// source alert box with valid alternatives, and read config files footer.
@MainActor
public struct NuGetSourcesView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?
    public let onDone: (() -> Void)?

    public init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil,
        onDone: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
        self.onDone = onDone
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

    private var validAlternatives: [NuGetPackageSource] {
        report.sources
            .filter { $0.priority != nil }
            .sorted { ($0.priority ?? Int.max) < ($1.priority ?? Int.max) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            compactHeader

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if !report.malformedEntries.isEmpty {
                        malformedEntriesSection
                    }

                    sourcesTableSection

                    configFilesFooter
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sources")
    }

    // MARK: - Compact header

    private var compactHeader: some View {
        HStack(spacing: 10) {
            MinkCrispText(
                "Package Sources",
                size: 14,
                weight: .semibold,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            MinkCrispText(
                "\(resolvedCount) resolved · \(malformedCount) malformed · offline",
                size: 11.5,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            Spacer(minLength: 8)
            NuGetActionButton(
                title: "Refresh",
                icon: .refreshCw,
                role: .secondary,
                identifier: "nuget.sources.refresh",
                helpText: "Reload user and workspace NuGet.config files offline"
            ) {
                controller.loadSourcesOffline()
            }
            NuGetActionButton(
                title: "Done",
                role: .primary,
                identifier: "nuget.sources.done",
                helpText: "Return to package manager"
            ) {
                if let onDone {
                    onDone()
                } else {
                    controller.selectedSection = .installed
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: 38)
        .background(MinkPalette.canvas.color)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }

    // MARK: - Visual Studio Source Table

    private var sourcesTableSection: some View {
        VStack(alignment: .leading, spacing: 0) {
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
                        "Add a package source in user or workspace NuGet.config, then refresh.",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: nil
                    )
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Table header
                HStack(spacing: 12) {
                    MinkCrispText("#", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, horizontalAlignment: .center, lineLimit: 1)
                        .frame(width: 24)
                    MinkCrispText("Name & Source", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    MinkCrispText("Config", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                        .frame(width: 200, alignment: .leading)
                    MinkCrispText("Status", size: 10.5, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                        .frame(width: 84, alignment: .trailing)
                }
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(MinkPalette.bar.color)

                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(report.sources) { source in
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        sourceRow(source)
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.console.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func sourceRow(_ source: NuGetPackageSource) -> some View {
        let priorityText = source.priority.map(String.init) ?? "—"
        let configLabel: String = {
            let scopeName = source.scope == .user ? "User" : "Workspace"
            if let line = source.line {
                return "\(scopeName) · line \(line)"
            }
            return source.configFileLabel.isEmpty ? scopeName : source.configFileLabel
        }()

        return HStack(spacing: 12) {
            MinkCrispText(
                priorityText,
                size: 11,
                weight: .semibold,
                color: source.priority != nil ? MinkPalette.link.color : MinkPalette.sub.color,
                horizontalAlignment: .center,
                lineLimit: 1
            )
            .frame(width: 24, height: 24)
            .background(
                Circle().fill(MinkPalette.controlFace.color)
            )
            .overlay(
                Circle().strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    MinkCrispText(
                        source.key,
                        size: 12.5,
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

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    configLabel,
                    size: 11.5,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                if !source.statusDetail.isEmpty {
                    MinkCrispText(
                        source.statusDetail,
                        size: 10.5,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                }
            }
            .frame(width: 200, alignment: .leading)

            HStack {
                Spacer(minLength: 0)
                NuGetBadge(text: statusTitle(for: source.status), tone: statusTone(for: source.status))
            }
            .frame(width: 84, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 46)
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

    // MARK: - Malformed entries alert box

    private var malformedEntriesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(report.malformedEntries) { entry in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        MinkIcon(
                            .triangleAlert,
                            size: 14,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.fail.color
                        )
                        .accessibilityHidden(true)

                        MinkCrispText(
                            "Malformed entry skipped: \(entry.entryName)",
                            size: 12.5,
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
                                identifier: "nuget.sources.malformed.open.\(entry.entryName)",
                                compact: true
                            ) {
                                onOpenFile(entry.configFilePath)
                            }
                        }
                    }

                    MinkCrispText(
                        malformedLocationLine(for: entry),
                        size: 11.5,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )

                    if let address = entry.sanitizedAddress, !address.isEmpty {
                        MinkCrispText(
                            "\(address) · credentials stripped",
                            size: 11,
                            weight: .regular,
                            family: .monospaced,
                            color: MinkPalette.sub.color,
                            horizontalAlignment: .leading,
                            lineLimit: nil
                        )
                    }

                    if !validAlternatives.isEmpty {
                        HStack(spacing: 6) {
                            MinkCrispText(
                                "Valid alternatives:",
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
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("nuget.sources.alternatives")
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(NuGetTone.danger.background)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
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

    // MARK: - Config files footer

    private var configFilesFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                MinkCrispText(
                    "Config files read",
                    size: 11.5,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                Spacer(minLength: 8)
                MinkCrispText(
                    "Credentials are stripped from displayed addresses and errors.",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
                .accessibilityIdentifier("nuget.sources.credentials")
            }

            if report.configFiles.isEmpty {
                MinkCrispText(
                    "No NuGet.config files reported.",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            } else {
                ForEach(report.configFiles) { file in
                    HStack(spacing: 8) {
                        MinkIcon(
                            .fileCode,
                            size: 12,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.sub.color
                        )
                        .accessibilityHidden(true)

                        MinkCrispText(
                            file.displayName,
                            size: 11.5,
                            weight: .medium,
                            color: MinkPalette.ink.color,
                            lineLimit: 1
                        )
                        MinkCrispText(
                            file.summary,
                            size: 11,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1,
                            truncationMode: .tail
                        )
                        Spacer(minLength: 4)
                        if let onOpenFile, !file.path.isEmpty {
                            Button("Open") {
                                onOpenFile(file.path)
                            }
                            .buttonStyle(.plain)
                            .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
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
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.bar.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.sources.configFiles")
    }
}
