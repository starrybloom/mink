import MinkDesignSystem
import SwiftUI

/// A single 26pt Solution Explorer or File Explorer row.
@MainActor
public struct WorkbenchTreeRowView: View {
    public let node: WorkspaceTreeNode
    public let mode: WorkspaceExplorerMode
    public let isSelected: Bool
    private let onSelect: () -> Void
    private let onToggleExpansion: () -> Void

    public init(
        node: WorkspaceTreeNode,
        mode: WorkspaceExplorerMode,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onToggleExpansion: @escaping () -> Void
    ) {
        self.node = node
        self.mode = mode
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onToggleExpansion = onToggleExpansion
    }

    public var body: some View {
        let geometry = RowGeometry(mode: mode, depth: node.depth)
        ZStack(alignment: .topLeading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.sidebarSelectedDocument.color)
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
                    font: WorkbenchFonts.ui12Bold,
                    color: tintColor(.csharp),
                    width: 17,
                    height: 15,
                    alignment: .center
                )
            } else {
                WorkbenchIcon(
                    iconName(for: node.iconKind),
                    x: geometry.iconX,
                    y: 5,
                    width: 16,
                    height: 16,
                    tint: tintColor(node.tint)
                )
            }

            if let badge = node.badge {
                WorkbenchLabel(
                    text: badge,
                    x: geometry.badgeX,
                    y: geometry.badgeY,
                    font: WorkbenchFonts.ui11Semibold,
                    color: tintColor(.json),
                    width: 11,
                    height: 13,
                    alignment: .center
                )
            }

            WorkbenchLabel(
                text: node.name,
                x: geometry.textX,
                y: 5,
                font: node.isBold ? WorkbenchFonts.ui13Semibold : WorkbenchFonts.ui13Regular,
                color: isSelected ? WorkbenchColors.sidebarSelectedText : WorkbenchColors.sidebarText
            )
        }
        .frame(width: 248, height: 26, alignment: .topLeading)
        .contentShape(Rectangle())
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

    private func iconName(for kind: WorkspaceTreeIconKind) -> MinkIconName {
        switch kind {
        case .solution:
            return .layers
        case .project:
            return .box
        case .dependencies:
            return .blocks
        case .folder:
            return .folder
        case .folderOpen:
            return .folderOpen
        case .folderCode:
            return .folderCode
        case .folderCog:
            return .folderCog
        case .fileCode:
            return .fileCode
        case .fileText:
            return .fileText
        case .fileCog:
            return .fileCog
        case .braces:
            return .braces
        case .gitBranch:
            return .gitBranch
        case .csharp:
            return .csharp
        case .github:
            return .github
        case .workflow:
            return .workflow
        case .flask:
            return .flaskConical
        case .sliders:
            return .slidersHorizontal
        case .scale:
            return .scale
        case .bookOpen:
            return .bookOpen
        }
    }

    private func tintColor(_ tint: WorkspaceTreeTint) -> Color {
        switch tint {
        case .solution:
            return WorkbenchColors.tintSolution
        case .solutionAccent:
            return WorkbenchColors.tintSolutionAccent
        case .project:
            return WorkbenchColors.tintProject
        case .csharp:
            return WorkbenchColors.tintCSharp
        case .json:
            return WorkbenchColors.tintJson
        case .git:
            return WorkbenchColors.tintGit
        case .config:
            return WorkbenchColors.tintConfig
        case .tests:
            return WorkbenchColors.tintTests
        case .readme:
            return WorkbenchColors.tintReadme
        }
    }

    private struct RowGeometry {
        let mode: WorkspaceExplorerMode
        let depth: Int

        var isFileView: Bool { mode == .fileView }
        var chevronX: CGFloat { isFileView ? 5 + 14 * CGFloat(depth) : 7 + 15 * CGFloat(depth) }
        var chevronY: CGFloat { isFileView ? 6.5 : 7 }
        var iconX: CGFloat { isFileView ? 21 + 14 * CGFloat(depth) : 23 + 15 * CGFloat(depth) }
        var textX: CGFloat { isFileView ? 43 + 14 * CGFloat(depth) : 46 + 15 * CGFloat(depth) }
        var csharpY: CGFloat { isFileView ? 5 : 6 }
        var badgeX: CGFloat { isFileView ? 226 : 227 }
        var badgeY: CGFloat { isFileView ? 5 : 6 }
        var selectionX: CGFloat { isFileView ? 0 : 1 }
        var selectionWidth: CGFloat { isFileView ? 248 : 246 }
    }
}
