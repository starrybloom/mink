import AppKit
import MinkDesignSystem
import SwiftUI

/// Resize boundary, drag grip, and live point-width readout rendered along the
/// leading edge of `WorkbenchPropertiesInspectorView` (`c4VUEY`/`nKFJN` &
/// `JRV0z`/`VRP4t`).
@MainActor
public struct WorkbenchPropertiesResizeOverlayView: View {
    public let resizeState: PropertiesInspectorResizeState
    public let boundaryX: CGFloat
    public let topY: CGFloat
    public let height: CGFloat
    /// When non-nil, renders the keyboard divider boundary and
    /// `Properties width` adjustment popover (`KB2IE` / `N08lD6`).
    public let keyboardResizeWidth: CGFloat?

    public init(
        resizeState: PropertiesInspectorResizeState,
        boundaryX: CGFloat,
        topY: CGFloat = 52,
        height: CGFloat = 1046,
        keyboardResizeWidth: CGFloat? = nil
    ) {
        self.resizeState = resizeState
        self.boundaryX = boundaryX
        self.topY = topY
        self.height = height
        self.keyboardResizeWidth = keyboardResizeWidth
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            switch resizeState {
            case .idle:
                EmptyView()
            case .hoveringDivider:
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(MinkPalette.line.color)
                        .frame(width: 2, height: height)
                        .offset(x: boundaryX - 2, y: topY)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.sub.color)
                        .frame(width: 8, height: 56)
                        .offset(x: boundaryX - 4, y: topY + 454)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            case let .resizing(width):
                let readoutText = "\(Int(round(width))) pt"
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(MinkPalette.link.color)
                        .frame(width: 4, height: height)
                        .offset(x: boundaryX - 2, y: topY)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(MinkPalette.dialogPrimaryButtonFill.color)
                        .frame(width: 8, height: 56)
                        .offset(x: boundaryX - 4, y: topY + 454)

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.controlFace.color)
                            .frame(width: 74, height: 28)

                        WorkbenchLabel(
                            text: readoutText,
                            x: 15,
                            y: 6,
                            font: WorkbenchNSFonts.ui13Regular,
                            color: MinkPalette.ink.color,
                            accessibilityHidden: true
                        )
                    }
                    .frame(width: 74, height: 28, alignment: .topLeading)
                    .offset(x: boundaryX - 90, y: topY + 463)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Properties inspector width \(readoutText)")
                    .accessibilityIdentifier("workbench.properties.widthReadout")
                }
                .allowsHitTesting(false)
            }

            if let keyboardResizeWidth {
                Rectangle()
                    .fill(MinkPalette.primaryFocusRing.color)
                    .frame(width: 4, height: height)
                    .offset(x: boundaryX - 2, y: topY)
                    .accessibilityHidden(true)

                WorkbenchDividerAdjustmentPopoverView(width: keyboardResizeWidth)
                    .offset(x: boundaryX - 396, y: topY + 463)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Resizable Domain 13 Properties inspector supporting compact (`264pt`) and
/// expanded (`336pt`) layouts, all 20 properties across 5 collapsible groups,
/// live property filtering, copy-path command, choice controls, boolean switch,
/// drill-down links, and a contextual help footer.
@MainActor
public struct WorkbenchPropertiesInspectorView: View {
    @Bindable private var model: WorkbenchPropertiesModel
    @State private var dragStartWidth: CGFloat?
    @State private var hoveredAction: String?

    private static let ui15Semibold = MinkTypography.nsFont(size: 15, weight: .semibold, family: .ui)
    private static let ui16Semibold = MinkTypography.nsFont(size: 16, weight: .semibold, family: .ui)
    private static let mono12Regular = MinkTypography.nsFont(size: 12, weight: .regular, family: .monospaced)
    private static let helpFooterHeight: CGFloat = 103

    public init(model: WorkbenchPropertiesModel) {
        self.model = model
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let isCompact = width <= 290
            let layout = Metrics(width: width, isCompact: isCompact)
            let footerY = max(200, height - Self.helpFooterHeight)

            ZStack(alignment: .topLeading) {
                // Panel surface
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: height)

                // Header
                WorkbenchLabel(
                    text: "Properties",
                    x: 16,
                    y: 15,
                    font: Self.ui16Semibold,
                    color: MinkPalette.ink.color
                )
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("workbench.properties.title")

                headerIconButton(
                    id: "more",
                    icon: .ellipsis,
                    iconX: width - 66,
                    iconY: 16,
                    iconSize: 17,
                    label: "Properties options",
                    identifier: "workbench.properties.more"
                ) {}

                headerIconButton(
                    id: "close",
                    icon: .x,
                    iconX: width - 32,
                    iconY: 17,
                    iconSize: 15,
                    label: "Close Properties inspector",
                    identifier: "workbench.properties.close"
                ) {
                    model.onCloseInspector?()
                }

                // Filter bar
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.canvas.color)
                    .frame(width: max(40, width - 60), height: 28)
                    .offset(x: 14, y: 49)

                if model.isFilterFocused {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .frame(width: max(44, width - 56), height: 32)
                        .offset(x: 12, y: 47)
                        .accessibilityHidden(true)
                }

                WorkbenchIcon(
                    .search,
                    x: 23,
                    y: 56,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.sub.color
                )

                if model.filterQuery.isEmpty {
                    WorkbenchLabel(
                        text: "Filter properties",
                        x: 45,
                        y: 55,
                        font: WorkbenchNSFonts.ui13Regular,
                        color: MinkPalette.sub.color,
                        accessibilityHidden: true
                    )
                    .allowsHitTesting(false)
                }

                TextField("", text: $model.filterQuery)
                    .textFieldStyle(.plain)
                    .font(WorkbenchFonts.ui13Regular)
                    .foregroundStyle(MinkPalette.ink.color)
                    .frame(width: max(20, width - 100), height: 18)
                    .offset(x: 45, y: 54)
                    .accessibilityLabel("Filter properties")
                    .accessibilityIdentifier("workbench.properties.filter")

                headerIconButton(
                    id: "filterOptions",
                    icon: .listFilter,
                    iconX: width - 34,
                    iconY: 54,
                    iconSize: 18,
                    label: "Property filter options",
                    identifier: "workbench.properties.filterOptions"
                ) {}

                // Active file header + copy-path command
                WorkbenchIcon(
                    .fileCode,
                    x: 16,
                    y: 99,
                    width: 26,
                    height: 26,
                    tint: MinkPalette.pass.color
                )

                WorkbenchLabel(
                    text: model.documentFileName,
                    x: 53,
                    y: 92,
                    font: Self.ui15Semibold,
                    color: MinkPalette.ink.color,
                    width: max(40, width - 98),
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityIdentifier("workbench.properties.documentName")

                WorkbenchLabel(
                    text: model.documentLocationSubtitle,
                    x: 53,
                    y: 114,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color,
                    width: max(40, width - 98),
                    alignment: .leading,
                    truncationMode: .tail
                )
                .accessibilityIdentifier("workbench.properties.documentPath")

                headerIconButton(
                    id: "copyPath",
                    icon: .copy,
                    iconX: width - 35,
                    iconY: 102,
                    iconSize: 15,
                    label: "Copy path for \(model.documentFileName)",
                    identifier: "workbench.properties.copyPath"
                ) {
                    model.copyPath()
                }

                // Property groups
                propertyGroupsBody(layout: layout, maxBottomY: footerY)

                // Contextual help footer pinned to the bottom edge
                contextHelpFooter(width: width, y: footerY)

                // Interactive leading resize edge
                Color.clear
                    .frame(width: 8, height: height)
                    .contentShape(Rectangle())
                    .offset(x: 0, y: 0)
                    .workbenchResizeCursor(.resizeLeftRight)
                    .onHover { hovering in
                        if dragStartWidth == nil {
                            model.resizeState = hovering ? .hoveringDivider : .idle
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                if dragStartWidth == nil {
                                    dragStartWidth = model.inspectorWidth
                                }
                                let start = dragStartWidth ?? model.inspectorWidth
                                let proposed = start - value.translation.width
                                model.setInspectorWidth(proposed)
                                model.resizeState = .resizing(width: model.inspectorWidth)
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                                model.resizeState = .idle
                            }
                    )
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Properties inspector")
        .accessibilityIdentifier("workbench.properties.inspector")
    }

    // MARK: - Layout metrics

    @MainActor
    private struct Metrics {
        let width: CGFloat
        let isCompact: Bool

        var valueFont: NSFont {
            isCompact ? WorkbenchNSFonts.ui12Regular : WorkbenchNSFonts.ui13Regular
        }

        var selectedLabelFont: NSFont {
            isCompact ? WorkbenchNSFonts.ui12Medium : WorkbenchNSFonts.ui13Medium
        }

        var monoFont: NSFont {
            isCompact ? WorkbenchPropertiesInspectorView.mono12Regular : WorkbenchNSFonts.mono13Regular
        }

        var dividerWidth: CGFloat { max(0, width - 30) }
        var selectionWidth: CGFloat { max(0, width - 18) }
        var valueX: CGFloat { isCompact ? 127 : 151 }
        var controlX: CGFloat { isCompact ? 120 : 144 }
        var controlWidth: CGFloat { min(176, max(48, width - controlX - 16)) }
        var chevronX: CGFloat { width - 36 }
        var switchX: CGFloat { width - 51 }
    }

    // MARK: - Groups and rows

    private struct GroupPlacement: Identifiable {
        let group: PropertiesInspectorGroup
        let dividerY: CGFloat
        let isCollapsed: Bool
        var id: PropertiesInspectorGroupID { group.id }
    }

    private func computePlacements() -> [GroupPlacement] {
        var result: [GroupPlacement] = []
        var cursorY: CGFloat = 148
        let isFiltering = !model.filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        for group in model.filteredGroups {
            let collapsed = !isFiltering && model.isGroupCollapsed(group.id)
            result.append(GroupPlacement(group: group, dividerY: cursorY, isCollapsed: collapsed))
            if collapsed {
                cursorY += 42
            } else {
                // Exact 159pt pitch for a 4-row group (42pt header + 4 * 29pt rows + 1pt breathing)
                cursorY += 42 + CGFloat(group.entries.count) * 29 + 1
            }
        }
        return result
    }

    @ViewBuilder
    private func propertyGroupsBody(layout: Metrics, maxBottomY: CGFloat) -> some View {
        let placements = computePlacements()
        let bodyTop: CGFloat = 148
        let bodyHeight = max(0, maxBottomY - bodyTop)
        let contentHeight: CGFloat = {
            guard let last = placements.last else { return bodyHeight }
            let lastBottom = last.isCollapsed
                ? last.dividerY + 42
                : last.dividerY + 42 + CGFloat(last.group.entries.count) * 29
            return max(bodyHeight, lastBottom - bodyTop + 12)
        }()

        if placements.isEmpty {
            WorkbenchLabel(
                text: "No matching properties",
                x: 16,
                y: 172,
                font: WorkbenchNSFonts.ui13Regular,
                color: MinkPalette.sub.color,
                width: max(0, layout.width - 32),
                alignment: .center
            )
            .accessibilityIdentifier("workbench.properties.empty")
        } else {
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ForEach(placements) { placement in
                        let localDivY = placement.dividerY - bodyTop
                        groupSection(
                            placement.group,
                            dividerY: localDivY,
                            isCollapsed: placement.isCollapsed,
                            layout: layout
                        )
                    }
                }
                .frame(width: layout.width, height: contentHeight, alignment: .topLeading)
            }
            .scrollIndicators(contentHeight > bodyHeight ? .automatic : .never)
            .frame(width: layout.width, height: bodyHeight, alignment: .topLeading)
            .offset(x: 0, y: bodyTop)
        }
    }

    @ViewBuilder
    private func groupSection(
        _ group: PropertiesInspectorGroup,
        dividerY: CGFloat,
        isCollapsed: Bool,
        layout: Metrics
    ) -> some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(width: layout.dividerWidth, height: 1)
            .offset(x: 15, y: dividerY)

        WorkbenchIcon(
            isCollapsed ? .chevronRight : .chevronDown,
            x: 13,
            y: dividerY + 11,
            width: 14,
            height: 14,
            tint: MinkPalette.sub.color
        )

        WorkbenchIcon(
            group.icon,
            x: 33,
            y: dividerY + 10,
            width: 16,
            height: 16,
            tint: MinkPalette.sub.color
        )

        WorkbenchLabel(
            text: group.title,
            x: 57,
            y: dividerY + 9,
            font: WorkbenchNSFonts.ui13Semibold,
            color: MinkPalette.ink.color,
            accessibilityHidden: true
        )

        Button {
            model.toggleGroup(group.id)
        } label: {
            Color.clear
                .frame(width: max(0, layout.width - 24), height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 10, y: dividerY + 4)
        .accessibilityLabel("\(group.title) properties group")
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityIdentifier("workbench.properties.group.\(group.id.rawValue)")

        if !isCollapsed {
            ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                let rowY = dividerY + 42 + CGFloat(index) * 29
                propertyRow(entry, rowY: rowY, layout: layout)
            }
        }
    }

    @ViewBuilder
    private func propertyRow(
        _ entry: PropertiesInspectorEntry,
        rowY: CGFloat,
        layout: Metrics
    ) -> some View {
        let isSelected = model.selectedEntryID == entry.id

        ZStack(alignment: .topLeading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(MinkPalette.selection.color)
                    .frame(width: layout.selectionWidth, height: 29)
                    .offset(x: 9, y: rowY - 6)
            }

            // Row selection hit target
            Button {
                model.selectEntry(entry.id)
            } label: {
                Color.clear
                    .frame(width: layout.selectionWidth, height: 29)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 9, y: rowY - 6)
            .accessibilityLabel("\(entry.label): \(entry.value.displayText)")
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.properties.row.\(entry.id)")

            // Label
            WorkbenchLabel(
                text: entry.label,
                x: 19,
                y: rowY,
                font: isSelected ? layout.selectedLabelFont : layout.valueFont,
                color: isSelected ? MinkPalette.ink.color : MinkPalette.sub.color,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)

            // Value control
            propertyValueView(entry, rowY: rowY, isSelected: isSelected, layout: layout)
        }
    }

    @ViewBuilder
    private func propertyValueView(
        _ entry: PropertiesInspectorEntry,
        rowY: CGFloat,
        isSelected: Bool,
        layout: Metrics
    ) -> some View {
        switch entry.value {
        case let .plain(text):
            WorkbenchLabel(
                text: text,
                x: layout.valueX,
                y: rowY,
                font: layout.valueFont,
                color: MinkPalette.ink.color,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)

        case let .link(text):
            Button {
                model.activateLink(entryID: entry.id)
            } label: {
                WorkbenchLabel(
                    text: text,
                    x: 0,
                    y: 0,
                    font: layout.valueFont,
                    color: MinkPalette.link.color,
                    accessibilityHidden: true
                )
            }
            .buttonStyle(.plain)
            .offset(x: layout.valueX, y: rowY)
            .accessibilityLabel("\(entry.label) \(text)")
            .accessibilityAddTraits(.isLink)
            .accessibilityIdentifier("workbench.properties.link.\(entry.id)")

        case let .monospacedLink(text):
            Button {
                model.activateLink(entryID: entry.id)
            } label: {
                WorkbenchLabel(
                    text: text,
                    x: 0,
                    y: 0,
                    font: layout.monoFont,
                    color: MinkPalette.link.color,
                    accessibilityHidden: true
                )
            }
            .buttonStyle(.plain)
            .offset(x: layout.valueX, y: rowY - (layout.isCompact ? 0.5 : 1.0))
            .accessibilityLabel("\(entry.label) \(text)")
            .accessibilityAddTraits(.isLink)
            .accessibilityIdentifier("workbench.properties.link.\(entry.id)")

        case let .statusPass(text):
            WorkbenchIcon(
                .circleCheck,
                x: layout.valueX,
                y: rowY + 1,
                width: 14,
                height: 14,
                tint: MinkPalette.pass.color
            )
            WorkbenchLabel(
                text: text,
                x: layout.valueX + 20,
                y: rowY,
                font: layout.valueFont,
                color: MinkPalette.pass.color,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)

        case let .choice(selected, _):
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isSelected ? MinkPalette.canvas.color : MinkPalette.controlFace.color)
                    .frame(width: layout.controlWidth, height: 23)
                    .offset(x: layout.controlX, y: rowY - 3)

                WorkbenchLabel(
                    text: selected,
                    x: layout.valueX,
                    y: rowY,
                    font: layout.valueFont,
                    color: MinkPalette.ink.color,
                    accessibilityHidden: true
                )
                .allowsHitTesting(false)

                WorkbenchIcon(
                    .chevronsUpDown,
                    x: layout.chevronX,
                    y: rowY + 2,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )

                Button {
                    model.selectEntry(entry.id)
                    model.cycleChoice(entryID: entry.id)
                } label: {
                    Color.clear
                        .frame(width: layout.controlWidth, height: 23)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: layout.controlX, y: rowY - 3)
                .accessibilityLabel(entry.label)
                .accessibilityValue(selected)
                .accessibilityIdentifier("workbench.properties.choice.\(entry.id)")
            }

        case let .toggle(isEnabled):
            let trackX = layout.switchX
            let thumbX = isEnabled ? trackX + 15 : trackX + 2
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isEnabled ? MinkPalette.dialogPrimaryButtonFill.color : MinkPalette.line.color)
                    .frame(width: 33, height: 19)
                    .offset(x: trackX, y: rowY - 1)

                Circle()
                    .fill(Color.white)
                    .frame(width: 15, height: 15)
                    .offset(x: thumbX, y: rowY + 1)

                Button {
                    model.selectEntry(entry.id)
                    model.toggleBoolean(entryID: entry.id)
                } label: {
                    Color.clear
                        .frame(width: 37, height: 23)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: trackX - 2, y: rowY - 3)
                .accessibilityLabel(entry.label)
                .accessibilityValue(isEnabled ? "On" : "Off")
                .accessibilityIdentifier("workbench.properties.toggle.\(entry.id)")
            }
        }
    }

    // MARK: - Context help footer

    @ViewBuilder
    private func contextHelpFooter(width: CGFloat, y: CGFloat) -> some View {
        let entry = model.selectedEntry
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.rail.color)
                .frame(width: width, height: Self.helpFooterHeight)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)

            WorkbenchIcon(
                .info,
                x: 16,
                y: 16,
                width: 15,
                height: 15,
                tint: MinkPalette.link.color
            )

            WorkbenchLabel(
                text: entry?.helpTitle ?? "Properties",
                x: 39,
                y: 15,
                font: WorkbenchNSFonts.ui13Semibold,
                color: MinkPalette.ink.color
            )
            .accessibilityIdentifier("workbench.properties.helpTitle")

            MinkCrispText(
                entry?.helpDescription ?? "Select a property to inspect its effect.",
                font: WorkbenchNSFonts.ui13Regular,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                verticalAlignment: .top,
                lineLimit: 3,
                truncationMode: .tail,
                lineSpacing: 3
            )
            .frame(width: max(0, width - 34), alignment: .topLeading)
            .offset(x: 17, y: 41)
            .accessibilityIdentifier("workbench.properties.helpBody")
        }
        .frame(width: width, height: Self.helpFooterHeight, alignment: .topLeading)
        .offset(x: 0, y: y)
    }

    // MARK: - Header icon helper

    @ViewBuilder
    private func headerIconButton(
        id: String,
        icon: MinkIconName,
        iconX: CGFloat,
        iconY: CGFloat,
        iconSize: CGFloat,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        if hoveredAction == id {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: 24, height: 24)
                .offset(x: iconX - 4, y: iconY - 4)
        }

        WorkbenchIcon(
            icon,
            x: iconX,
            y: iconY,
            width: iconSize,
            height: iconSize,
            tint: MinkPalette.sub.color
        )

        Button(action: action) {
            Color.clear
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: iconX - 4, y: iconY - 4)
        .onHover { hovering in
            if hovering {
                hoveredAction = id
            } else if hoveredAction == id {
                hoveredAction = nil
            }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
