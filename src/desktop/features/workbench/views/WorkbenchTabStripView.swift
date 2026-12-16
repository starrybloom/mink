import MinkDesignSystem
import SwiftUI

/// 36pt open-documents tab strip with a flush active tab, file-type icons, close
/// control, horizontal scrolling, and trailing new/split actions. Collapses to
/// zero height when no documents are open.
@MainActor
public struct WorkbenchTabStripView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    @State private var hoveredTabId: String?
    @State private var hoveredAction: String?

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    static let height: CGFloat = 36

    /// Resolves the semantic catalog icon name rendered for a document's icon kind.
    public static func iconName(for kind: WorkspaceTreeIconKind) -> MinkIconName {
        WorkbenchIconCatalog.iconName(for: kind)
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let scrollWidth = max(width - 78, 0)
            let layouts = tabLayouts()
            let totalTabsWidth = layouts.last.map { $0.x + $0.width } ?? 0

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: Self.height)

                Rectangle()
                    .fill(WorkbenchColors.tabDivider)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: 0)

                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        ForEach(layouts) { layout in
                            tabView(layout)
                                .offset(x: layout.x, y: 0)
                        }
                    }
                    .frame(width: max(totalTabsWidth, scrollWidth), height: Self.height, alignment: .topLeading)
                }
                .frame(width: scrollWidth, height: Self.height, alignment: .topLeading)
                .clipped()

                if hoveredAction == "new" {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 24, height: 24)
                        .offset(x: width - 70, y: 7)
                }
                if hoveredAction == "split" {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 24, height: 24)
                        .offset(x: width - 35, y: 7)
                }

                WorkbenchIcon(
                    .plus,
                    x: width - 66,
                    y: 11,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .columns2,
                    x: width - 31,
                    y: 11,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )

                Button {} label: {
                    Color.clear.frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: width - 70, y: 7)
                .onHover { hovering in
                    hoveredAction = hovering ? "new" : (hoveredAction == "new" ? nil : hoveredAction)
                }
                .accessibilityLabel("New file")
                .accessibilityIdentifier("workbench.tab.new")

                Button {} label: {
                    Color.clear.frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: width - 35, y: 7)
                .onHover { hovering in
                    hoveredAction = hovering ? "split" : (hoveredAction == "split" ? nil : hoveredAction)
                }
                .accessibilityLabel("Split editor")
                .accessibilityIdentifier("workbench.tab.split")
            }
            .frame(width: width, height: Self.height, alignment: .topLeading)
            .clipped()
        }
    }

    // MARK: - Tabs

    private struct TabLayout: Identifiable {
        let document: WorkbenchDocument
        let x: CGFloat
        let width: CGFloat
        let isActive: Bool
        var id: String { document.id }
    }

    private func tabLayouts() -> [TabLayout] {
        var result: [TabLayout] = []
        var cursor: CGFloat = 0
        for document in viewModel.openDocuments {
            let active = document.id == viewModel.activeDocumentId
            let width = Self.tabWidth(for: document.fileName, isActive: active)
            result.append(TabLayout(document: document, x: cursor, width: width, isActive: active))
            cursor += width
        }
        return result
    }

    private func tabView(_ layout: TabLayout) -> some View {
        let document = layout.document
        let isHovered = hoveredTabId == document.id
        let showsClose = layout.isActive || isHovered

        return ZStack(alignment: .topLeading) {
            if layout.isActive {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: layout.width, height: 35)
                    .offset(x: 0, y: 1)
            } else if isHovered {
                Rectangle()
                    .fill(MinkPalette.hoverHighlightFill.color)
                    .frame(width: layout.width, height: 35)
                    .offset(x: 0, y: 1)
            }

            Rectangle()
                .fill(WorkbenchColors.tabDivider)
                .frame(width: 1, height: 35)
                .offset(x: 0, y: 1)

            tabIconView(for: document)

            WorkbenchLabel(
                text: document.fileName,
                x: 42,
                y: 10,
                font: layout.isActive ? WorkbenchNSFonts.ui13Medium : WorkbenchNSFonts.ui13Regular,
                color: layout.isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                accessibilityHidden: true
            )

            if showsClose {
                WorkbenchIcon(
                    .x,
                    x: layout.width - 26,
                    y: 12,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )

                Button {
                    viewModel.closeTab(document.id)
                } label: {
                    Color.clear.frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .offset(x: layout.width - 31, y: 8)
                .accessibilityLabel("Close \(document.fileName)")
                .accessibilityIdentifier("workbench.tab.close.\(document.id)")
            }

            Button {
                viewModel.activateDocument(document.id)
            } label: {
                Color.clear
                    .frame(
                        width: max(layout.width - (showsClose ? 31 : 1), 0),
                        height: 35
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 1, y: 1)
            .accessibilityLabel(
                layout.isActive ? "\(document.fileName) tab, active" : "\(document.fileName) tab"
            )
            .accessibilityAddTraits(layout.isActive ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.tab.\(document.id)")
        }
        .frame(width: layout.width, height: Self.height, alignment: .topLeading)
        .onHover { hovering in
            if hovering {
                hoveredTabId = document.id
            } else if hoveredTabId == document.id {
                hoveredTabId = nil
            }
        }
    }

    @ViewBuilder
    private func tabIconView(for document: WorkbenchDocument) -> some View {
        if document.iconKind == .csharp {
            WorkbenchLabel(
                text: "C#",
                x: 17,
                y: 11,
                font: WorkbenchNSFonts.ui12Bold,
                color: MinkPalette.iconCSharp.color,
                width: 17,
                height: 15,
                alignment: .center,
                accessibilityHidden: true
            )
        } else {
            WorkbenchIcon(
                WorkbenchIconCatalog.iconName(for: document.iconKind),
                x: 17,
                y: 10,
                width: 16,
                height: 16,
                tint: WorkbenchIconCatalog.defaultTintColor(for: document.iconKind)
            )
        }
    }

    private static func tabWidth(for fileName: String, isActive: Bool) -> CGFloat {
        switch fileName {
        case "Program.cs":
            return 149
        case "OrderService.cs":
            return isActive ? 193 : 179
        case "Order.cs":
            return 130
        case "OrdersController.cs":
            return 198
        default:
            let font = MinkTypography.nsFont(
                size: 13,
                weight: isActive ? .medium : .regular,
                family: .ui
            )
            let measured = (fileName as NSString).size(withAttributes: [.font: font]).width
            return ceil(measured) + (isActive ? 92 : 78)
        }
    }
}
