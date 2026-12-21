import AppKit
import MinkDesignSystem
import SwiftUI

/// Self-contained References panel for #76 matching the Pencil `QIWSb`,
/// `AkdNF`, `S9ojbb` and `Ffs4M` states: tab strip, scope/include-declaration
/// header, search progress, stale banner, grouped exact-range rows, Load More,
/// empty feedback and footer.
@MainActor
public struct ReferencesView: View {
    private let model: WorkbenchViewModel
    private let controller: ReferencesController

    public init(model: WorkbenchViewModel, controller: ReferencesController) {
        self.model = model
        self.controller = controller
    }

    private var ui13Regular: NSFont { WorkbenchNSFonts.ui13Regular }
    private var ui13Medium: NSFont { WorkbenchNSFonts.ui13Medium }
    private var ui12Regular: NSFont { WorkbenchNSFonts.ui12Regular }
    private var ui12Medium: NSFont { WorkbenchNSFonts.ui12Medium }
    private var mono13Regular: NSFont { WorkbenchNSFonts.mono13Regular }

    public var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width)
            let height = max(0, proxy.size.height)
            let footerRuleY = max(118, height - 31)
            let groups = controller.groups
            let showsStaleBanner = controller.isStale && !groups.isEmpty
            let rowsTop: CGFloat = showsStaleBanner ? 115 : 85
            let footerText = controller.footerText
            let selectedID = controller.selectedLocationID
            let phase = controller.phase

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.rail.color)
                    .frame(width: width, height: height)

                // MARK: Tab strip
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: 36)

                WorkbenchLabel(
                    text: "Output       Problems       Terminal",
                    x: 17,
                    y: 10,
                    font: ui13Regular,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                WorkbenchLabel(
                    text: controller.tabTitle,
                    x: 257,
                    y: 10,
                    font: ui13Medium,
                    color: MinkPalette.ink.color,
                    accessibilityHidden: true
                )
                Rectangle()
                    .fill(MinkPalette.link.color)
                    .frame(width: 131, height: 2)
                    .offset(x: 248, y: 35)

                tabStripActions(width: width)
                if phase == .searching || phase == .cancelled {
                    ReferencesSearchProgressView(
                        state: phase == .searching ? .searching : .cancelled,
                        onCancel: { controller.cancel() },
                        onResume: { controller.resume() }
                    )
                    .frame(width: 270, height: 28, alignment: .leading)
                    .offset(x: max(360, width - 418), y: 5)
                }

                // MARK: Symbol / scope / include declaration header
                let symbolHeader = controller.query?.symbolHeaderText ?? ""
                MinkIcon(.braces, size: 15, tint: MinkPalette.method.color)
                    .offset(x: 17, y: 51)
                WorkbenchLabel(
                    text: symbolHeader,
                    x: 43,
                    y: 49,
                    font: ui13Regular,
                    color: MinkPalette.ink.color,
                    width: max(0, max(300, width - 456) - 55),
                    alignment: .leading
                )

                let includeDeclaration = controller.query?.includeDeclaration ?? false
                let scopeTitle = controller.query?.scope.title ?? ReferenceScope.entireSolution.title
                headerControls(
                    width: width,
                    includeDeclaration: includeDeclaration,
                    scopeTitle: scopeTitle
                )

                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: 78)

                // MARK: Stale banner
                if showsStaleBanner {
                    MinkIcon(.triangleAlert, size: 15, tint: MinkPalette.warn.color)
                        .offset(x: 18, y: 89)
                    WorkbenchLabel(
                        text: "Some results may be outdated because files have changed.",
                        x: 43,
                        y: 88,
                        font: ui13Regular,
                        color: MinkPalette.sub.color
                    )
                    Button {
                        controller.refresh(in: model)
                    } label: {
                        WorkbenchLabel(
                            text: "Refresh Results",
                            x: 0,
                            y: 0,
                            font: ui13Regular,
                            color: MinkPalette.link.color
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("workbench.references.refresh")
                    .offset(x: max(43, width - 174), y: 88)
                }

                // MARK: Content
                content(
                    width: width,
                    rowsTop: rowsTop,
                    bodyBottom: footerRuleY,
                    groups: groups,
                    selectedID: selectedID,
                    phase: phase
                )

                // MARK: Footer
                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: footerRuleY)
                WorkbenchLabel(
                    text: footerText,
                    x: 19,
                    y: footerRuleY + 8,
                    font: ui12Regular,
                    color: MinkPalette.sub.color
                )
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workbench.references.panel")
        }
    }

    private func tabStripActions(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Button {
                controller.refresh(in: model)
            } label: {
                MinkIcon(.refreshCw, size: 15, tint: MinkPalette.sub.color)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh references")
            .accessibilityIdentifier("workbench.references.toolbar.refresh")
            .offset(x: width - 112, y: 4)

            Button {
                controller.toggleAllGroups()
            } label: {
                MinkIcon(.chevronsDownUp, size: 15, tint: MinkPalette.sub.color)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Collapse or expand all groups")
            .accessibilityIdentifier("workbench.references.toolbar.collapse")
            .offset(x: width - 78, y: 4)

            Button {
                controller.dismiss()
            } label: {
                MinkIcon(.x, size: 15, tint: MinkPalette.sub.color)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close references")
            .accessibilityIdentifier("workbench.references.toolbar.close")
            .offset(x: width - 44, y: 4)
        }
    }

    private func headerControls(
        width: CGFloat,
        includeDeclaration: Bool,
        scopeTitle: String
    ) -> some View {
        let scopeLabelX = max(300, width - 456)
        let selectorX = max(scopeLabelX + 52, width - 404)
        let checkboxX = max(selectorX + 189, width - 215)

        return ZStack(alignment: .topLeading) {
            WorkbenchLabel(
                text: "Scope",
                x: scopeLabelX,
                y: 49,
                font: ui12Regular,
                color: MinkPalette.sub.color
            )

            Menu {
                ForEach(ReferenceScope.allCases, id: \.self) { scope in
                    Button {
                        controller.setScope(scope, in: model)
                    } label: {
                        if scope == controller.query?.scope {
                            Label(scope.title, systemImage: "checkmark")
                        } else {
                            Text(scope.title)
                        }
                    }
                }
            } label: {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.bar.color)
                        .frame(width: 156, height: 27)
                    WorkbenchLabel(
                        text: scopeTitle,
                        x: 12,
                        y: 5,
                        font: ui12Regular,
                        color: MinkPalette.ink.color
                    )
                    MinkIcon(.chevronDown, size: 15, tint: MinkPalette.sub.color)
                        .offset(x: 132, y: 6)
                }
                .frame(width: 156, height: 27, alignment: .topLeading)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Scope: \(scopeTitle)")
            .accessibilityIdentifier("workbench.references.scope")
            .offset(x: selectorX, y: 43)

            Button {
                controller.setIncludeDeclaration(!includeDeclaration, in: model)
            } label: {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(MinkPalette.sub.color, lineWidth: 1.25)
                        .frame(width: 15, height: 15)
                    if includeDeclaration {
                        MinkIcon(.check, size: 11, tint: MinkPalette.link.color)
                            .offset(x: 2, y: 2)
                    }
                    WorkbenchLabel(
                        text: "Include declaration",
                        x: 23,
                        y: 0,
                        font: ui12Regular,
                        color: MinkPalette.ink.color
                    )
                }
                .frame(width: 150, height: 27, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Include declaration")
            .accessibilityValue(includeDeclaration ? "checked" : "unchecked")
            .accessibilityIdentifier("workbench.references.includeDeclaration")
            .offset(x: checkboxX, y: 49)
        }
    }

    @ViewBuilder
    private func content(
        width: CGFloat,
        rowsTop: CGFloat,
        bodyBottom: CGFloat,
        groups: [ReferenceGroup],
        selectedID: String?,
        phase: ReferenceSearchPhase
    ) -> some View {
        let availableHeight = max(0, bodyBottom - rowsTop)
        let rowWidth = max(0, width - 32)

        if groups.isEmpty {
            emptyOrPendingContent(phase: phase, rowsTop: rowsTop, width: width)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(groups) { group in
                        ReferenceGroupRowView(
                            group: group,
                            isStale: controller.isStale(group),
                            isExpanded: group.isExpanded,
                            width: rowWidth,
                            fonts: (ui12Regular, ui13Regular, ui12Medium)
                        ) {
                            controller.toggleGroup(group.documentId)
                        }
                        .padding(.leading, 16)

                        if group.isExpanded {
                            ForEach(group.rows) { location in
                                ReferenceResultRowView(
                                    location: location,
                                    isSelected: location.id == selectedID,
                                    isStale: controller.isStale(location),
                                    width: rowWidth,
                                    fonts: (ui13Regular, mono13Regular)
                                ) {
                                    controller.activate(location, in: model)
                                }
                                .padding(.leading, 16)
                            }
                        }
                    }

                    if controller.hasMorePages {
                        Button {
                            controller.loadNextPage()
                        } label: {
                            WorkbenchLabel(
                                text: "Load More",
                                x: 0,
                                y: 0,
                                font: ui12Regular,
                                color: MinkPalette.link.color
                            )
                            .frame(height: 28, alignment: .center)
                            .padding(.leading, 70)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(phase == .searching)
                        .accessibilityIdentifier("workbench.references.loadMore")
                    } else if controller.isTruncated {
                        WorkbenchLabel(
                            text: "Showing the first results only",
                            x: 0,
                            y: 0,
                            font: ui12Regular,
                            color: MinkPalette.sub.color
                        )
                        .frame(height: 28, alignment: .center)
                        .padding(.leading, 70)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 0)
            }
            .frame(width: width, height: availableHeight, alignment: .topLeading)
            .offset(x: 0, y: rowsTop)
        }
    }

    @ViewBuilder
    private func emptyOrPendingContent(
        phase: ReferenceSearchPhase,
        rowsTop: CGFloat,
        width: CGFloat
    ) -> some View {
        switch phase {
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    MinkIcon(.info, size: 17, tint: MinkPalette.sub.color)
                    WorkbenchLabel(
                        text: "References unavailable",
                        x: 0,
                        y: 0,
                        font: ui13Medium,
                        color: MinkPalette.ink.color
                    )
                }
                if !message.isEmpty {
                    WorkbenchLabel(
                        text: message,
                        x: 25,
                        y: 0,
                        font: ui12Regular,
                        color: MinkPalette.sub.color,
                        width: max(0, width - 60),
                        alignment: .leading,
                        lineLimit: 2
                    )
                }
            }
            .padding(.leading, 18)
            .padding(.top, rowsTop + 22)
            .frame(width: width, alignment: .leading)
        case .complete:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    MinkIcon(.info, size: 17, tint: MinkPalette.sub.color)
                    WorkbenchLabel(
                        text: "No references found",
                        x: 0,
                        y: 0,
                        font: ui13Medium,
                        color: MinkPalette.ink.color
                    )
                }
                WorkbenchLabel(
                    text: controller.emptyDetailText,
                    x: 25,
                    y: 0,
                    font: ui12Regular,
                    color: MinkPalette.sub.color,
                    width: max(0, width - 60),
                    alignment: .leading,
                    lineLimit: 2
                )
            }
            .padding(.leading, 18)
            .padding(.top, rowsTop + 22)
            .frame(width: width, alignment: .leading)
            .accessibilityIdentifier("workbench.references.empty")
        case .searching, .cancelled, .idle:
            Color.clear.frame(width: width, height: 1)
        }
    }
}

/// Search progress variants from `sekjW` (`Searching solution…` + Cancel,
/// `Search cancelled` + Resume). Exposed separately for focused UI tests.
@MainActor
public struct ReferencesSearchProgressView: View {
    public enum State: Sendable, Equatable {
        case searching
        case cancelled
        case complete
    }

    private let state: State
    private let onCancel: () -> Void
    private let onResume: () -> Void

    public init(
        state: State,
        onCancel: @escaping () -> Void = {},
        onResume: @escaping () -> Void = {}
    ) {
        self.state = state
        self.onCancel = onCancel
        self.onResume = onResume
    }

    public var body: some View {
        let font = WorkbenchNSFonts.ui12Regular
        HStack(spacing: 0) {
            switch state {
            case .searching:
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.65)
                    .frame(width: 15, height: 15)
                WorkbenchLabel(
                    text: "Searching solution…",
                    x: 0,
                    y: 0,
                    font: font,
                    color: MinkPalette.sub.color
                )
                .padding(.leading, 8)
                Spacer(minLength: 4)
                Button("Cancel", action: onCancel)
                    .buttonStyle(.plain)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)
                    .accessibilityIdentifier("workbench.references.cancel")
            case .cancelled:
                MinkIcon(.circleX, size: 15, tint: MinkPalette.sub.color)
                WorkbenchLabel(
                    text: "Search cancelled",
                    x: 0,
                    y: 0,
                    font: font,
                    color: MinkPalette.sub.color
                )
                .padding(.leading, 8)
                Spacer(minLength: 4)
                Button("Resume", action: onResume)
                    .buttonStyle(.plain)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.link.color)
                    .accessibilityIdentifier("workbench.references.resume")
            case .complete:
                MinkIcon(.circleCheck, size: 15, tint: MinkPalette.sub.color)
                WorkbenchLabel(
                    text: "Search complete",
                    x: 0,
                    y: 0,
                    font: font,
                    color: MinkPalette.sub.color
                )
                .padding(.leading, 8)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 28)
        .accessibilityIdentifier("workbench.references.progress")
    }
}

@MainActor
private struct ReferenceGroupRowView: View {
    let group: ReferenceGroup
    let isStale: Bool
    let isExpanded: Bool
    let width: CGFloat
    let fonts: (NSFont, NSFont, NSFont)
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            ZStack(alignment: .topLeading) {
                Color.clear
                MinkIcon(isExpanded ? .chevronDown : .chevronRight, size: 15, tint: MinkPalette.sub.color)
                    .offset(x: 5, y: 7)
                WorkbenchLabel(
                    text: group.languageLabel,
                    x: 29,
                    y: 6,
                    font: fonts.0,
                    color: MinkPalette.pass.color
                )
                WorkbenchLabel(
                    text: group.fileName,
                    x: 54,
                    y: 5,
                    font: fonts.1,
                    color: MinkPalette.ink.color,
                    width: 124,
                    alignment: .leading
                )
                if isStale {
                    MinkIcon(.triangleAlert, size: 15, tint: MinkPalette.warn.color)
                        .offset(x: 186, y: 6)
                }
                WorkbenchLabel(
                    text: group.countText,
                    x: 220,
                    y: 6,
                    font: fonts.0,
                    color: MinkPalette.sub.color
                )
                if let projectLabel = group.projectLabel {
                    WorkbenchLabel(
                        text: projectLabel,
                        x: 262,
                        y: 6,
                        font: fonts.2,
                        color: MinkPalette.sub.color,
                        width: max(0, width - 270),
                        alignment: .leading
                    )
                }
            }
            .frame(width: width, height: 28, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(groupAccessibilityLabel)
        .accessibilityIdentifier("workbench.references.group.\(group.documentId)")
    }

    private var groupAccessibilityLabel: String {
        var parts = [group.fileName, group.languageLabel, group.countText]
        if let projectLabel = group.projectLabel { parts.append(projectLabel) }
        if isStale { parts.append("outdated") }
        return parts.joined(separator: ", ")
    }
}

@MainActor
private struct ReferenceResultRowView: View {
    let location: ReferenceLocation
    let isSelected: Bool
    let isStale: Bool
    let width: CGFloat
    let fonts: (NSFont, NSFont)
    let onActivate: () -> Void

    var body: some View {
        Button(action: onActivate) {
            ZStack(alignment: .topLeading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.selection.color)
                        .frame(width: width, height: 28)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.link.color, lineWidth: 1)
                        .frame(width: width, height: 28)
                } else {
                    Color.clear.frame(width: width, height: 28)
                }

                WorkbenchLabel(
                    text: location.positionLabel,
                    x: 55,
                    y: 5,
                    font: fonts.0,
                    color: MinkPalette.sub.color
                )

                sourceMatch
                    .offset(x: 133, y: 3)
                    .frame(width: max(0, width - 133 - 8), height: 22, alignment: .leading)
                    .clipped()
            }
            .frame(width: width, height: 28, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("workbench.references.row.\(location.id)")
    }

    private var sourceMatch: some View {
        HStack(spacing: 0) {
            if !location.preview.prefix.isEmpty {
                Text(location.preview.prefix)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.code.color)
            }
            Text(location.preview.match)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                .foregroundStyle(MinkPalette.ink.color)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(MinkPalette.selection.color)
                )
            if !location.preview.suffix.isEmpty {
                Text(location.preview.suffix)
                    .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.code.color)
            }
        }
        .lineLimit(1)
    }

    private var accessibilityLabel: String {
        var parts = [
            location.fileName,
            "line \(location.displayLine)",
            "column \(location.range.start.character + 1)",
            location.preview.lineText,
        ]
        if isStale { parts.append("outdated") }
        return parts.joined(separator: ", ")
    }
}
