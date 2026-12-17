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
    private let onSelect: () -> Void
    private let onToggleExpansion: () -> Void
    @State private var isHovered: Bool = false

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
        self.onSelect = onSelect
        self.onToggleExpansion = onToggleExpansion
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

    public var body: some View {
        let geometry = RowGeometry(
            mode: mode,
            depth: node.depth,
            rowWidth: rowWidth,
            rowHeight: rowHeight
        )
        let visualState = Self.visualState(
            isSelected: isSelected,
            isWindowActive: isWindowActive,
            isHovered: isHovered,
            isKeyboardFocused: isKeyboardFocused
        )
        let labelMaxWidth = max(
            0,
            (node.badge != nil ? geometry.badgeX - 6 : rowWidth - 6) - geometry.textX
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
                        .frame(width: geometry.selectionWidth, height: rowHeight)
                        .offset(x: geometry.selectionX, y: 0)
                } else if visualState.showsHoverHighlight {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: geometry.selectionWidth, height: rowHeight)
                        .offset(x: geometry.selectionX, y: 0)
                }

                if visualState.showsFocusRing {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .frame(width: geometry.selectionWidth, height: rowHeight)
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
                        x: geometry.iconX,
                        y: geometry.csharpY,
                        font: WorkbenchNSFonts.ui12Bold,
                        color: WorkbenchIconCatalog.tintColor(.csharp),
                        width: 17,
                        height: 15,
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
                        x: geometry.badgeX,
                        y: geometry.badgeY,
                        font: WorkbenchNSFonts.ui11Semibold,
                        color: WorkbenchIconCatalog.tintColor(.json),
                        width: 11,
                        alignment: .topLeading,
                        accessibilityHidden: true
                    )
                }

                WorkbenchLabel(
                    text: node.name,
                    x: geometry.textX,
                    y: geometry.labelY,
                    font: node.isBold ? WorkbenchNSFonts.ui13Semibold : WorkbenchNSFonts.ui13Regular,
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
                .frame(width: rowWidth, height: rowHeight)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .accessibilityHidden(true)

            if node.showsDisclosure {
                let disclosureLabel = node.isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)"
                Button(action: onToggleExpansion) {
                    Color.clear
                        .frame(width: 22, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: geometry.chevronX - 5, y: 0)
                .accessibilityLabel(disclosureLabel)
                .help(disclosureLabel)
                .accessibilityIdentifier("workbench.tree.toggle.\(node.id)")
            }
        }
        .frame(width: rowWidth, height: rowHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .contain)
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
        var text = node.name
        if node.badge != nil { text += ", modified" }
        if isSelected { text += ", selected" }
        return text
    }

    /// Internal row geometry so reference (26pt) and live (24pt) rows keep
    /// icons and labels vertically centered without overlapping neighbors.
    struct RowGeometry {
        let mode: WorkspaceExplorerMode
        let depth: Int
        let rowWidth: CGFloat
        let rowHeight: CGFloat

        init(
            mode: WorkspaceExplorerMode,
            depth: Int,
            rowWidth: CGFloat,
            rowHeight: CGFloat = WorkbenchTreeRowView.referenceRowHeight
        ) {
            self.mode = mode
            self.depth = depth
            self.rowWidth = rowWidth
            self.rowHeight = rowHeight
        }

        var isFileView: Bool { mode == .fileView }
        /// Vertical inset that centers a 16pt icon inside the row (5pt at 26,
        /// 4pt at 24).
        var verticalInset: CGFloat { (rowHeight - 16) / 2 }
        var chevronX: CGFloat { isFileView ? 5 + 14 * CGFloat(depth) : 7 + 15 * CGFloat(depth) }
        var chevronY: CGFloat { verticalInset + (isFileView ? 1.5 : 2) }
        var iconX: CGFloat { isFileView ? 21 + 14 * CGFloat(depth) : 23 + 15 * CGFloat(depth) }
        var iconY: CGFloat { verticalInset }
        var textX: CGFloat { isFileView ? 43 + 14 * CGFloat(depth) : 46 + 15 * CGFloat(depth) }
        var labelY: CGFloat { verticalInset }
        var csharpY: CGFloat { verticalInset + (isFileView ? 0 : 1) }
        var badgeX: CGFloat {
            let preferred = isFileView ? rowWidth - 22 : rowWidth - 21
            return max(textX + 20, preferred)
        }
        var badgeY: CGFloat { csharpY }
        var selectionX: CGFloat { isFileView ? 0 : 1 }
        var selectionWidth: CGFloat { isFileView ? rowWidth : max(0, rowWidth - 2) }
    }
}
