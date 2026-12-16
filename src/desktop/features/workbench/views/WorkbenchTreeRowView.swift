import MinkDesignSystem
import SwiftUI

/// A single 26pt Solution Explorer or File Explorer row.
@MainActor
public struct WorkbenchTreeRowView: View {
    public let node: WorkspaceTreeNode
    public let mode: WorkspaceExplorerMode
    public let isSelected: Bool
    public let isWindowActive: Bool
    public let rowWidth: CGFloat
    private let onSelect: () -> Void
    private let onToggleExpansion: () -> Void
    @State private var isHovered: Bool = false

    public init(
        node: WorkspaceTreeNode,
        mode: WorkspaceExplorerMode,
        isSelected: Bool,
        isWindowActive: Bool = true,
        rowWidth: CGFloat = 248,
        onSelect: @escaping () -> Void,
        onToggleExpansion: @escaping () -> Void
    ) {
        self.node = node
        self.mode = mode
        self.isSelected = isSelected
        self.isWindowActive = isWindowActive
        self.rowWidth = rowWidth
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
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isWindowActive ? MinkPalette.sidebarSelectedDocument.color : WorkbenchColors.inactiveSelectionFill)
                    .frame(width: geometry.selectionWidth, height: 26)
                    .offset(x: geometry.selectionX, y: 0)
            } else if isHovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.hoverHighlightFill.color)
                    .frame(width: geometry.selectionWidth, height: 26)
                    .offset(x: geometry.selectionX, y: 0)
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

            if node.iconKind == .csharp {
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
            } else {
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
                color: (isSelected && isWindowActive) ? WorkbenchColors.sidebarSelectedText : WorkbenchColors.sidebarText,
                width: labelMaxWidth,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )
        }
        .frame(width: rowWidth, height: 26, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(perform: onSelect)
        .overlay(alignment: .topLeading) {
            if node.showsDisclosure {
                Button(action: onToggleExpansion) {
                    Color.clear
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: geometry.chevronX - 5, y: 1)
                .accessibilityLabel(node.isExpanded ? "Collapse \(node.name)" : "Expand \(node.name)")
                .accessibilityIdentifier("workbench.tree.toggle.\(node.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("workbench.tree.node.\(node.id)")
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
