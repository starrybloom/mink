import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// Visual treatment for tree rows. Legacy keeps the Domain 03/04 teal
/// selection; checkpoint uses the Board 10–12 `mink-selection` pill with ink
/// text and muted Properties folder label.
public enum WorkbenchTreeRowStyle: Sendable, Equatable {
    case legacy
    case checkpoint
}

/// Resolved visual layers for a tree row (`#769`). Selection and keyboard
/// focus are independent: pointer hover never replaces a selected row's fill,
/// and moving keyboard focus to another region leaves selection visible without
/// a focus ring.
public struct WorkbenchTreeRowVisualState: Sendable, Equatable {
    public let showsSelection: Bool
    public let showsInactiveSelection: Bool
    public let showsHoverHighlight: Bool
    public let showsFocusRing: Bool

    public init(
        showsSelection: Bool,
        showsInactiveSelection: Bool,
        showsHoverHighlight: Bool,
        showsFocusRing: Bool
    ) {
        self.showsSelection = showsSelection
        self.showsInactiveSelection = showsInactiveSelection
        self.showsHoverHighlight = showsHoverHighlight
        self.showsFocusRing = showsFocusRing
    }
}

/// A single 26pt Solution Explorer or File Explorer row (24pt in the live
/// compact layout; reference defaults are preserved for snapshot fixtures).
@MainActor
public struct WorkbenchTreeRowView: View {
    /// Reference row height used by the Pencil workbench snapshots.
    nonisolated public static let referenceRowHeight: CGFloat = 26
    /// Live compact row height (`#767`).
    public static let liveRowHeight: CGFloat = 24

    public let node: WorkspaceTreeNode
    public let mode: WorkspaceExplorerMode
    public let isSelected: Bool
    public let isWindowActive: Bool
    public let rowWidth: CGFloat
    public let rowHeight: CGFloat
    public let style: WorkbenchTreeRowStyle
    public let showsCSharpGlyph: Bool
    public let isKeyboardFocused: Bool
    /// Optional text scale override; nil resolves the app environment scale
    /// plus SwiftUI's dynamic type size.
    public let textScale: CGFloat?
    private let onSelect: () -> Void
    private let onToggleExpansion: () -> Void
    @State private var isHovered: Bool = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.minkTextScale) private var environmentTextScale

    public init(
        node: WorkspaceTreeNode,
        mode: WorkspaceExplorerMode,
        isSelected: Bool,
        isWindowActive: Bool = true,
        rowWidth: CGFloat = 248,
        rowHeight: CGFloat = WorkbenchTreeRowView.referenceRowHeight,
        style: WorkbenchTreeRowStyle = .legacy,
        showsCSharpGlyph: Bool = true,
        isKeyboardFocused: Bool = false,
        textScale: CGFloat? = nil,
        onSelect: @escaping () -> Void,
        onToggleExpansion: @escaping () -> Void
    ) {
        self.node = node
        self.mode = mode
        self.isSelected = isSelected
        self.isWindowActive = isWindowActive
        self.rowWidth = rowWidth
        self.rowHeight = rowHeight
        self.style = style
        self.showsCSharpGlyph = showsCSharpGlyph
        self.isKeyboardFocused = isKeyboardFocused
        self.textScale = textScale
        self.onSelect = onSelect
        self.onToggleExpansion = onToggleExpansion
    }

    /// VoiceOver label for a row: name, modified state, 1-based level,
    /// expansion state for branches, and selection (`#13`).
    public static func accessibilityLabel(
        for node: WorkspaceTreeNode,
        isSelected: Bool
    ) -> String {
        var parts = [node.name]
        if let badge = node.badge { parts.append(badge == "M" ? "modified" : badge) }
        parts.append("level \(node.depth + 1)")
        if node.showsDisclosure {
            parts.append(node.isExpanded ? "expanded" : "collapsed")
        }
        if isSelected { parts.append("selected") }
        return parts.joined(separator: ", ")
    }

    /// Pointer hover never replaces selection. A focus ring is only drawn while
    /// the sidebar owns keyboard focus and the row is selected; moving focus
    /// elsewhere leaves the selected fill (active or inactive) in place.
    public static func visualState(
        isSelected: Bool,
        isWindowActive: Bool,
        isHovered: Bool,
        isKeyboardFocused: Bool
    ) -> WorkbenchTreeRowVisualState {
        WorkbenchTreeRowVisualState(
            showsSelection: isSelected,
            showsInactiveSelection: isSelected && !isWindowActive,
            showsHoverHighlight: isHovered && !isSelected,
            showsFocusRing: isSelected && isKeyboardFocused && isWindowActive
        )
    }

    private var resolvedTextScale: CGFloat {
        MinkTypography.effectiveTextScale(
            explicit: textScale,
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    /// Fallback-aware single-line height for a row label. CoreText includes
    /// cascade fonts (Arabic, emoji) so enlarged live rows never clip glyphs.
    public static func measuredLineHeight(for text: String, font: NSFont) -> CGFloat {
        let base = MinkTypography.lineHeight(for: font)
        guard !text.isEmpty else { return base }
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font])
        )
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return max(base, ceil(ascent + descent + leading))
    }

    /// Row label font for the resolved text scale. Scale 1 keeps the exact
    /// exported reference font instances so snapshots stay unchanged.
    public static func labelFont(isBold: Bool, textScale: CGFloat) -> NSFont {
        let scale = MinkTypography.clampedTextScale(textScale)
        if scale == 1 {
            return isBold ? WorkbenchNSFonts.ui13Semibold : WorkbenchNSFonts.ui13Regular
        }
        return MinkTypography.nsFont(
            size: 13,
            weight: isBold ? .semibold : .regular,
            family: .ui,
            scale: scale
        )
    }

    static func csharpFont(textScale: CGFloat) -> NSFont {
        let scale = MinkTypography.clampedTextScale(textScale)
        if scale == 1 { return WorkbenchNSFonts.ui12Bold }
        return MinkTypography.nsFont(size: 12, weight: .bold, family: .ui, scale: scale)
    }

    static func badgeFont(textScale: CGFloat) -> NSFont {
        let scale = MinkTypography.clampedTextScale(textScale)
        if scale == 1 { return WorkbenchNSFonts.ui11Semibold }
        return MinkTypography.nsFont(size: 11, weight: .semibold, family: .ui, scale: scale)
    }

    /// Natural row height for scaled text: grows from the scaled compact base
    /// to the fallback-aware line height plus scaled vertical padding.
    public static func resolvedRowHeight(
        baseHeight: CGFloat,
        lineHeight: CGFloat,
        textScale: CGFloat
    ) -> CGFloat {
        let scale = MinkTypography.clampedTextScale(textScale)
        if scale == 1 { return baseHeight }
        let scaledBase = ceil(baseHeight * scale)
        let verticalPadding = ceil(8 * scale)
        return max(scaledBase, ceil(lineHeight) + verticalPadding)
    }

    public static func resolvedRowHeight(
        baseHeight: CGFloat,
        text: String,
        isBold: Bool,
        textScale: CGFloat
    ) -> CGFloat {
        let scale = MinkTypography.clampedTextScale(textScale)
        if scale == 1 { return baseHeight }
        let font = labelFont(isBold: isBold, textScale: scale)
        return resolvedRowHeight(
            baseHeight: baseHeight,
            lineHeight: measuredLineHeight(for: text, font: font),
            textScale: scale
        )
    }

    public var body: some View {
        let scale = resolvedTextScale
        let labelFont = Self.labelFont(isBold: node.isBold, textScale: scale)
        let labelLineHeight = scale == 1 ? 16 : Self.measuredLineHeight(for: node.name, font: labelFont)
        let resolvedRowHeight = Self.resolvedRowHeight(
            baseHeight: rowHeight,
            lineHeight: labelLineHeight,
            textScale: scale
        )
        let geometry = RowGeometry(
            mode: mode,
            depth: node.depth,
            rowWidth: rowWidth,
            rowHeight: resolvedRowHeight,
            labelLineHeight: labelLineHeight,
            textScale: scale,
            reservesScaledGlyph: node.iconKind == .csharp && showsCSharpGlyph
        )
        let visualState = Self.visualState(
            isSelected: isSelected,
            isWindowActive: isWindowActive,
            isHovered: isHovered,
            isKeyboardFocused: isKeyboardFocused
        )
        let badgeWidth = (node.badge?.count ?? 0) > 1 ? ceil(78 * scale) : geometry.badgeWidth
        let badgeX = geometry.badgeX - (badgeWidth - geometry.badgeWidth)
        let labelMaxWidth = max(
            0,
            (node.badge != nil ? badgeX - 6 : rowWidth - 6) - geometry.textX
        )

        ZStack(alignment: .topLeading) {
            // Decorative row content must never intercept row or chevron clicks.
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
                        .frame(width: geometry.selectionWidth, height: geometry.selectionHeight)
                        .offset(x: geometry.selectionX, y: 0)
                } else if visualState.showsHoverHighlight {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: geometry.selectionWidth, height: geometry.selectionHeight)
                        .offset(x: geometry.selectionX, y: 0)
                }

                if visualState.showsFocusRing {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .frame(width: geometry.selectionWidth, height: geometry.focusRingHeight)
                        .offset(x: geometry.selectionX, y: 0)
                        .accessibilityHidden(true)
                }

                if node.showsDisclosure {
                    WorkbenchIcon(
                        node.isExpanded ? .chevronDown : .chevronRight,
                        x: geometry.chevronX,
                        y: geometry.chevronY,
                        width: 13,
                        height: 13,
                        tint: WorkbenchColors.sidebarHeaderText
                    )
                }

                if node.iconKind == .csharp && showsCSharpGlyph {
                    WorkbenchLabel(
                        text: "C#",
                        x: geometry.csharpX,
                        y: geometry.csharpY,
                        font: Self.csharpFont(textScale: scale),
                        color: WorkbenchIconCatalog.tintColor(.csharp),
                        width: geometry.csharpWidth,
                        height: geometry.csharpHeight,
                        alignment: .center,
                        accessibilityHidden: true
                    )
                } else if node.iconKind != .csharp {
                    WorkbenchIcon(
                        WorkbenchIconCatalog.iconName(for: node.iconKind),
                        x: geometry.iconX,
                        y: geometry.iconY,
                        width: 16,
                        height: 16,
                        tint: WorkbenchIconCatalog.tintColor(node.tint)
                    )
                }

                if let badge = node.badge {
                    WorkbenchLabel(
                        text: badge,
                        x: badgeX,
                        y: geometry.badgeY,
                        font: Self.badgeFont(textScale: scale),
                        color: WorkbenchIconCatalog.tintColor(.json),
                        width: badgeWidth,
                        alignment: .topLeading,
                        accessibilityHidden: true
                    )
                }

                WorkbenchLabel(
                    text: node.name,
                    x: geometry.textX,
                    y: geometry.labelY,
                    font: labelFont,
                    color: rowTextColor,
                    width: labelMaxWidth,
                    alignment: .leading,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
            }
            .allowsHitTesting(false)

            // Full-row selection target. The disclosure button below is a
            // sibling above this layer, so chevron clicks never also select.
            Color.clear
                .frame(width: rowWidth, height: resolvedRowHeight)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .accessibilityHidden(true)

            if node.showsDisclosure {
                let disclosureLabel = node.isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)"
                Button(action: onToggleExpansion) {
                    Color.clear
                        .frame(width: 22, height: resolvedRowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: geometry.chevronX - 5, y: 0)
                .accessibilityLabel(disclosureLabel)
                .help(disclosureLabel)
                .accessibilityIdentifier("workbench.tree.toggle.\(node.id)")
            }
        }
        .frame(width: rowWidth, height: resolvedRowHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .contain)
        .help(node.name)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
        .accessibilityIdentifier("workbench.tree.node.\(node.id)")
    }

    private var rowTextColor: Color {
        if isSelected && isWindowActive {
            return style == .checkpoint ? MinkPalette.ink.color : WorkbenchColors.sidebarSelectedText
        }
        if style == .checkpoint && node.name == "Properties" {
            return WorkbenchColors.propertiesIdleText
        }
        return WorkbenchColors.sidebarText
    }

    private var accessibilityText: String {
        Self.accessibilityLabel(for: node, isSelected: isSelected)
    }

    /// Internal row geometry so reference (26pt) and live (24pt) rows keep
    /// icons and labels vertically centered without overlapping neighbors.
    struct RowGeometry {
        let mode: WorkspaceExplorerMode
        let depth: Int
        let rowWidth: CGFloat
        let rowHeight: CGFloat
        let labelLineHeight: CGFloat
        let textScale: CGFloat
        let reservesScaledGlyph: Bool

        init(
            mode: WorkspaceExplorerMode,
            depth: Int,
            rowWidth: CGFloat,
            rowHeight: CGFloat = WorkbenchTreeRowView.referenceRowHeight,
            labelLineHeight: CGFloat = 16,
            textScale: CGFloat = 1,
            reservesScaledGlyph: Bool = false
        ) {
            self.mode = mode
            self.depth = depth
            self.rowWidth = rowWidth
            self.rowHeight = rowHeight
            self.labelLineHeight = max(1, labelLineHeight)
            self.textScale = MinkTypography.clampedTextScale(textScale)
            self.reservesScaledGlyph = reservesScaledGlyph
        }

        var isFileView: Bool { mode == .fileView }
        /// Vertical inset that centers a 16pt icon inside the row (5pt at 26,
        /// 4pt at 24).
        var verticalInset: CGFloat { (rowHeight - 16) / 2 }
        var chevronX: CGFloat { isFileView ? 5 + 14 * CGFloat(depth) : 7 + 15 * CGFloat(depth) }
        var chevronY: CGFloat {
            if textScale == 1 { return verticalInset + (isFileView ? 1.5 : 2) }
            return max(0, (rowHeight - 13) / 2)
        }
        var iconX: CGFloat { isFileView ? 21 + 14 * CGFloat(depth) : 23 + 15 * CGFloat(depth) }
        var iconY: CGFloat { verticalInset }
        var textX: CGFloat {
            let base = isFileView ? 43 + 14 * CGFloat(depth) : 46 + 15 * CGFloat(depth)
            guard reservesScaledGlyph, textScale != 1 else { return base }
            return base + max(0, csharpWidth - 17)
        }
        var labelY: CGFloat { max(0, (rowHeight - labelLineHeight) / 2) }
        var csharpX: CGFloat { iconX }
        var csharpWidth: CGFloat { textScale == 1 ? 17 : ceil(17 * textScale) }
        var csharpHeight: CGFloat { textScale == 1 ? 15 : ceil(15 * textScale) }
        var csharpY: CGFloat {
            if textScale == 1 { return verticalInset + (isFileView ? 0 : 1) }
            return max(0, (rowHeight - csharpHeight) / 2)
        }
        var badgeWidth: CGFloat { textScale == 1 ? 11 : ceil(11 * textScale) }
        var badgeX: CGFloat {
            let preferred = rowWidth - ceil((isFileView ? 22 : 21) * textScale)
            return max(textX + ceil(20 * textScale), preferred)
        }
        var badgeY: CGFloat {
            if textScale == 1 { return csharpY }
            return max(0, (rowHeight - ceil(15 * textScale)) / 2)
        }
        var selectionX: CGFloat { isFileView ? 0 : 1 }
        var selectionWidth: CGFloat { isFileView ? rowWidth : max(0, rowWidth - 2) }
        var selectionHeight: CGFloat { rowHeight }
        var focusRingHeight: CGFloat { rowHeight }
    }
}
