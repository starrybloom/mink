import MinkDesignSystem
import SwiftUI

/// Right-hand pane listing pinned and recently opened workspaces, the search
/// field, type selector, history loading/unavailable feedback states (#782),
/// empty/no-matches states (#784), compact layout (#787), and footer.
@MainActor
public struct HomeRecentsListView: View {
    private enum HoverControl {
        case more
        case typeSelector
        case openSelected
        case showInFinder
        case clearSearch
    }

    private let viewModel: HomeViewModel
    private let isCompact: Bool
    @FocusState private var isSearchFocused: Bool
    @State private var hoveredControl: HoverControl?

    public init(viewModel: HomeViewModel, isCompact: Bool = false) {
        self.viewModel = viewModel
        self.isCompact = isCompact
    }

    public var body: some View {
        let pinned = viewModel.pinnedWorkspaces
        let recently = viewModel.recentlyOpenedWorkspaces

        GeometryReader { proxy in
            let paneWidth = max(proxy.size.width, isCompact ? 320 : 512)
            let paneHeight = max(proxy.size.height, isCompact ? 480 : 540)
            let footerDividerY = isCompact ? (paneHeight - 42) : (paneHeight - 53)
            let layout = HomeListLayout.make(
                pinned: pinned,
                recently: recently,
                footerDividerY: footerDividerY,
                isCompact: isCompact
            )

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.homeWindowBackground.color)
                    .frame(width: paneWidth, height: paneHeight)

                Rectangle()
                    .fill(MinkPalette.homePaneDivider.color)
                    .homePlaced(x: 0, y: 0, width: 1, height: paneHeight)

                titleView(paneWidth: paneWidth)

                switch viewModel.historyState {
                case .loading:
                    moreButton(paneWidth: paneWidth)
                    historyFeedbackCard(
                        kind: .loading,
                        message: nil,
                        onRetry: nil,
                        accessibilityPrefix: "home.history.loading",
                        paneWidth: paneWidth,
                        paneHeight: paneHeight
                    )

                case let .unavailable(message):
                    moreButton(paneWidth: paneWidth)
                    historyFeedbackCard(
                        kind: .recoverableError,
                        message: message,
                        onRetry: { viewModel.retryLoadHistory() },
                        accessibilityPrefix: "home.history.unavailable",
                        paneWidth: paneWidth,
                        paneHeight: paneHeight
                    )

                case .loaded:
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

                            let popoverX = max(12, paneWidth - (isCompact ? 196 : 206))
                            HomeTypeSelectorPopover(
                                selectedFilter: viewModel.typeFilter,
                                highlightedFilter: viewModel.highlightedTypeFilter,
                                onSelect: { viewModel.selectTypeFilter($0) }
                            )
                            .homePlaced(x: popoverX, y: 94, width: 183, height: 102)
                            .zIndex(10)
                        }
                    }
                }
            }
            .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
        }
    }

    // MARK: - History feedback states (#782)

    private func historyFeedbackCard(
        kind: MinkFeedbackKind,
        message: String?,
        onRetry: (@MainActor () -> Void)?,
        accessibilityPrefix: String,
        paneWidth: CGFloat,
        paneHeight: CGFloat
    ) -> some View {
        let cardWidth = min(MinkMetrics.feedbackCardSize.width, max(paneWidth - 24, 280))
        let cardHeight = MinkMetrics.feedbackCardSize.height
        let cardX = floor((paneWidth - cardWidth) / 2)
        let cardY = floor((paneHeight - cardHeight) / 2)

        return MinkFeedbackTemplateView(
            kind: kind,
            message: message,
            surfaceBackground: MinkPalette.canvas,
            primaryActionTitle: kind == .recoverableError ? "Try Again" : nil,
            onPrimaryAction: onRetry,
            accessibilityIdentifierPrefix: accessibilityPrefix
        )
        .frame(width: cardWidth, height: cardHeight)
        .homePlaced(x: cardX, y: cardY, width: cardWidth, height: cardHeight)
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
            width: max(paneWidth - 80, 220),
            height: 24,
            alignment: .leading
        )
    }

    private func moreButton(paneWidth: CGFloat) -> some View {
        let isHovered = hoveredControl == .more
        let xPosition = paneWidth - (isCompact ? 40 : 44)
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
                Button("New File") {
                    viewModel.perform(.newFile)
                }
                Button("Open Project or Solution…") {
                    viewModel.perform(.openProjectOrSolution)
                }
                Button("Open File…") {
                    viewModel.perform(.openFile)
                }
                Button("Open Folder…") {
                    viewModel.perform(.openFolder)
                }
                if viewModel.historyState.isUnavailable {
                    Divider()
                    Button("Try Again") {
                        viewModel.retryLoadHistory()
                    }
                }
                if viewModel.historyState.isLoaded {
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
        .homePlaced(x: xPosition, y: 26, width: 19, height: 19)
    }

    private func searchField(paneWidth: CGFloat) -> some View {
        let fieldX: CGFloat = isCompact ? 18 : 23
        let fieldWidth: CGFloat = isCompact
            ? max(paneWidth - 84, 160)
            : max(paneWidth - 193, 180)

        return HomeSearchField(
            query: Binding(
                get: { viewModel.searchQuery },
                set: { viewModel.searchQuery = $0 }
            ),
            width: fieldWidth,
            isCompact: isCompact,
            isFocused: $isSearchFocused
        )
        .homePlaced(x: fieldX, y: 60, width: fieldWidth, height: 30)
    }

    @ViewBuilder
    private func typeSelectorButton(paneWidth: CGFloat) -> some View {
        let isHovered = hoveredControl == .typeSelector

        if isCompact {
            Button {
                viewModel.toggleTypeSelector()
            } label: {
                ZStack {
                    Color.clear
                    MinkIcon(.listFilter, size: 18)
                        .foregroundStyle(
                            isHovered
                                ? MinkPalette.ink.color
                                : MinkPalette.sub.color
                        )
                }
                .frame(width: 30, height: 30)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isHovered))
            .onHover { hovering in
                hoveredControl = hovering ? .typeSelector : (hoveredControl == .typeSelector ? nil : hoveredControl)
            }
            .accessibilityLabel(Text("Filter by type, \(viewModel.typeFilter.title)"))
            .accessibilityIdentifier("home.typeSelector")
            .homePlaced(x: paneWidth - 53, y: 60, width: 30, height: 30)
        } else {
            Button {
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
    }

    // MARK: - List sections

    private func scrollableList(
        layout: HomeListLayout,
        paneWidth: CGFloat,
        paneHeight: CGFloat
    ) -> some View {
        let listTop: CGFloat = 104
        let viewportBottom: CGFloat
        if isCompact {
            viewportBottom = layout.showsFooter ? (layout.footerDividerY - 4) : (paneHeight - 20)
        } else {
            viewportBottom = layout.showsFooter ? (paneHeight - 53) : (paneHeight - 30)
        }
        let viewportHeight = max(viewportBottom - listTop, 0)
        let contentHeight = max(layout.contentBottom - listTop + 12, viewportHeight)
        let rowWidth = isCompact
            ? max(paneWidth - 24, 240)
            : max(paneWidth - 28, 320)
        let headerX: CGFloat = isCompact ? 20 : 24
        let headerColor = isCompact
            ? MinkPalette.sub.color
            : MinkPalette.homeTextSecondary.color

        return ScrollView(.vertical) {
            ZStack(alignment: .topLeading) {
                if let y = layout.pinnedHeaderY {
                    MinkCrispText(
                        "Pinned",
                        style: .sectionHeader,
                        color: headerColor
                    )
                    .homePlaced(x: headerX, y: y - listTop, width: 120, height: 15, alignment: .leading)
                }

                if let y = layout.recentHeaderY {
                    MinkCrispText(
                        "Recently Opened",
                        style: .sectionHeader,
                        color: headerColor
                    )
                    .homePlaced(x: headerX, y: y - listTop, width: 160, height: 15, alignment: .leading)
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
                            isCompact: isCompact,
                            onOpen: { viewModel.openWorkspace(id: slot.workspace.id) },
                            onTogglePin: { viewModel.togglePin(for: slot.workspace.id) },
                            onShowInFinder: { viewModel.showInFinder(for: slot.workspace.id) },
                            onRemove: { viewModel.removeWorkspace(id: slot.workspace.id) }
                        )
                        .homePlaced(x: slot.x, y: slot.y - listTop, width: rowWidth, height: slot.height)
                    }
                }
            }
            .frame(width: paneWidth, height: contentHeight, alignment: .topLeading)
        }
        .scrollIndicators(.never)
        .homePlaced(x: 0, y: listTop, width: paneWidth, height: viewportHeight)
    }

    private func noMatchingProjectsView(paneWidth: CGFloat, paneHeight: CGFloat) -> some View {
        let iconY = max(124, floor((paneHeight - 138) / 2))
        let isHovered = hoveredControl == .clearSearch
        let trimmedQuery = viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = trimmedQuery.isEmpty
            ? "Try a different search query or type filter."
            : "No recent name or path contains “\(trimmedQuery)”."

        return ZStack(alignment: .topLeading) {
            MinkIcon(.search, size: 28)
                .foregroundStyle(MinkPalette.sub.color)
                .homePlaced(x: floor((paneWidth - 28) / 2), y: iconY, width: 28, height: 28)

            MinkCrispText(
                "No matching projects",
                size: 17,
                weight: .semibold,
                color: MinkPalette.ink.color,
                horizontalAlignment: .center
            )
            .homePlaced(
                x: 0,
                y: iconY + 46,
                width: paneWidth,
                height: 22,
                alignment: .center
            )

            MinkCrispText(
                subtitle,
                style: .body,
                color: MinkPalette.sub.color,
                horizontalAlignment: .center
            )
            .homePlaced(
                x: 0,
                y: iconY + 79,
                width: paneWidth,
                height: 16,
                alignment: .center
            )

            Button {
                viewModel.clearSearch()
            } label: {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6, style: .circular)
                        .fill(MinkPalette.dialogPrimaryButtonFill.color)
                    MinkCrispText(
                        "Clear Search",
                        style: .control,
                        color: MinkPalette.onPrimary.color,
                        horizontalAlignment: .center,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 0, y: 6, width: 132, height: 16, alignment: .center)
                }
                .frame(width: 132, height: 28, alignment: .topLeading)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: true, isHovered: isHovered))
            .onHover { hovering in
                hoveredControl = hovering ? .clearSearch : (hoveredControl == .clearSearch ? nil : hoveredControl)
            }
            .accessibilityLabel(Text("Clear Search"))
            .accessibilityIdentifier("home.search.clear")
            .homePlaced(x: floor((paneWidth - 132) / 2), y: iconY + 119, width: 132, height: 28)
        }
        .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.noMatchingProjects")
    }

    // MARK: - Footer

    @ViewBuilder
    private func footer(paneWidth: CGFloat, paneHeight: CGFloat) -> some View {
        if isCompact {
            compactFooter(paneWidth: paneWidth, paneHeight: paneHeight)
        } else {
            standardFooter(paneWidth: paneWidth, paneHeight: paneHeight)
        }
    }

    private func compactFooter(paneWidth: CGFloat, paneHeight: CGFloat) -> some View {
        let dividerY = paneHeight - 42
        let textY = paneHeight - 29
        let isOpenHovered = hoveredControl == .openSelected
        let isFinderHovered = hoveredControl == .showInFinder
        let openTextColor = isOpenHovered
            ? MinkPalette.ink.color
            : MinkPalette.sub.color
        let finderTextColor = isFinderHovered
            ? MinkPalette.ink.color
            : MinkPalette.sub.color

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.line.color)
                .homePlaced(x: 18, y: dividerY, width: max(paneWidth - 36, 180), height: 1)

            Button {
                viewModel.openSelectedWorkspace()
            } label: {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    MinkCrispText(
                        "↩   Open selected",
                        style: .meta,
                        color: openTextColor,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 6, y: 6, width: 130, height: 15, alignment: .leading)
                }
                .frame(width: 142, height: 28, alignment: .topLeading)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isOpenHovered))
            .onHover { hovering in
                hoveredControl = hovering ? .openSelected : (hoveredControl == .openSelected ? nil : hoveredControl)
            }
            .accessibilityLabel(Text("Open selected"))
            .accessibilityIdentifier("home.openSelected")
            .homePlaced(x: 15, y: textY - 6, width: 142, height: 28)

            Button {
                viewModel.showSelectedInFinder()
            } label: {
                ZStack(alignment: .topLeading) {
                    Color.clear
                    MinkCrispText(
                        "Show in Finder   ›",
                        style: .meta,
                        color: finderTextColor,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: 6, y: 6, width: 112, height: 15, alignment: .leading)
                }
                .frame(width: 124, height: 28, alignment: .topLeading)
                .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(HomeInteractiveButtonStyle(cornerRadius: 6, isPrimary: false, isHovered: isFinderHovered))
            .onHover { hovering in
                hoveredControl = hovering ? .showInFinder : (hoveredControl == .showInFinder ? nil : hoveredControl)
            }
            .accessibilityLabel(Text("Show in Finder"))
            .accessibilityIdentifier("home.showInFinder")
            .homePlaced(x: paneWidth - 133, y: textY - 6, width: 124, height: 28)
        }
        .frame(width: paneWidth, height: paneHeight, alignment: .topLeading)
    }

    private func standardFooter(paneWidth: CGFloat, paneHeight: CGFloat) -> some View {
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
    let isCompact: Bool

    var showsFooter: Bool {
        if isCompact {
            return !slots.isEmpty
        }
        return !slots.isEmpty && contentBottom <= footerDividerY
    }

    static func make(
        pinned: [RecentWorkspace],
        recently: [RecentWorkspace],
        footerDividerY: CGFloat,
        isCompact: Bool
    ) -> HomeListLayout {
        if isCompact {
            return makeCompact(pinned: pinned, recently: recently, footerDividerY: footerDividerY)
        }
        return makeStandard(pinned: pinned, recently: recently, footerDividerY: footerDividerY)
    }

    private static func makeStandard(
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
            footerDividerY: footerDividerY,
            isCompact: false
        )
    }

    private static func makeCompact(
        pinned: [RecentWorkspace],
        recently: [RecentWorkspace],
        footerDividerY: CGFloat
    ) -> HomeListLayout {
        var cursor: CGFloat = 112
        var slots: [HomeRowSlot] = []
        var pinnedHeaderY: CGFloat?
        var recentHeaderY: CGFloat?

        func appendSection(_ items: [RecentWorkspace], headerY: inout CGFloat?, headerGap: CGFloat) {
            guard !items.isEmpty else { return }
            headerY = cursor
            cursor += 15 + headerGap
            for (index, workspace) in items.enumerated() {
                let height: CGFloat = workspace.isMissing ? 132 : 50
                slots.append(HomeRowSlot(workspace: workspace, x: 12, y: cursor, height: height))
                cursor += height
                if workspace.isMissing {
                    cursor += 5
                }
                if index < items.count - 1 {
                    cursor += 3
                }
            }
        }

        appendSection(pinned, headerY: &pinnedHeaderY, headerGap: 9)
        if pinnedHeaderY != nil && !recently.isEmpty {
            cursor += 12
        }
        appendSection(recently, headerY: &recentHeaderY, headerGap: 10)

        let contentBottom = slots.map { $0.y + $0.height }.max() ?? 112
        return HomeListLayout(
            pinnedHeaderY: pinnedHeaderY,
            recentHeaderY: recentHeaderY,
            slots: slots,
            contentBottom: contentBottom,
            footerDividerY: footerDividerY,
            isCompact: true
        )
    }
}

// MARK: - Search field

private struct HomeSearchField: View {
    @Binding var query: String
    let width: CGFloat
    let isCompact: Bool
    let isFocused: FocusState<Bool>.Binding
    @State private var isClearHovered = false

    var body: some View {
        let cornerRadius: CGFloat = isCompact ? 6 : 7
        let fillColor = isCompact
            ? MinkPalette.console.color
            : MinkPalette.homeSearchBackground.color
        let iconSize: CGFloat = isCompact ? 16 : 15
        let iconY: CGFloat = isCompact ? 7 : 8
        let iconColor = isCompact
            ? MinkPalette.sub.color
            : MinkPalette.homeTextSecondary.color
        let textWidth = max(width - (isCompact ? 66 : 79), 80)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                .fill(fillColor)
                .frame(width: width, height: 30)

            MinkIcon(.search, size: iconSize)
                .foregroundStyle(iconColor)
                .homePlaced(x: 10, y: iconY, width: iconSize, height: iconSize)

            if query.isEmpty {
                MinkCrispText(
                    "Filter by name or path",
                    style: .body,
                    color: iconColor,
                    accessibilityHidden: true
                )
                .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
                .allowsHitTesting(false)
            } else if !isFocused.wrappedValue {
                MinkCrispText(
                    query,
                    style: .body,
                    color: MinkPalette.ink.color,
                    accessibilityHidden: true
                )
                .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
                .allowsHitTesting(false)
            }

            TextField("", text: $query)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(for: .body))
                .foregroundStyle(isFocused.wrappedValue ? MinkPalette.homeTextPrimary.color : .clear)
                .focused(isFocused)
                .frame(width: textWidth, height: 16)
                .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
                .accessibilityLabel(Text("Filter by name or path"))
                .accessibilityIdentifier("home.searchField")

            if query.isEmpty {
                if !isCompact {
                    MinkCrispText(
                        "⌘F",
                        style: .meta,
                        color: MinkPalette.homeTextSecondary.color,
                        accessibilityHidden: true
                    )
                    .homePlaced(x: width - 33, y: 8, width: 20, height: 15, alignment: .leading)
                    .allowsHitTesting(false)
                }
            } else {
                Button {
                    query = ""
                } label: {
                    MinkIcon(.circleX, size: 15)
                        .foregroundStyle(
                            isClearHovered
                                ? MinkPalette.ink.color
                                : MinkPalette.sub.color
                        )
                        .frame(width: 21, height: 21)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isClearHovered = $0 }
                .accessibilityLabel(Text("Clear search"))
                .accessibilityIdentifier("home.searchField.clear")
                .homePlaced(x: width - 32, y: 5, width: 21, height: 21)
            }
        }
        .frame(width: width, height: 30, alignment: .topLeading)
    }
}
