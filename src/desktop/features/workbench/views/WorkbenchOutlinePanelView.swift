import AppKit
import MinkDesignSystem
import SwiftUI

/// Right-rail Outline panel (`#54`, `#31`). Renders the active document's
/// nested symbol hierarchy using the navigator tree row visual language.
@MainActor
public struct WorkbenchOutlinePanelView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let isWindowActive: Bool
    public let usesLiveLayout: Bool
    public let style: WorkbenchTreeRowStyle
    public let rowHeight: CGFloat
    /// Optional text scale override; nil resolves the app environment scale
    /// plus SwiftUI's dynamic type size.
    public let textScale: CGFloat?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale
    @Environment(\.workbenchFocus) private var keyboardRegion
    @State private var collapsedIDs: Set<String> = []
    @State private var isCloseHovered = false

    private static let ui16Semibold = MinkTypography.nsFont(size: 16, weight: .semibold, family: .ui)
    private static let closeButtonSize: CGFloat = 24
    private static let closeIconInset: CGFloat = 4

    public init(
        viewModel: WorkbenchViewModel,
        isWindowActive: Bool = true,
        usesLiveLayout: Bool = false,
        style: WorkbenchTreeRowStyle = .legacy,
        rowHeight: CGFloat = WorkbenchTreeRowView.referenceRowHeight,
        textScale: CGFloat? = nil
    ) {
        self.viewModel = viewModel
        self.isWindowActive = isWindowActive
        self.usesLiveLayout = usesLiveLayout
        self.style = style
        self.rowHeight = rowHeight
        self.textScale = textScale
    }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    private var isReferenceGeometry: Bool {
        !usesLiveLayout && resolvedTextScale == 1
    }

    private func headerHeight(scale: CGFloat) -> CGFloat {
        if isReferenceGeometry { return 36 }
        return usesLiveLayout
            ? MinkTypography.toolHeaderHeight(forTextScale: scale)
            : ceil(36 * scale)
    }

    private func titleFont(scale: CGFloat) -> NSFont {
        if isReferenceGeometry { return Self.ui16Semibold }
        return MinkTypography.nsFont(size: 16 * scale, weight: .semibold, family: .ui)
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let scale = resolvedTextScale
            let headerHeight = headerHeight(scale: scale)
            let document = viewModel.activeDocument
            let outline = viewModel.outline()
            let selectedID = document.flatMap { doc in
                outline.entry(onLine: doc.cursorLine)?.id
            }
            let contentHeight = max(0, height - headerHeight)
            let rowWidth = max(0, width - 16)
            let rows = outline.visibleRows(collapsedIDs: collapsedIDs)
            let emptyMessage = Self.emptyMessage(for: document, outline: outline)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: height)

                header(width: width, height: headerHeight, scale: scale)

                if let emptyMessage {
                    emptyState(message: emptyMessage)
                        .frame(width: width, height: contentHeight, alignment: .center)
                        .offset(y: headerHeight)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                WorkbenchOutlineRowView(
                                    row: row,
                                    isSelected: selectedID == row.id,
                                    isWindowActive: isWindowActive,
                                    rowWidth: rowWidth,
                                    rowHeight: rowHeight,
                                    style: style,
                                    isKeyboardFocused: isWindowActive
                                        && viewModel.focusedRegion == .inspector
                                        && selectedID == row.id,
                                    textScale: textScale,
                                    onSelect: {
                                        if let keyboardRegion {
                                            keyboardRegion.wrappedValue = .editor
                                        }
                                        viewModel.selectOutlineEntry(row.entry)
                                    },
                                    onToggleExpansion: {
                                        if collapsedIDs.contains(row.id) {
                                            collapsedIDs.remove(row.id)
                                        } else {
                                            collapsedIDs.insert(row.id)
                                        }
                                    }
                                )
                            }
                        }
                        .padding(.leading, 8)
                        .frame(width: width, alignment: .topLeading)
                    }
                    .frame(width: width, height: contentHeight, alignment: .topLeading)
                    .offset(y: headerHeight)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .onChange(of: viewModel.activeDocumentId) { _, _ in
                collapsedIDs.removeAll()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Outline")
        .accessibilityIdentifier("workbench.outline.panel")
    }

    private func header(width: CGFloat, height: CGFloat, scale: CGFloat) -> some View {
        let font = titleFont(scale: scale)
        let lineHeight = MinkTypography.lineHeight(for: font)
        let titleX: CGFloat = isReferenceGeometry ? 16 : ceil(16 * scale)
        let titleY: CGFloat = isReferenceGeometry
            ? 15
            : max(0, round((height - lineHeight) / 2))
        let buttonSize = isReferenceGeometry ? Self.closeButtonSize : ceil(Self.closeButtonSize * scale)
        let iconInset = isReferenceGeometry ? Self.closeIconInset : ceil(Self.closeIconInset * scale)
        let iconSize: CGFloat = isReferenceGeometry ? 15 : ceil(15 * scale)
        let closeIconX: CGFloat
        let closeIconY: CGFloat
        if isReferenceGeometry {
            closeIconX = width - 32
            closeIconY = 17
        } else {
            let buttonX = width - ceil(12 * scale) - buttonSize
            let buttonY = round((height - buttonSize) / 2)
            closeIconX = buttonX + round((buttonSize - iconSize) / 2)
            closeIconY = buttonY + round((buttonSize - iconSize) / 2)
        }

        return ZStack(alignment: .topLeading) {
            WorkbenchLabel(
                text: "Outline",
                x: titleX,
                y: titleY,
                font: font,
                color: MinkPalette.ink.color
            )
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("workbench.outline.title")

            if isCloseHovered {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.hoverHighlightFill.color)
                    .frame(width: buttonSize, height: buttonSize)
                    .offset(x: closeIconX - iconInset, y: closeIconY - iconInset)
            }

            WorkbenchIcon(
                .x,
                x: closeIconX,
                y: closeIconY,
                width: iconSize,
                height: iconSize,
                tint: MinkPalette.sub.color
            )

            Button {
                viewModel.toggleInspector()
            } label: {
                Color.clear
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: closeIconX - iconInset, y: closeIconY - iconInset)
            .onHover { hovering in
                isCloseHovered = hovering
            }
            .accessibilityLabel("Hide Outline")
            .help("Hide Outline")
            .accessibilityIdentifier("workbench.outline.close")
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func emptyState(message: String) -> some View {
        VStack(spacing: 8) {
            MinkIcon(
                .lucideListTree,
                size: 22,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.sub.color
            )
            Text(message)
                .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(message))
        .accessibilityIdentifier("workbench.outline.empty")
    }

    private static func emptyMessage(
        for document: WorkbenchDocument?,
        outline: DocumentOutline
    ) -> String? {
        guard let document else {
            return "Open a document to see its outline."
        }
        guard DocumentOutline.supports(document.documentLanguage) else {
            return "Outline isn’t available for \(document.documentLanguage.displayName) documents."
        }
        if outline.isEmpty {
            return "No symbols found in this document."
        }
        return nil
    }
}

/// A single 26pt (24pt live) outline row matching `WorkbenchTreeRowView`'s
/// disclosure chevron, icon, indentation, selection pill, and hover treatment.
@MainActor
struct WorkbenchOutlineRowView: View {
    let row: DocumentOutlineRow
    let isSelected: Bool
    let isWindowActive: Bool
    let rowWidth: CGFloat
    let rowHeight: CGFloat
    let style: WorkbenchTreeRowStyle
    let isKeyboardFocused: Bool
    let textScale: CGFloat?
    let onSelect: () -> Void
    let onToggleExpansion: () -> Void

    @State private var isHovered = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale

    private var entry: DocumentOutlineEntry { row.entry }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    static func accessibilityLabel(
        for row: DocumentOutlineRow,
        isSelected: Bool
    ) -> String {
        var parts = [row.entry.name, row.entry.kind.rawValue, "level \(row.depth + 1)"]
        if row.hasChildren {
            parts.append(row.isExpanded ? "expanded" : "collapsed")
        }
        if isSelected { parts.append("selected") }
        return parts.joined(separator: ", ")
    }

    private var iconName: MinkIconName {
        WorkbenchBreadcrumbBarView.iconName(for: entry.kind.breadcrumbIcon)
    }

    private var iconTint: Color {
        switch entry.kind.breadcrumbIcon {
        case .project, .folder, .fileCode:
            return MinkPalette.iconProject.color
        case .symbol:
            return MinkPalette.iconCSharp.color
        case .method, .braces:
            return WorkbenchColors.tintJson
        }
    }

    private var labelColor: Color {
        if isSelected && isWindowActive {
            return style == .checkpoint ? MinkPalette.ink.color : WorkbenchColors.sidebarSelectedText
        }
        return WorkbenchColors.sidebarText
    }

    public var body: some View {
        let scale = resolvedTextScale
        let labelFont = WorkbenchTreeRowView.labelFont(
            isBold: entry.kind.isContainer,
            textScale: scale
        )
        let labelLineHeight = scale == 1
            ? 16
            : WorkbenchTreeRowView.measuredLineHeight(for: entry.name, font: labelFont)
        let resolvedHeight = WorkbenchTreeRowView.resolvedRowHeight(
            baseHeight: rowHeight,
            lineHeight: labelLineHeight,
            textScale: scale
        )
        let depth = CGFloat(row.depth)
        let chevronX = 7 + 15 * depth
        let iconX = 23 + 15 * depth
        let textX = 46 + 15 * depth
        let verticalInset = (resolvedHeight - 16) / 2
        let chevronY = scale == 1
            ? verticalInset + 2
            : max(0, (resolvedHeight - 13) / 2)
        let labelY = max(0, (resolvedHeight - labelLineHeight) / 2)
        let labelWidth = max(0, rowWidth - 6 - textX)
        let visualState = WorkbenchTreeRowView.visualState(
            isSelected: isSelected,
            isWindowActive: isWindowActive,
            isHovered: isHovered,
            isKeyboardFocused: isKeyboardFocused
        )

        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if visualState.showsSelection {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            visualState.showsInactiveSelection
                                ? WorkbenchColors.inactiveSelectionFill
                                : (style == .checkpoint
                                    ? MinkPalette.selection.color
                                    : MinkPalette.sidebarSelectedDocument.color)
                        )
                        .frame(width: max(0, rowWidth - 2), height: resolvedHeight)
                        .offset(x: 1, y: 0)
                } else if visualState.showsHoverHighlight {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: max(0, rowWidth - 2), height: resolvedHeight)
                        .offset(x: 1, y: 0)
                }

                if visualState.showsFocusRing {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .frame(width: max(0, rowWidth - 2), height: resolvedHeight)
                        .offset(x: 1, y: 0)
                        .accessibilityHidden(true)
                }

                if row.hasChildren {
                    WorkbenchIcon(
                        row.isExpanded ? .chevronDown : .chevronRight,
                        x: chevronX,
                        y: chevronY,
                        width: 13,
                        height: 13,
                        tint: WorkbenchColors.sidebarHeaderText
                    )
                }

                WorkbenchIcon(
                    iconName,
                    x: iconX,
                    y: verticalInset,
                    width: 16,
                    height: 16,
                    tint: iconTint,
                    appliesBakedRotation: false
                )

                WorkbenchLabel(
                    text: entry.name,
                    x: textX,
                    y: labelY,
                    font: labelFont,
                    color: labelColor,
                    width: labelWidth,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
            }
            .allowsHitTesting(false)

            Color.clear
                .frame(width: rowWidth, height: resolvedHeight)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .accessibilityHidden(true)

            if row.hasChildren {
                let disclosureLabel = row.isExpanded
                    ? "Collapse \(entry.name)"
                    : "Expand \(entry.name)"
                Button(action: onToggleExpansion) {
                    Color.clear
                        .frame(width: 22, height: resolvedHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: chevronX - 5, y: 0)
                .accessibilityLabel(disclosureLabel)
                .help(disclosureLabel)
                .accessibilityIdentifier("workbench.outline.toggle.\(entry.id)")
            }
        }
        .frame(width: rowWidth, height: resolvedHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .contain)
        .help(entry.name)
        .accessibilityLabel(Self.accessibilityLabel(for: row, isSelected: isSelected))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
        .accessibilityIdentifier("workbench.outline.row.\(entry.id)")
    }
}
