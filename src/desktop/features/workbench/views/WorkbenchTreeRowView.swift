import MinkDesignSystem
import SwiftUI

/// Visual treatment for tree rows. Legacy keeps the Domain 03/04 teal
/// selection; checkpoint uses the Board 10–12 `mink-selection` pill with ink
/// text and muted Properties folder label.
public enum WorkbenchTreeRowStyle: Sendable, Equatable {
    case legacy
    case checkpoint
}

/// A single 26pt Solution Explorer or File Explorer row.
@MainActor
public struct WorkbenchTreeRowView: View {
    public let node: WorkspaceTreeNode
    public let mode: WorkspaceExplorerMode
    public let isSelected: Bool
    public let isWindowActive: Bool
    public let rowWidth: CGFloat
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
        self.style = style
        self.showsCSharpGlyph = showsCSharpGlyph
        self.isKeyboardFocused = isKeyboardFocused
        self.onSelect = onSelect
        self.onToggleExpansion = onToggleExpansion
    }

    public var body: some View {
        let geometry = RowGeometry(mode: mode, depth: node.depth, rowWidth: rowWidth)
        let labelMaxWidth = max(
            0,
            (node.badge != nil ? geometry.badgeX - 6 : rowWidth - 6) - geometry.textX
        )

        ZStack(alignment: .topLeading) {
            // Decorative row content must never intercept row or chevron clicks.
            ZStack(alignment: .topLeading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isWindowActive
                                ? (style == .checkpoint
                                    ? MinkPalette.selection.color
                                    : MinkPalette.sidebarSelectedDocument.color)
                                : WorkbenchColors.inactiveSelectionFill
                        )
                        .frame(width: geometry.selectionWidth, height: 26)
                        .offset(x: geometry.selectionX, y: 0)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: geometry.selectionWidth, height: 26)
                        .offset(x: geometry.selectionX, y: 0)
                }

                if isKeyboardFocused && isSelected {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .frame(width: geometry.selectionWidth, height: 26)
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
                        y: 5,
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
                    y: 5,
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
                .frame(width: rowWidth, height: 26)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .accessibilityHidden(true)

            if node.showsDisclosure {
                Button(action: onToggleExpansion) {
                    Color.clear
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: geometry.chevronX - 5, y: 0)
                .accessibilityLabel(node.isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)")
                .accessibilityIdentifier("workbench.tree.toggle.\(node.id)")
            }
        }
        .frame(width: rowWidth, height: 26, alignment: .topLeading)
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

    private struct RowGeometry {
        let mode: WorkspaceExplorerMode
        let depth: Int
        let rowWidth: CGFloat

        var isFileView: Bool { mode == .fileView }
        var chevronX: CGFloat { isFileView ? 5 + 14 * CGFloat(depth) : 7 + 15 * CGFloat(depth) }
        var chevronY: CGFloat { isFileView ? 6.5 : 7 }
        var iconX: CGFloat { isFileView ? 21 + 14 * CGFloat(depth) : 23 + 15 * CGFloat(depth) }
        var textX: CGFloat { isFileView ? 43 + 14 * CGFloat(depth) : 46 + 15 * CGFloat(depth) }
        var csharpY: CGFloat { isFileView ? 5 : 6 }
        var badgeX: CGFloat {
            let preferred = isFileView ? rowWidth - 22 : rowWidth - 21
            return max(textX + 20, preferred)
        }
        var badgeY: CGFloat { isFileView ? 5 : 6 }
        var selectionX: CGFloat { isFileView ? 0 : 1 }
        var selectionWidth: CGFloat { isFileView ? rowWidth : max(0, rowWidth - 2) }
    }
}
