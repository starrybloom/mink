import MinkDesignSystem
import SwiftUI

/// The complete Workbench shell: left rail, navigator sidebar, unified
/// toolbar, tab strip, breadcrumbs, editor, bottom console, status strip, and
/// right inspector rail.
@MainActor
public struct WorkbenchView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let showsWindowChrome: Bool

    public init(viewModel: WorkbenchViewModel, showsWindowChrome: Bool = true) {
        self.viewModel = viewModel
        self.showsWindowChrome = showsWindowChrome
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let sidebarWidth = viewModel.isSidebarVisible ? viewModel.sidebarWidth : 0
            let centralX: CGFloat = MinkMetrics.toolRailWidth + sidebarWidth
            let rightRailX = width - MinkMetrics.toolRailWidth
            let centralWidth = max(0, rightRailX - centralX)
            let toolbarWidth = max(0, width - centralX)
            let toolbarHeight = MinkMetrics.toolbarHeight
            let statusHeight = MinkMetrics.statusStripHeight
            let contentBottom = height - statusHeight
            let railHeight = max(0, height - toolbarHeight)
            let tabHeight: CGFloat = 36
            let breadcrumbHeight: CGFloat = 31
            let editorTop = toolbarHeight + tabHeight + breadcrumbHeight
            let availableEditorAndPanelHeight = max(0, contentBottom - editorTop)
            let effectivePanelHeight = viewModel.clampedBottomPanelHeight(
                forAvailableHeight: availableEditorAndPanelHeight
            )
            let editorHeight = max(0, availableEditorAndPanelHeight - effectivePanelHeight)
            let toolbarLeadingSafeInset: CGFloat = (!showsWindowChrome && !viewModel.isSidebarVisible) ? 40 : 0

            let shell = ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                if viewModel.isSidebarVisible {
                    WorkbenchNavigatorSidebarView(viewModel: viewModel)
                        .frame(width: sidebarWidth, height: height)
                        .offset(x: MinkMetrics.toolRailWidth, y: 0)
                }

                WorkbenchLeftToolRailView(viewModel: viewModel)
                    .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                    .offset(x: 0, y: toolbarHeight)

                WorkbenchRightToolRailView(viewModel: viewModel)
                    .frame(width: MinkMetrics.toolRailWidth, height: railHeight)
                    .offset(x: rightRailX, y: toolbarHeight)

                WorkbenchToolbarView(
                    viewModel: viewModel,
                    leadingSafeInset: toolbarLeadingSafeInset
                )
                .frame(width: toolbarWidth, height: toolbarHeight)
                .offset(x: centralX, y: 0)

                if viewModel.hasOpenDocuments {
                    WorkbenchTabStripView(viewModel: viewModel)
                        .frame(width: centralWidth, height: tabHeight)
                        .offset(x: centralX, y: toolbarHeight)

                    if let document = viewModel.activeDocument {
                        WorkbenchBreadcrumbBarView(document: document)
                            .frame(width: centralWidth, height: breadcrumbHeight)
                            .offset(x: centralX, y: toolbarHeight + tabHeight)

                        WorkbenchCodeEditorView(document: document)
                            .frame(width: centralWidth, height: editorHeight)
                            .offset(x: centralX, y: editorTop)
                    } else {
                        WorkbenchEmptyEditorView()
                            .frame(
                                width: centralWidth,
                                height: availableEditorAndPanelHeight
                            )
                            .offset(x: centralX, y: editorTop)
                    }

                    if viewModel.bottomPanelVisible && effectivePanelHeight > 0 {
                        WorkbenchBottomPanelView(
                            viewModel: viewModel,
                            availableHeight: availableEditorAndPanelHeight
                        )
                        .frame(width: centralWidth, height: effectivePanelHeight)
                        .offset(x: centralX, y: editorTop + editorHeight)
                    }
                } else {
                    WorkbenchEmptyEditorView()
                        .frame(width: centralWidth, height: max(0, contentBottom - toolbarHeight))
                        .offset(x: centralX, y: toolbarHeight)
                }

                WorkbenchStatusStripView(viewModel: viewModel)
                    .frame(width: centralWidth, height: statusHeight)
                    .offset(x: centralX, y: contentBottom)
            }
            .frame(width: width, height: height, alignment: .topLeading)

            if showsWindowChrome {
                shell
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(WorkbenchColors.rootBorder, lineWidth: 1)
                    )
            } else {
                shell
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
