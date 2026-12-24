import MinkDesignSystem
import SwiftUI

/// #104 Updates check view matching Pencil `b6gw20`/`L1DhIw` and
/// `s7ut5j`/`o304H`, keeping `Unknown` strictly separate from `Up to date`.
@MainActor
public struct NuGetUpdatesView: View {
    @Bindable private var controller: NuGetController
    public let onOpenFile: ((String) -> Void)?

    public init(
        controller: NuGetController,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onOpenFile = onOpenFile
    }

    private var projectLabel: String {
        controller.selectedProject?.name ?? "All Projects"
    }

    private var report: NuGetUpdateCheckReport? {
        controller.updateCheckReport
    }

    private var toolStripSubtitle: String {
        if controller.isCheckingUpdates {
            return "\(projectLabel) · checking feeds…"
        }
        guard let report else {
            return "\(projectLabel) · manual check · project files not modified"
        }
        if report.isIncomplete {
            return "\(projectLabel) · check incomplete · \(report.failedFeeds.count) of \(report.checkedFeedCount) feeds failed"
        }
        return "\(projectLabel) · \(report.items.count) packages checked · project files not modified"
    }

    private var workspaceConfigPath: String? {
        controller.sourcesReport?.configFiles.first(where: { $0.scope == .workspace })?.path
            ?? controller.sourcesReport?.configFiles.first?.path
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NuGetToolStrip(title: "Updates", subtitle: toolStripSubtitle) {
                NuGetActionButton(
                    title: "Check for Updates",
                    icon: .refreshCw,
                    role: .primary,
                    identifier: "nuget.updates.check",
                    isEnabled: !controller.isCheckingUpdates,
                    helpText: "Check configured feeds for newer package versions without modifying project files"
                ) {
                    controller.checkForUpdates()
                }
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if controller.isCheckingUpdates {
                        checkingStateView
                    } else if let report {
                        reportContent(report)
                    } else {
                        idleStateView
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates")
    }

    // MARK: - Idle & Checking states

    private var idleStateView: some View {
        VStack(spacing: 12) {
            controlsBar(report: nil)

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(NuGetTone.info.background)
                    MinkIcon(
                        .circleArrowUp,
                        size: 24,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                }
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)

                MinkCrispText(
                    "Check for available package updates",
                    size: 17,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    horizontalAlignment: .center,
                    lineLimit: 1
                )
                MinkCrispText(
                    "Click Check for Updates to check without modifying project files. Versions are compared using NuGet SemVer ordering.",
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    horizontalAlignment: .center,
                    lineLimit: nil
                )
                .frame(maxWidth: 480)
            }
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(MinkPalette.console.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.idle")
    }

    private var checkingStateView: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Checking feeds…",
                        size: 13,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    MinkCrispText(
                        "Comparing installed packages in \(projectLabel) against enabled feeds. No project files are modified.",
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: nil
                    )
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(NuGetTone.info.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(NuGetTone.info.border, lineWidth: 1)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.checking")
    }

    // MARK: - Report content

    @ViewBuilder
    private func reportContent(_ report: NuGetUpdateCheckReport) -> some View {
        if report.isIncomplete {
            incompleteBanner(report)
        }

        controlsBar(report: report)
        summaryChipsRow(report)

        let confirmedItems = report.updateAvailableItems + report.upToDateItems
        confirmedSection(report: report, items: confirmedItems)

        if !report.unknownItems.isEmpty {
            unknownSection(report: report, items: report.unknownItems)
        }

        if report.isIncomplete {
            MinkCrispText(
                "No project files were modified. Recheck the failed feed or repair its credentials to compare the Unknown packages.",
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                lineLimit: nil
            )
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.bar.color)
            )
        }
    }

    private func controlsBar(report: NuGetUpdateCheckReport?) -> some View {
        HStack(spacing: 12) {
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
            .accessibilityIdentifier("nuget.updates.includePrerelease")

            MinkCrispText(
                "NuGet SemVer ordering",
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )

            Spacer(minLength: 8)

            if let report {
                let feedsText = report.isIncomplete
                    ? "Manual check · \(report.failedFeeds.count) of \(report.checkedFeedCount) feeds failed"
                    : "Manual check · \(report.checkedFeedCount) feeds queried"
                MinkCrispText(
                    feedsText,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }
        }
    }

    private func summaryChipsRow(_ report: NuGetUpdateCheckReport) -> some View {
        HStack(spacing: 8) {
            NuGetBadge(
                text: "\(report.updateAvailableItems.count) Update available",
                tone: .info
            )
            NuGetBadge(
                text: "\(report.upToDateItems.count) Up to date",
                tone: .success
            )
            NuGetBadge(
                text: report.isIncomplete
                    ? "\(report.unknownItems.count) Unknown · failed feed"
                    : "\(report.unknownItems.count) Unknown",
                tone: .warning
            )
            MinkCrispText(
                "States are separate: Unknown is not treated as current",
                size: 11,
                weight: .regular,
                color: MinkPalette.sub.color,
                lineLimit: 1
            )
            Spacer(minLength: 0)
        }
    }

    // MARK: - Incomplete banner (`s7ut5j` / `o304H`)

    private func incompleteBanner(_ report: NuGetUpdateCheckReport) -> some View {
        let failedNames = report.failedFeeds.map(\.sourceKey).joined(separator: ", ")
        let details = report.failedFeeds.map { failure in
            if failure.sanitizedURL.isEmpty || failure.message.contains(failure.sanitizedURL) {
                return "\(failure.sourceKey): \(failure.message) (credentials stripped)"
            }
            return "\(failure.sourceKey): \(failure.message) · \(failure.sanitizedURL) (credentials stripped)"
        }.joined(separator: "\n")

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(
                    .triangleAlert,
                    size: 16,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.warn.color
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        "Check incomplete — \(failedNames) failed",
                        size: 13,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                    MinkCrispText(
                        details,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        horizontalAlignment: .leading,
                        lineLimit: nil
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    ForEach(report.failedFeeds) { failure in
                        NuGetActionButton(
                            title: report.failedFeeds.count == 1
                                ? "Recheck failed feed"
                                : "Recheck \(failure.sourceKey)",
                            icon: .refreshCw,
                            role: .secondary,
                            identifier: "nuget.updates.recheckFailedFeed.\(failure.sourceKey)",
                            helpText: "Retry update check on \(failure.sourceKey)"
                        ) {
                            controller.recheckFailedFeed(sourceKey: failure.sourceKey)
                        }
                    }

                    NuGetActionButton(
                        title: "Open NuGet.config",
                        icon: .fileCode,
                        role: .secondary,
                        identifier: "nuget.updates.openConfig",
                        helpText: "Open NuGet.config to inspect or repair feed credentials"
                    ) {
                        if let path = workspaceConfigPath {
                            onOpenFile?(path)
                        } else {
                            controller.selectedSection = .sources
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(NuGetTone.warning.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(NuGetTone.warning.border, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.incompleteBanner")
    }

    // MARK: - Confirmed results table

    private func confirmedSection(
        report: NuGetUpdateCheckReport,
        items: [NuGetPackageUpdateItem]
    ) -> some View {
        let confirmedFeedsMeta = report.confirmedFeedNames.isEmpty
            ? "Compared successfully"
            : "\(report.confirmedFeedNames.joined(separator: " and ")) · compared successfully"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MinkCrispText(
                    "Confirmed results",
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    confirmedFeedsMeta,
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }

            VStack(alignment: .leading, spacing: 0) {
                tableHeader(lastColumnTitle: "Action", fill: MinkPalette.bar.color)

                if items.isEmpty {
                    MinkCrispText(
                        "No confirmed package comparisons in this check.",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                    .padding(14)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                            }
                            confirmedRow(item)
                        }
                    }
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
            .accessibilityIdentifier("nuget.updates.confirmedTable")
        }
    }

    private func confirmedRow(_ item: NuGetPackageUpdateItem) -> some View {
        let isAvailable = item.status == .updateAvailable
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    item.packageID,
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                if let authors = item.authors, !authors.isEmpty {
                    MinkCrispText(
                        authors,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
            }
            .frame(width: 240, alignment: .leading)

            MinkCrispText(
                item.installedVersion ?? "—",
                size: 12,
                weight: .medium,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .frame(width: 100, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    item.latestVersion ?? "—",
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    item.isPrerelease ? "latest prerelease" : (isAvailable ? "latest stable" : "same version"),
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }
            .frame(width: 160, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                NuGetBadge(
                    text: isAvailable ? "Update available" : "Up to date",
                    tone: isAvailable ? .info : .success
                )
                if !item.statusDetail.isEmpty {
                    MinkCrispText(
                        item.statusDetail,
                        size: 10,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if isAvailable, let latest = item.latestVersion {
                    NuGetActionButton(
                        title: "Update…",
                        role: .secondary,
                        identifier: "nuget.updates.action.\(item.packageID)",
                        helpText: "Review update for \(item.packageID) to \(latest)"
                    ) {
                        controller.requestUpdate(
                            packageID: item.packageID,
                            projectPath: item.projectPath,
                            targetVersion: latest,
                            sourceKey: item.sourceKey ?? controller.selectedSourceKey ?? "nuget.org"
                        )
                    }
                } else {
                    MinkCrispText(
                        "—",
                        size: 12,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
            }
            .frame(width: 100, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 60)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.row.\(item.packageID)")
    }

    // MARK: - Separate Unknown section

    private func unknownSection(
        report: NuGetUpdateCheckReport,
        items: [NuGetPackageUpdateItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MinkCrispText(
                    report.isIncomplete ? "Unknown · feed check failed" : "Unknown",
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.warn.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    "Not compared · kept separate from Up to date",
                    size: 11,
                    weight: .regular,
                    color: MinkPalette.warn.color,
                    lineLimit: 1
                )
            }

            VStack(alignment: .leading, spacing: 0) {
                tableHeader(lastColumnTitle: "Why unknown", fill: NuGetTone.warning.background)

                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                        }
                        unknownRow(item)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(NuGetTone.warning.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(NuGetTone.warning.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.unknownSection")
    }

    private func unknownRow(_ item: NuGetPackageUpdateItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    item.packageID,
                    size: 13,
                    weight: .semibold,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    truncationMode: .tail
                )
                if let authors = item.authors, !authors.isEmpty {
                    MinkCrispText(
                        authors,
                        size: 11,
                        weight: .regular,
                        color: MinkPalette.sub.color,
                        lineLimit: 1
                    )
                }
            }
            .frame(width: 240, alignment: .leading)

            MinkCrispText(
                item.installedVersion ?? "—",
                size: 12,
                weight: .medium,
                color: MinkPalette.ink.color,
                lineLimit: 1
            )
            .frame(width: 100, alignment: .leading)

            VStack(alignment: .leading, spacing: 1) {
                MinkCrispText(
                    "Unknown",
                    size: 12,
                    weight: .semibold,
                    color: MinkPalette.warn.color,
                    lineLimit: 1
                )
                MinkCrispText(
                    "no comparable version",
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }
            .frame(width: 160, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                NuGetBadge(text: "Unknown", tone: .warning)
                MinkCrispText(
                    "Feed metadata unavailable",
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            MinkCrispText(
                item.statusDetail.isEmpty ? "Not compared · not Up to date" : item.statusDetail,
                size: 11,
                weight: .regular,
                color: MinkPalette.warn.color,
                horizontalAlignment: .trailing,
                lineLimit: 2
            )
            .frame(width: 160, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 62)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.updates.unknownRow.\(item.packageID)")
    }

    private func tableHeader(lastColumnTitle: String, fill: Color) -> some View {
        HStack(spacing: 12) {
            MinkCrispText("Package", size: 11, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                .frame(width: 240, alignment: .leading)
            MinkCrispText("Installed", size: 11, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                .frame(width: 100, alignment: .leading)
            MinkCrispText("Available / latest", size: 11, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                .frame(width: 160, alignment: .leading)
            MinkCrispText("Status", size: 11, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                .frame(maxWidth: .infinity, alignment: .leading)
            MinkCrispText(lastColumnTitle, size: 11, weight: .semibold, color: MinkPalette.sub.color, lineLimit: 1)
                .frame(width: lastColumnTitle == "Action" ? 100 : 160, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(fill)
        .overlay(alignment: .bottom) {
            MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
        }
    }
}
