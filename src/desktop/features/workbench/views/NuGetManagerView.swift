import MinkDesignSystem
import SwiftUI

/// Top-level NuGet Manager content host combining the active NuGet section
/// (`.sources`, `.installed`, `.browse`, `.updates`, `.consolidate`) with the
/// modal sheet overlay from `NuGetSheetsView`.
@MainActor
public struct NuGetManagerView: View {
    @Bindable private var controller: NuGetController
    public let onRestorePackages: (() -> Void)?
    public let onOpenFile: ((String) -> Void)?

    public init(
        controller: NuGetController,
        onRestorePackages: (() -> Void)? = nil,
        onOpenFile: ((String) -> Void)? = nil
    ) {
        self.controller = controller
        self.onRestorePackages = onRestorePackages
        self.onOpenFile = onOpenFile
    }

    public var body: some View {
        ZStack {
            activeSectionView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MinkPalette.canvas.color)

            NuGetSheetsView(controller: controller)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.manager")
    }

    @ViewBuilder
    private var activeSectionView: some View {
        switch controller.selectedSection {
        case .sources:
            NuGetSourcesView(controller: controller, onOpenFile: onOpenFile)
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

// MARK: - Consolidate multi-project version drift view

@MainActor
private struct NuGetConsolidateView: View {
    @Bindable var controller: NuGetController

    private var entries: [NuGetConsolidateEntry] {
        NuGetConsolidateCalculator.driftEntries(in: controller)
    }

    private var toolStripSubtitle: String {
        if entries.isEmpty {
            return "All multi-project package versions are aligned · offline"
        }
        return "\(entries.count) package\(entries.count == 1 ? "" : "s") with version drift across projects · offline"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NuGetToolStrip(title: "Consolidate", subtitle: toolStripSubtitle) {
                NuGetActionButton(
                    title: "Refresh Offline",
                    icon: .refreshCw,
                    role: .secondary,
                    identifier: "nuget.consolidate.refresh",
                    helpText: "Re-inspect all workspace projects for package version drift"
                ) {
                    for project in controller.projects {
                        controller.loadReferencesOffline(forProjectPath: project.path)
                    }
                }
            }

            Group {
                if entries.isEmpty {
                    VStack(spacing: 12) {
                        Spacer(minLength: 24)
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(NuGetTone.success.background)
                            MinkIcon(
                                .circleCheck,
                                size: 24,
                                accessibilityLabel: nil,
                                appliesBakedRotation: false,
                                tint: MinkPalette.pass.color
                            )
                        }
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)

                        MinkCrispText(
                            "No version drift across workspace projects",
                            size: 17,
                            weight: .semibold,
                            color: MinkPalette.ink.color,
                            horizontalAlignment: .center,
                            lineLimit: 1
                        )
                        MinkCrispText(
                            "Every package referenced by more than one project uses the same version.",
                            size: 12,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            horizontalAlignment: .center,
                            lineLimit: nil
                        )
                        Spacer(minLength: 24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            NuGetBanner(
                                icon: .layers,
                                tone: .warning,
                                title: "Packages referenced at different versions across projects",
                                detail: "Inspect each project’s declared version below before aligning versions through Updates or Directory.Packages.props."
                            )

                            ForEach(entries) { entry in
                                consolidateCard(entry)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Consolidate")
            .accessibilityIdentifier("nuget.consolidate")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MinkPalette.canvas.color)
    }

    private func consolidateCard(_ entry: NuGetConsolidateEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    MinkCrispText(
                        entry.packageID,
                        size: 14,
                        weight: .semibold,
                        color: MinkPalette.ink.color,
                        lineLimit: 1
                    )
                    if let authors = entry.authors, !authors.isEmpty {
                        MinkCrispText(
                            authors,
                            size: 11,
                            weight: .regular,
                            color: MinkPalette.sub.color,
                            lineLimit: 1
                        )
                    }
                }
                Spacer(minLength: 8)
                NuGetBadge(
                    text: "\(entry.distinctVersions.count) versions across \(entry.projectVersions.count) projects",
                    tone: .warning
                )
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entry.projectVersions.enumerated()), id: \.element.id) { index, proj in
                    if index > 0 {
                        MinkHairlineDivider(axis: .horizontal, color: MinkPalette.line)
                    }
                    HStack(spacing: 10) {
                        MinkIcon(
                            .box,
                            size: 13,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.iconProject.color
                        )
                        .accessibilityHidden(true)

                        MinkCrispText(
                            proj.projectName,
                            size: 12,
                            weight: .medium,
                            color: MinkPalette.ink.color,
                            lineLimit: 1
                        )
                        Spacer(minLength: 8)
                        MinkCrispText(
                            proj.version,
                            size: 12,
                            weight: .semibold,
                            color: MinkPalette.link.color,
                            lineLimit: 1
                        )
                        NuGetActionButton(
                            title: "Inspect",
                            role: .secondary,
                            identifier: "nuget.consolidate.inspect.\(entry.packageID).\(proj.projectName)"
                        ) {
                            controller.selectedProjectPath = proj.projectPath
                            controller.selectedSection = .installed
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.bar.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nuget.consolidate.package.\(entry.packageID)")
    }
}
