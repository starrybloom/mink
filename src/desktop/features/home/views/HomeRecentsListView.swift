import MinkDesignSystem
import SwiftUI

/// Right-hand pane listing pinned and recently opened workspaces, the search
/// field, type selector, empty state, and footer.
@MainActor
public struct HomeRecentsListView: View {
    private enum HoverControl {
        case more
        case typeSelector
        case openSelected
        case showInFinder
        case clearFilter
    }

    private let viewModel: HomeViewModel
    @FocusState private var isSearchFocused: Bool
    @State private var hoveredControl: HoverControl?

    public init(viewModel: HomeViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let pinned = viewModel.pinnedWorkspaces
        let recently = viewModel.recentlyOpenedWorkspaces

        GeometryReader { proxy in
            let paneWidth = max(proxy.size.width, 512)
            let paneHeight = max(proxy.size.height, 540)
            let footerDividerY = paneHeight - 53
            let layout = HomeListLayout.make(
                pinned: pinned,
                recently: recently,
                footerDividerY: footerDividerY
            )

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.homeWindowBackground.color)
                    .frame(width: paneWidth, height: paneHeight)

                Rectangle()
                    .fill(MinkPalette.homePaneDivider.color)
                    .homePlaced(x: 0, y: 0, width: 1, height: paneHeight)

                titleView(paneWidth: paneWidth)

                if viewModel.recents.isEmpty {
                    HomeEmptyRecentsView()
                        .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
                } else {
                    searchFocusShortcut
                    moreButton(paneWidth: paneWidth)
                    searchField(paneWidth: paneWidth)
                    typeSelectorButton(paneWidth: paneWidth)

                    if viewModel.filteredWorkspaces.isEmpty {
                        noMatchingProjectsView(paneWidth: paneWidth, paneHeight: paneHeight)
                    } else {
                        scrollableList(
                            layout: layout,
                            paneWidth: paneWidth,
                            paneHeight: paneHeight
                        )

                        if layout.showsFooter {
                            footer(paneWidth: paneWidth, paneHeight: paneHeight)
                        }
                    }

                    if viewModel.isTypeSelectorOpen {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: paneWidth, height: paneHeight)
                            .onTapGesture {
                                viewModel.dismissTypeSelector()
                            }
                            .accessibilityHidden(true)
                            .zIndex(9)

                        HomeTypeSelectorPopover(
                            selectedFilter: viewModel.typeFilter,
                            highlightedFilter: viewModel.highlightedTypeFilter,
                            onSelect: { viewModel.selectTypeFilter($0) }
                        )
                        .homePlaced(x: paneWidth - 206, y: 94, width: 183, height: 102)
                        .zIndex(10)
                    }
                }
            }
            .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
        }
    }

    // MARK: - Header and controls

    private var searchFocusShortcut: some View {
        Button {
            isSearchFocused = true
        } label: {
            EmptyView()
        }
        .keyboardShortcut("f", modifiers: .command)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func titleView(paneWidth: CGFloat) -> some View {
        MinkCrispText(
            "Projects and Solutions",
            style: .homeTitle,
            color: MinkPalette.homeTextPrimary.color
        )
        .homePlaced(
            x: 24,
            y: 20,
            width: max(paneWidth - 88, 220),
            height: 24,
            alignment: .leading
        )
    }

    private func moreButton(paneWidth: CGFloat) -> some View {
        let isHovered = hoveredControl == .more
        return ZStack {
            MinkIcon(.ellipsis, size: 19)
                .foregroundStyle(
                    isHovered
                        ? MinkPalette.homeTextPrimary.color
                        : MinkPalette.homeTextSecondary.color
                )
                .frame(width: 19, height: 19)
                .allowsHitTesting(false)

            Menu {
                Button("Open Project or Solution…") {
                    viewModel.perform(.openProjectOrSolution)
                }
                Button("Open Folder…") {
                    viewModel.perform(.openFolder)
                }
                Divider()
                Button("Reset Filters") {
                    viewModel.resetFilters()
                }
                .disabled(!viewModel.hasActiveFilters)
                if viewModel.hasMissingWorkspaces {
                    Divider()
                    Button("Remove Missing Items", role: .destructive) {
                        viewModel.removeMissingWorkspaces()
                    }
                }
            } label: {
                Color.clear
                    .frame(width: 19, height: 19)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .opacity(0.01)
            .frame(width: 19, height: 19)
            .accessibilityLabel(Text("More options"))
            .accessibilityIdentifier("home.moreMenu")
        }
        .frame(width: 19, height: 19)
        .onHover { hovering in
            hoveredControl = hovering ? .more : (hoveredControl == .more ? nil : hoveredControl)
        }
        .homePlaced(x: paneWidth - 44, y: 26, width: 19, height: 19)
    }

    private func searchField(paneWidth: CGFloat) -> some View {
        let fieldWidth = max(paneWidth - 193, 180)
        return HomeSearchField(
            query: Binding(
                get: { viewModel.searchQuery },
                set: { viewModel.searchQuery = $0 }
            ),
            width: fieldWidth,
            isFocused: $isSearchFocused
        )
        .homePlaced(x: 23, y: 60, width: fieldWidth, height: 30)
    }

    private func typeSelectorButton(paneWidth: CGFloat) -> some View {
        let isHovered = hoveredControl == .typeSelector
        return Button {
            viewModel.toggleTypeSelector()
        } label: {
            ZStack(alignment: .topLeading) {
                Color.clear

                MinkIcon(.listFilter, size: 15)
                    .foregroundStyle(MinkPalette.homeTextSubtle.color)
                    .homePlaced(x: 10, y: 8, width: 15, height: 15)

                MinkCrispText(
                    viewModel.typeFilter.title,
                    style: .control,
                    color: MinkPalette.homeTextPrimary.color,
                    truncationMode: .tail,
                    accessibilityHidden: true
                )
                .homePlaced(x: 34, y: 7, width: 72, height: 16, alignment: .leading)

                MinkIcon(.chevronsUpDown, size: 14)
                    .foregroundStyle(MinkPalette.homeTextSubtle.color)
                    .homePlaced(x: 114, y: 8, width: 14, height: 14)
            }
            .frame(width: 138, height: 30, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(MinkPalette.homeTypeSelectorFill.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(MinkPalette.homeTypeSelectorBorder.color, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 7, isPrimary: false, isHovered: isHovered))
        .onHover { hovering in
            hoveredControl = hovering ? .typeSelector : (hoveredControl == .typeSelector ? nil : hoveredControl)
        }
        .accessibilityLabel(Text("Filter by type, \(viewModel.typeFilter.title)"))
        .accessibilityIdentifier("home.typeSelector")
        .homePlaced(x: paneWidth - 161, y: 60, width: 138, height: 30)
    }

    // MARK: - List sections

    private func scrollableList(
        layout: HomeListLayout,
        paneWidth: CGFloat,
        paneHeight: CGFloat
    ) -> some View {
        let listTop: CGFloat = 104
        let viewportBottom = layout.showsFooter ? (paneHeight - 53) : (paneHeight - 30)
        let viewportHeight = max(viewportBottom - listTop, 0)
        let contentHeight = max(layout.contentBottom - listTop + 12, viewportHeight)
        let rowWidth = max(paneWidth - 28, 320)

        return ScrollView(.vertical) {
            ZStack(alignment: .topLeading) {
                if let y = layout.pinnedHeaderY {
                    MinkCrispText(
                        "Pinned",
                        style: .sectionHeader,
                        color: MinkPalette.homeTextSecondary.color
                    )
                    .homePlaced(x: 24, y: y - listTop, width: 120, height: 15, alignment: .leading)
                }

                if let y = layout.recentHeaderY {
                    MinkCrispText(
                        "Recently Opened",
                        style: .sectionHeader,
                        color: MinkPalette.homeTextSecondary.color
                    )
                    .homePlaced(x: 24, y: y - listTop, width: 160, height: 15, alignment: .leading)
                }

                ForEach(layout.slots) { slot in
                    if slot.workspace.isMissing {
                        HomeMissingWorkspaceCardView(
                            workspace: slot.workspace,
                            onRemove: { viewModel.removeWorkspace(id: slot.workspace.id) },
                            onRetry: { viewModel.retryWorkspace(id: slot.workspace.id) },
                            onLocate: { viewModel.requestLocateWorkspace(for: slot.workspace.id) }
                        )
                        .homePlaced(x: slot.x, y: slot.y - listTop, width: rowWidth, height: slot.height)
                    } else {
                        HomeRecentRowView(
                            workspace: slot.workspace,
                            isSelected: viewModel.selectedWorkspaceID == slot.workspace.id,
                            isHighlighted: viewModel.highlightedWorkspaceID == slot.workspace.id,
                            onOpen: { viewModel.openWorkspace(id: slot.workspace.id) },
                            onTogglePin: { viewModel.togglePin(for: slot.workspace.id) },
                            onShowInFinder: { viewModel.showInFinder(for: slot.workspace.id) },
                            onRemove: { viewModel.removeWorkspace(id: slot.workspace.id) }
                        )
                        .homePlaced(x: slot.x, y: slot.y - listTop, width: rowWidth, height: 49)
                    }
                }
            }
            .frame(width: paneWidth, height: contentHeight, alignment: .topLeading)
        }
        .scrollIndicators(.never)
        .homePlaced(x: 0, y: listTop, width: paneWidth, height: viewportHeight)
    }

    private func noMatchingProjectsView(paneWidth: CGFloat, paneHeight: CGFloat) -> some View {
        let contentTop: CGFloat = 104
        let availableHeight = max(paneHeight - contentTop, 200)
        let centerY = contentTop + floor((availableHeight - 134) / 2)
        let textWidth = min(max(paneWidth - 52, 240), 420)
        let textX = floor((paneWidth - textWidth) / 2)
        let isHovered = hoveredControl == .clearFilter

        return ZStack(alignment: .topLeading) {
            MinkIcon(.search, size: 32)
                .foregroundStyle(HomeColors.emptyFolderIcon.color)
                .homePlaced(x: floor((paneWidth - 32) / 2), y: centerY, width: 32, height: 32)

            MinkCrispText(
                "No matching projects",
                style: .emptyTitle,
                color: MinkPalette.homeEmptyTitle.color,
                horizontalAlignment: .center
            )
            .homePlaced(
                x: textX,
                y: centerY + 44,
                width: textWidth,
                height: 24,
                alignment: .center
            )

            MinkCrispText(
                "Try a different search query or type filter.",
                style: .body,
                color: MinkPalette.homeTextDescription.color,
                horizontalAlignment: .center
            )
            .homePlaced(
                x: textX,
                y: centerY + 74,
                width: textWidth,
                height: 18,
                alignment: .center
            )

            Button {
                viewModel.resetFilters()
            } label: {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(MinkPalette.homeTypeSelectorFill.color)
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(MinkPalette.homeTypeSelectorBorder.color, lineWidth: 1)
                    MinkCrispText(
                        "Clear Filter",
                        style: .label,
                        color: MinkPalette.homeTextPrimary.color,
                        horizontalAlignment: .center,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 0, y: 7, width: 108, height: 15, alignment: .center)
                }
                .frame(width: 108, height: 30, alignment: .topLeading)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isHovered))
            .onHover { hovering in
                hoveredControl = hovering ? .clearFilter : (hoveredControl == .clearFilter ? nil : hoveredControl)
            }
            .accessibilityLabel(Text("Clear Filter"))
            .accessibilityIdentifier("home.clearFilter")
            .homePlaced(x: floor((paneWidth - 108) / 2), y: centerY + 104, width: 108, height: 30)
        }
        .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.noMatchingProjects")
    }

    // MARK: - Footer

    private func footer(paneWidth: CGFloat, paneHeight: CGFloat) -> some View {
        let dividerY = paneHeight - 53
        let buttonsY = paneHeight - 44
        let isOpenHovered = hoveredControl == .openSelected
        let isFinderHovered = hoveredControl == .showInFinder
        let openTextColor = isOpenHovered
            ? MinkPalette.homeTextPrimary.color
            : MinkPalette.homeTextSecondary.color
        let finderTextColor = isFinderHovered
            ? MinkPalette.homeTextPrimary.color
            : MinkPalette.homeTextSecondary.color

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.homeFooterDivider.color)
                .homePlaced(x: 23, y: dividerY, width: max(paneWidth - 46, 200), height: 1)

            Button {
                viewModel.openSelectedWorkspace()
            } label: {
                ZStack(alignment: .topLeading) {
                    Color.clear

                    MinkIcon(.cornerDownLeft, size: 14)
                        .foregroundStyle(openTextColor)
                        .homePlaced(x: 8, y: 10, width: 14, height: 14)

                    MinkCrispText(
                        "Open selected",
                        style: .meta,
                        color: openTextColor,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 30, y: 8, width: 100, height: 15, alignment: .leading)
                }
                .frame(width: 150, height: 32, alignment: .topLeading)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isOpenHovered))
            .onHover { hovering in
                hoveredControl = hovering ? .openSelected : (hoveredControl == .openSelected ? nil : hoveredControl)
            }
            .accessibilityLabel(Text("Open selected"))
            .accessibilityIdentifier("home.openSelected")
            .homePlaced(x: 16, y: buttonsY, width: 150, height: 32)

            Button {
                viewModel.showSelectedInFinder()
            } label: {
                ZStack(alignment: .topLeading) {
                    Color.clear

                    MinkCrispText(
                        "Show in Finder",
                        style: .meta,
                        color: finderTextColor,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 8, y: 8, width: 90, height: 15, alignment: .leading)

                    MinkIcon(.chevronRight, size: 16)
                        .foregroundStyle(finderTextColor)
                        .homePlaced(x: 105, y: 8, width: 16, height: 16)
                }
                .frame(width: 124, height: 32, alignment: .topLeading)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isFinderHovered))
            .onHover { hovering in
                hoveredControl = hovering ? .showInFinder : (hoveredControl == .showInFinder ? nil : hoveredControl)
            }
            .accessibilityLabel(Text("Show in Finder"))
            .accessibilityIdentifier("home.showInFinder")
            .homePlaced(x: paneWidth - 147, y: buttonsY, width: 124, height: 32)
        }
        .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
    }
}

// MARK: - List layout

private struct HomeRowSlot: Identifiable {
    let workspace: RecentWorkspace
    let x: CGFloat
    let y: CGFloat
    let height: CGFloat

    var id: UUID { workspace.id }
}

private struct HomeListLayout {
    let pinnedHeaderY: CGFloat?
    let recentHeaderY: CGFloat?
    let slots: [HomeRowSlot]
    let contentBottom: CGFloat
    let footerDividerY: CGFloat

    var showsFooter: Bool {
        !slots.isEmpty && contentBottom <= footerDividerY
    }

    static func make(
        pinned: [RecentWorkspace],
        recently: [RecentWorkspace],
        footerDividerY: CGFloat
    ) -> HomeListLayout {
        var cursor: CGFloat = 110
        var slots: [HomeRowSlot] = []
        var pinnedHeaderY: CGFloat?
        var recentHeaderY: CGFloat?

        func appendSection(_ items: [RecentWorkspace], headerY: inout CGFloat?) {
            guard !items.isEmpty else { return }
            headerY = cursor
            cursor += 15 + 7
            for (index, workspace) in items.enumerated() {
                let height: CGFloat = workspace.isMissing ? 132 : 49
                slots.append(HomeRowSlot(workspace: workspace, x: 14, y: cursor, height: height))
                cursor += height
                if workspace.isMissing {
                    cursor += 5
                }
                if index < items.count - 1 {
                    cursor += 2
                }
            }
        }

        appendSection(pinned, headerY: &pinnedHeaderY)
        if pinnedHeaderY != nil && !recently.isEmpty {
            cursor += 15
        }
        appendSection(recently, headerY: &recentHeaderY)

        let contentBottom = slots.map { $0.y + $0.height }.max() ?? 110
        return HomeListLayout(
            pinnedHeaderY: pinnedHeaderY,
            recentHeaderY: recentHeaderY,
            slots: slots,
            contentBottom: contentBottom,
            footerDividerY: footerDividerY
        )
    }
}

// MARK: - Search field

private struct HomeSearchField: View {
    @Binding var query: String
    let width: CGFloat
    let isFocused: FocusState<Bool>.Binding
    @State private var isClearHovered = false

    var body: some View {
        let textWidth = max(width - 79, 80)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7)
                .fill(MinkPalette.homeSearchBackground.color)
                .frame(width: width, height: 30)

            MinkIcon(.search, size: 15)
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .homePlaced(x: 10, y: 8, width: 15, height: 15)

            if query.isEmpty {
                MinkCrispText(
                    "Filter by name or path",
                    style: .body,
                    color: MinkPalette.homeTextSecondary.color,
                    accessibilityHidden: true
                )
                .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
                .allowsHitTesting(false)
            }

            TextField("", text: $query)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(for: .body))
                .foregroundStyle(MinkPalette.homeTextPrimary.color)
                .focused(isFocused)
                .frame(width: textWidth, height: 16)
                .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
                .accessibilityLabel(Text("Filter by name or path"))
                .accessibilityIdentifier("home.searchField")

            if query.isEmpty {
                MinkCrispText(
                    "⌘F",
                    style: .meta,
                    color: MinkPalette.homeTextSecondary.color,
                    accessibilityHidden: true
                )
                .homePlaced(x: width - 33, y: 8, width: 20, height: 15, alignment: .leading)
                .allowsHitTesting(false)
            } else {
                Button {
                    query = ""
                } label: {
                    MinkIcon(.x, size: 13)
                        .foregroundStyle(
                            isClearHovered
                                ? MinkPalette.homeTextPrimary.color
                                : MinkPalette.homeTextSecondary.color
                        )
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isClearHovered = $0 }
                .accessibilityLabel(Text("Clear search"))
                .accessibilityIdentifier("home.searchField.clear")
                .homePlaced(x: width - 28, y: 5, width: 20, height: 20)
            }
        }
        .frame(width: width, height: 30, alignment: .topLeading)
    }
}
