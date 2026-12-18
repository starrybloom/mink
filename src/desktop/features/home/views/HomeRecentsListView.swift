import AppKit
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
    private let isWindowActive: Bool
    private let paneOriginX: CGFloat
    private let focus: FocusState<HomeFocus?>.Binding
    @Environment(\.minkTextScale) private var environmentTextScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var hoveredControl: HoverControl?

    public init(
        viewModel: HomeViewModel,
        isCompact: Bool = false,
        isWindowActive: Bool = true,
        paneOriginX: CGFloat = MinkMetrics.homeSidebarWidth,
        focus: FocusState<HomeFocus?>.Binding
    ) {
        self.viewModel = viewModel
        self.isCompact = isCompact
        self.isWindowActive = isWindowActive
        self.paneOriginX = paneOriginX
        self.focus = focus
    }

    public var body: some View {
        let (pinned, recently) = viewModel.workspaceSections
        let textScale = HomeRecentRowView.resolvedTextScale(
            environment: environmentTextScale,
            dynamicTypeSize: dynamicTypeSize
        )

        GeometryReader { proxy in
            let paneWidth = max(proxy.size.width, isCompact ? 320 : 512)
            let paneHeight = max(proxy.size.height, isCompact ? 480 : 540)
            let footerDividerY = isCompact ? (paneHeight - 42) : (paneHeight - 53)
            let rowWidth = isCompact
                ? max(paneWidth - 24, 240)
                : max(paneWidth - 28, 320)
            let usesStackedMissingLayout = rowWidth < 430
            let missingCardHeight: CGFloat = usesStackedMissingLayout ? 168 : 132
            let layout = HomeListLayout.make(
                pinned: pinned,
                recently: recently,
                footerDividerY: footerDividerY,
                isCompact: isCompact,
                missingCardHeight: missingCardHeight,
                textScale: textScale
            )
            let scrollTrigger = HomeListScrollTrigger(
                targetID: viewModel.focusedWorkspaceID ?? viewModel.selectedWorkspaceID,
                workspaceIDs: layout.slots.map(\.workspace.id),
                size: CGSize(width: paneWidth, height: paneHeight),
                isCompact: isCompact,
                textScale: textScale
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
                        pinShortcut
                        moreButton(paneWidth: paneWidth)
                        searchField(paneWidth: paneWidth)
                        typeSelectorButton(paneWidth: paneWidth)

                        if pinned.isEmpty && recently.isEmpty {
                            noMatchingProjectsView(paneWidth: paneWidth, paneHeight: paneHeight)
                        } else {
                            scrollableList(
                                layout: layout,
                                paneWidth: paneWidth,
                                paneHeight: paneHeight,
                                rowWidth: rowWidth,
                                usesStackedMissingLayout: usesStackedMissingLayout,
                                scrollTrigger: scrollTrigger
                            )

                            if layout.showsFooter && !viewModel.hasMissingWorkspaces {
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
                            .focusable()
                            .focused(focus, equals: .typeSelectorPopover)
                            .focusEffectDisabled()
                            .accessibilityElement(children: .contain)
                            .homePlaced(x: popoverX, y: 94, width: 183, height: 102)
                            .zIndex(10)
                        }

                        if viewModel.showsFullPathTooltip,
                           let tooltipWorkspace = focusedOrSelectedWorkspace {
                            fullPathTooltip(
                                for: tooltipWorkspace,
                                layout: layout,
                                paneWidth: paneWidth
                            )
                            .zIndex(11)
                        }

                        if let menuWorkspace = viewModel.activeContextMenuWorkspace,
                           viewModel.activeContextMenuWorkspaceID != nil {
                            contextMenuOverlay(
                                for: menuWorkspace,
                                layout: layout,
                                rowWidth: rowWidth
                            )
                            .zIndex(12)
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
            viewModel.requestSearchFocus()
        } label: {
            EmptyView()
        }
        .keyboardShortcut("f", modifiers: .command)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var pinShortcut: some View {
        Button {
            viewModel.togglePinForFocusedOrSelectedWorkspace()
        } label: {
            EmptyView()
        }
        .keyboardShortcut("p", modifiers: [.command, .shift])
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
                    Divider()
                    Button("Clear Recent History…", role: .destructive) {
                        viewModel.requestClearRecentHistory()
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
            .focused(focus, equals: .moreMenu)
            .focusEffectDisabled()
            .accessibilityLabel(Text("More options"))
            .help("More options")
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
            focus: focus,
            isWindowActive: isWindowActive,
            externalFocus: viewModel.isSearchFocused,
            hasMarkedText: viewModel.hasMarkedSearchText,
            selectedText: viewModel.selectedSearchText,
            onFocusChange: { viewModel.isSearchFocused = $0 },
            onClear: {
                viewModel.clearSearchComposition()
                viewModel.searchQuery = ""
                viewModel.requestSearchFocus()
            },
            onCompositionChange: { composition in
                viewModel.updateSearchComposition(composition)
            },
            onSubmit: {
                viewModel.handleReturnKey()
            },
            onEscape: {
                viewModel.handleEscape()
            },
            onMoveSelectionDown: {
                guard !viewModel.isClearHistoryConfirmationOpen,
                      viewModel.historyState.isLoaded,
                      !viewModel.visibleWorkspaces.isEmpty else { return false }
                viewModel.moveSelectionDown()
                return true
            },
            onMoveSelectionUp: {
                guard !viewModel.isClearHistoryConfirmationOpen,
                      viewModel.historyState.isLoaded,
                      !viewModel.visibleWorkspaces.isEmpty else { return false }
                viewModel.moveSelectionUp()
                return true
            }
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
            .focused(focus, equals: .typeSelectorButton)
            .focusEffectDisabled()
            .onHover { hovering in
                hoveredControl = hovering ? .typeSelector : (hoveredControl == .typeSelector ? nil : hoveredControl)
            }
            .help("Filter by type, \(viewModel.typeFilter.title)")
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
            .focused(focus, equals: .typeSelectorButton)
            .focusEffectDisabled()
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
        paneHeight: CGFloat,
        rowWidth: CGFloat,
        usesStackedMissingLayout: Bool,
        scrollTrigger: HomeListScrollTrigger
    ) -> some View {
        let listTop: CGFloat = 104
        let viewportBottom: CGFloat
        if isCompact {
            viewportBottom = layout.showsFooter ? (layout.footerDividerY - 4) : (paneHeight - 20)
        } else {
            viewportBottom = layout.showsFooter ? (paneHeight - 53) : (paneHeight - 30)
        }
        let focusClearance = HomeRecentRowView.focusRingOutset(
            usesCenteredFocusRing: viewModel.usesCenteredRowFocusRing
        )
        let viewportHeight = max(viewportBottom - listTop, 0)
        let contentHeight = max(
            layout.contentBottom - listTop + max(12, focusClearance),
            viewportHeight
        )
        let headerX: CGFloat = isCompact ? 20 : 24
        let headerColor = isCompact
            ? MinkPalette.sub.color
            : MinkPalette.homeTextSecondary.color

        let selected = layout.slots.first { $0.workspace.id == scrollTrigger.targetID }
        let overflow = max(1, contentHeight - viewportHeight)
        let offset = max(
            0,
            (selected?.y ?? 0) + (selected?.height ?? 0) + focusClearance - listTop - viewportHeight
        )
        let initialAnchor = UnitPoint(x: 0, y: min(1, offset / overflow))
        return ScrollViewReader { scrollProxy in
            ScrollView(.vertical) {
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
                                usesStackedActions: usesStackedMissingLayout,
                                onRemove: { viewModel.removeWorkspace(id: slot.workspace.id) },
                                onRetry: { viewModel.retryWorkspace(id: slot.workspace.id) },
                                onLocate: { viewModel.requestLocateWorkspace(for: slot.workspace.id) }
                            )
                            .homePlaced(x: slot.x, y: slot.y - listTop, width: rowWidth, height: slot.height)
                            .id(slot.workspace.id)
                        } else {
                            HomeRecentRowView(
                                workspace: slot.workspace,
                                isSelected: viewModel.selectedWorkspaceID == slot.workspace.id,
                                isFocused: focus.wrappedValue == .list && viewModel.focusedWorkspaceID == slot.workspace.id,
                                isHighlighted: viewModel.highlightedWorkspaceID == slot.workspace.id,
                                isCompact: isCompact,
                                isWindowActive: isWindowActive,
                                showsMutedSelectedText: viewModel.usesMutedSelectedRowText,
                                usesCenteredFocusRing: viewModel.usesCenteredRowFocusRing,
                                onOpen: { viewModel.openWorkspace(id: slot.workspace.id) },
                                onTogglePin: {
                                    viewModel.focusWorkspace(id: slot.workspace.id)
                                    viewModel.togglePin(for: slot.workspace.id)
                                },
                                onShowInFinder: {
                                    viewModel.focusWorkspace(id: slot.workspace.id)
                                    viewModel.showInFinder(for: slot.workspace.id)
                                },
                                onCopyPath: {
                                    viewModel.focusWorkspace(id: slot.workspace.id)
                                    viewModel.copyPath(for: slot.workspace.id)
                                },
                                onRemove: {
                                    viewModel.focusWorkspace(id: slot.workspace.id)
                                    viewModel.removeWorkspace(id: slot.workspace.id)
                                }
                            )
                            .padding(focusClearance)
                            .homePlaced(
                                x: slot.x - focusClearance,
                                y: slot.y - listTop - focusClearance,
                                width: rowWidth + focusClearance * 2,
                                height: slot.height + focusClearance * 2
                            )
                            .id(slot.workspace.id)
                        }
                    }
                }
                .frame(width: paneWidth, height: contentHeight, alignment: .topLeading)
            }
            .defaultScrollAnchor(initialAnchor)
            .scrollIndicators(.never)
            .focusable()
            .focused(focus, equals: .list)
            .focusEffectDisabled()

            .onChange(of: scrollTrigger) { _, trigger in
                scrollSelectionIntoView(trigger: trigger, proxy: scrollProxy)
            }
        }
        .homePlaced(x: 0, y: listTop, width: paneWidth, height: viewportHeight)
    }

    private func scrollSelectionIntoView(
        trigger: HomeListScrollTrigger,
        proxy: ScrollViewProxy
    ) {
        guard let targetID = trigger.targetID,
              trigger.workspaceIDs.contains(targetID) else { return }
        proxy.scrollTo(targetID)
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

    // MARK: - Focus tooltip & context menu overlays

    private var focusedOrSelectedWorkspace: RecentWorkspace? {
        if let focusedWorkspaceID = viewModel.focusedWorkspaceID,
           let focused = viewModel.visibleWorkspaces.first(where: { $0.id == focusedWorkspaceID }) {
            return focused
        }
        return viewModel.selectedWorkspace
    }

    private func fullPathTooltip(
        for workspace: RecentWorkspace,
        layout: HomeListLayout,
        paneWidth: CGFloat
    ) -> some View {
        let slot = layout.slots.first { $0.workspace.id == workspace.id }
        let originX = (slot?.x ?? 14) + 40
        let originY = (slot?.y ?? 132) + 48
        let tooltipX = min(max(originX, 8), max(paneWidth - 388 - 8, 8))

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5, style: .circular)
                .fill(MinkPalette.popoverSurface.color)
            RoundedRectangle(cornerRadius: 5, style: .circular)
                .stroke(MinkPalette.popoverBorder.color, lineWidth: 1)
            MinkCrispText(
                workspace.fullPath,
                style: .meta,
                color: MinkPalette.popoverTextPrimary.color
            )
            .homePlaced(x: 10, y: 6, width: 368, height: 15, alignment: .leading)
        }
        .frame(width: 388, height: 29, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(workspace.fullPath))
        .accessibilityIdentifier("home.fullPathTooltip")
        .homePlaced(x: tooltipX, y: originY, width: 388, height: 29)
    }

    private func contextMenuOverlay(
        for workspace: RecentWorkspace,
        layout: HomeListLayout,
        rowWidth: CGFloat
    ) -> some View {
        let menuSize = HomeWorkspaceContextMenuView.size
        let origin: CGPoint
        if let explicit = viewModel.contextMenuOrigin {
            origin = CGPoint(x: explicit.x - paneOriginX, y: explicit.y)
        } else if let slot = layout.slots.first(where: { $0.workspace.id == workspace.id }) {
            let rowHeight = slot.height
            let verticalReveal: CGFloat = workspace.isPinned ? 8 : 2
            origin = CGPoint(
                x: slot.x + rowWidth - 12 - menuSize.width,
                y: slot.y + rowHeight - verticalReveal
            )
        } else {
            origin = CGPoint(x: 216, y: 173)
        }

        return HomeWorkspaceContextMenuView(
            workspace: workspace,
            highlightedAction: viewModel.contextMenuHighlightedAction,
            onAction: { action in
                viewModel.performContextMenuAction(action, for: workspace.id)
            }
        )
        .focusable()
        .focused(focus, equals: .contextMenu)
        .focusEffectDisabled()
        .homePlaced(
            x: origin.x,
            y: origin.y,
            width: menuSize.width,
            height: menuSize.height
        )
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

private struct HomeListScrollTrigger: Equatable {
    let targetID: RecentWorkspace.ID?
    let workspaceIDs: [RecentWorkspace.ID]
    let size: CGSize
    let isCompact: Bool
    let textScale: CGFloat
}

struct HomeRowSlot: Identifiable {
    let workspace: RecentWorkspace
    let x: CGFloat
    let y: CGFloat
    let height: CGFloat

    var id: UUID { workspace.id }
}

struct HomeListLayout {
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

    @MainActor
    static func make(
        pinned: [RecentWorkspace],
        recently: [RecentWorkspace],
        footerDividerY: CGFloat,
        isCompact: Bool,
        missingCardHeight: CGFloat = 132,
        textScale: CGFloat = 1
    ) -> HomeListLayout {
        if isCompact {
            return makeCompact(
                pinned: pinned,
                recently: recently,
                footerDividerY: footerDividerY,
                missingCardHeight: missingCardHeight,
                textScale: textScale
            )
        }
        return makeStandard(
            pinned: pinned,
            recently: recently,
            footerDividerY: footerDividerY,
            missingCardHeight: missingCardHeight,
            textScale: textScale
        )
    }

    @MainActor
    private static func makeStandard(
        pinned: [RecentWorkspace],
        recently: [RecentWorkspace],
        footerDividerY: CGFloat,
        missingCardHeight: CGFloat,
        textScale: CGFloat
    ) -> HomeListLayout {
        var cursor: CGFloat = 110
        var slots: [HomeRowSlot] = []
        var pinnedHeaderY: CGFloat?
        var recentHeaderY: CGFloat?
        let pinnedContainsMissing = pinned.contains(where: \.isMissing)
        let geometryScale = max(1, MinkTypography.clampedTextScale(textScale))
        func scaledGap(_ base: CGFloat) -> CGFloat {
            max(base, ceil(base * geometryScale))
        }

        func appendSection(
            _ items: [RecentWorkspace],
            headerY: inout CGFloat?,
            isPinnedSection: Bool
        ) {
            guard !items.isEmpty else { return }
            headerY = cursor
            cursor += 15 + 7
            for (index, workspace) in items.enumerated() {
                let height: CGFloat = workspace.isMissing
                    ? missingCardHeight
                    : HomeRecentRowView.rowHeight(
                        isCompact: false,
                        textScale: textScale,
                        titleText: workspace.name,
                        pathText: workspace.displayPath,
                        timestampText: workspace.lastOpenedLabel
                    )
                slots.append(HomeRowSlot(workspace: workspace, x: 14, y: cursor, height: height))
                cursor += height
                if workspace.isMissing {
                    cursor += scaledGap(isPinnedSection && pinnedContainsMissing ? 4 : 5)
                }
                if index < items.count - 1 {
                    cursor += scaledGap(2)
                }
            }
        }

        appendSection(pinned, headerY: &pinnedHeaderY, isPinnedSection: true)
        if pinnedHeaderY != nil && !recently.isEmpty {
            cursor += scaledGap(pinnedContainsMissing ? 19 : 15)
        }
        appendSection(recently, headerY: &recentHeaderY, isPinnedSection: false)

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

    @MainActor
    private static func makeCompact(
        pinned: [RecentWorkspace],
        recently: [RecentWorkspace],
        footerDividerY: CGFloat,
        missingCardHeight: CGFloat,
        textScale: CGFloat
    ) -> HomeListLayout {
        var cursor: CGFloat = 112
        var slots: [HomeRowSlot] = []
        var pinnedHeaderY: CGFloat?
        var recentHeaderY: CGFloat?
        let geometryScale = max(1, MinkTypography.clampedTextScale(textScale))
        func scaledGap(_ base: CGFloat) -> CGFloat {
            max(base, ceil(base * geometryScale))
        }

        func appendSection(_ items: [RecentWorkspace], headerY: inout CGFloat?, headerGap: CGFloat) {
            guard !items.isEmpty else { return }
            headerY = cursor
            cursor += 15 + headerGap
            for (index, workspace) in items.enumerated() {
                let height: CGFloat = workspace.isMissing
                    ? missingCardHeight
                    : HomeRecentRowView.rowHeight(
                        isCompact: true,
                        textScale: textScale,
                        titleText: workspace.name,
                        pathText: workspace.displayPath,
                        timestampText: workspace.lastOpenedLabel
                    )
                slots.append(HomeRowSlot(workspace: workspace, x: 12, y: cursor, height: height))
                cursor += height
                if workspace.isMissing {
                    cursor += scaledGap(5)
                }
                if index < items.count - 1 {
                    cursor += scaledGap(3)
                }
            }
        }

        appendSection(pinned, headerY: &pinnedHeaderY, headerGap: 9)
        if pinnedHeaderY != nil && !recently.isEmpty {
            cursor += scaledGap(12)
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
    let focus: FocusState<HomeFocus?>.Binding
    let isWindowActive: Bool
    let externalFocus: Bool
    let hasMarkedText: Bool
    let selectedText: String?
    let onFocusChange: (Bool) -> Void
    let onClear: () -> Void
    let onCompositionChange: (HomeSearchComposition) -> Void
    let onSubmit: () -> Bool
    let onEscape: () -> Bool
    let onMoveSelectionDown: () -> Bool
    let onMoveSelectionUp: () -> Bool
    @State private var isClearHovered = false

    private var actualFocus: Bool {
        focus.wrappedValue == .search
    }

    private var isFocusedBinding: Binding<Bool> {
        Binding(
            get: { focus.wrappedValue == .search },
            set: { newValue in
                if newValue {
                    if focus.wrappedValue != .search {
                        focus.wrappedValue = .search
                    }
                } else if focus.wrappedValue == .search {
                    focus.wrappedValue = nil
                }
            }
        )
    }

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
        let actualFocus = self.actualFocus
        let showsFocusChrome = actualFocus || externalFocus
        let showsForcedChrome = externalFocus && !actualFocus
        let usesNewClearChrome = showsFocusChrome || selectedText != nil || hasMarkedText
        let showsPlaceholder = query.isEmpty

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                .fill(fillColor)
                .frame(width: width, height: 30)

            if !isWindowActive && showsFocusChrome {
                RoundedRectangle(cornerRadius: cornerRadius + 1, style: .circular)
                    .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
                    .homePlaced(x: -1, y: -1, width: width + 2, height: 32)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            if isWindowActive && showsFocusChrome {
                if isCompact {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                        .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                        .homePlaced(x: 0, y: 0, width: width, height: 30)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    HomeOuterFocusRing(cornerRadius: cornerRadius, color: MinkPalette.primaryFocusRing.color)
                        .homePlaced(x: -2, y: -2, width: width + 4, height: 34)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            MinkIcon(.search, size: iconSize)
                .foregroundStyle(iconColor)
                .homePlaced(x: 10, y: iconY, width: iconSize, height: iconSize)

            if showsPlaceholder {
                MinkCrispText(
                    "Filter by name or path",
                    style: .body,
                    color: iconColor,
                    accessibilityHidden: true
                )
                .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
                .allowsHitTesting(false)
            } else if showsForcedChrome {
                searchChromeContent(textWidth: textWidth)
            } else if !actualFocus {
                MinkCrispText(
                    query,
                    style: .body,
                    color: MinkPalette.ink.color,
                    accessibilityHidden: true
                )
                .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
                .allowsHitTesting(false)
            }

            HomeSearchTextField(
                text: $query,
                isFocused: isFocusedBinding,
                onFocusChange: onFocusChange,
                onCompositionChange: onCompositionChange,
                onSubmit: onSubmit,
                onEscape: onEscape,
                onMoveSelectionDown: onMoveSelectionDown,
                onMoveSelectionUp: onMoveSelectionUp
            )
            .focused(focus, equals: .search)
            .accessibilityIdentifier("home.searchField")
            .frame(width: textWidth, height: 16)
            .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)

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
                clearButton(
                    usesNewChrome: usesNewClearChrome,
                    isCompact: isCompact,
                    width: width
                )
            }
        }
        .frame(width: width, height: 30, alignment: .topLeading)
    }

    @ViewBuilder
    private func searchChromeContent(textWidth: CGFloat) -> some View {
        let hasSelection = selectedText != nil && !(selectedText ?? "").isEmpty
        let font = MinkTypography.nsFont(for: .body)
        let measuredAdvance = HomeTextMetrics.advanceWidth(of: query, font: font)
        let penAdvance = ceil(measuredAdvance) + 3

        if hasSelection {
            let selectionWidth = 2 + penAdvance
            RoundedRectangle(cornerRadius: 2, style: .circular)
                .fill(
                    isWindowActive
                        ? MinkPalette.checkpointAccent.color
                        : MinkPalette.homeInactiveRow.color
                )
                .homePlaced(x: 31, y: 5, width: selectionWidth, height: 20)
        }

        MinkCrispText(
            query,
            style: .body,
            color: isWindowActive && hasSelection
                ? MinkPalette.onPrimary.color
                : MinkPalette.popoverTextPrimary.color,
            accessibilityHidden: true
        )
        .homePlaced(x: 33, y: 7, width: textWidth, height: 16, alignment: .leading)
        .allowsHitTesting(false)

        if hasMarkedText && isWindowActive {
            Rectangle()
                .fill(HomeColors.focusRing.color)
                .homePlaced(x: 33 + penAdvance, y: 6, width: 1.5, height: 17)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func clearButton(usesNewChrome: Bool, isCompact: Bool, width: CGFloat) -> some View {
        if usesNewChrome {
            let iconSize: CGFloat = isCompact ? 14 : 15
            let iconX: CGFloat = isCompact ? width - 23 : width - 26
            let iconY: CGFloat = 8
            Button {
                onClear()
            } label: {
                MinkIcon(.circleX, size: iconSize)
                    .foregroundStyle(
                        isClearHovered
                            ? MinkPalette.popoverTextPrimary.color
                            : MinkPalette.popoverTextSecondary.color
                    )
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isClearHovered = $0 }
            .accessibilityLabel(Text("Clear search"))
            .help("Clear search")
            .accessibilityIdentifier("home.searchField.clear")
            .homePlaced(
                x: iconX - (20 - iconSize) / 2,
                y: iconY - (20 - iconSize) / 2,
                width: 20,
                height: 20
            )
        } else {
            Button {
                onClear()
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
            .help("Clear search")
            .accessibilityIdentifier("home.searchField.clear")
            .homePlaced(x: width - 32, y: 5, width: 21, height: 21)
        }
    }
}

/// AppKit-backed single-line search field so Home observes real IME marked
/// text, text selection, and ordinary editing shortcuts in the focused field
/// (#798).
@MainActor
struct HomeSearchTextField: NSViewRepresentable {
    @Binding var text: String
    let isFocused: Binding<Bool>
    let onFocusChange: (Bool) -> Void
    let onCompositionChange: (HomeSearchComposition) -> Void
    let onSubmit: () -> Bool
    let onEscape: () -> Bool
    let onMoveSelectionDown: () -> Bool
    let onMoveSelectionUp: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = HomeSearchNSTextField(frame: .zero)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byClipping
        field.font = MinkTypography.nsFont(for: .body)
        field.textColor = .clear
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Filter by name or path")
        field.setAccessibilityIdentifier("home.searchField")

        let coordinator = context.coordinator
        field.onMoveToWindow = { [weak field, weak coordinator] in
            guard let field, let coordinator else { return }
            coordinator.focusIfNeeded(field)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        let actualFocus = isFocused.wrappedValue
        nsView.font = MinkTypography.nsFont(for: .body)
        nsView.textColor = actualFocus
            ? MinkPalette.homeTextPrimary.dynamicNSColor
            : .clear

        if let editor = nsView.currentEditor() as? NSTextView {
            if !editor.hasMarkedText(), editor.string != text {
                applyExternalText(text, to: nsView, editor: editor, coordinator: coordinator)
            }
        } else if nsView.stringValue != text {
            nsView.stringValue = text
        }

        if actualFocus {
            coordinator.focusIfNeeded(nsView)
        } else {
            coordinator.resignIfEditing(nsView)
        }
    }

    private func applyExternalText(
        _ value: String,
        to field: NSTextField,
        editor: NSTextView,
        coordinator: Coordinator
    ) {
        field.stringValue = value
        editor.string = value
        editor.selectedRange = NSRange(location: (value as NSString).length, length: 0)
        coordinator.syncComposition(from: editor)
    }

    static func dismantleNSView(_ nsView: NSTextField, coordinator: Coordinator) {
        coordinator.prepareForDismantle()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: HomeSearchTextField
        private weak var observedEditor: NSTextView?
        private var lastComposition = HomeSearchComposition(
            hasMarkedText: false,
            markedRange: nil,
            selectedText: nil
        )
        private var isUpdatingFocus = false

        init(_ parent: HomeSearchTextField) {
            self.parent = parent
        }

        func prepareForDismantle() {
            removeSelectionObserver()
            NotificationCenter.default.removeObserver(self)
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if let editor = field.currentEditor() as? NSTextView {
                observeSelection(of: editor)
                syncComposition(from: editor)
            }
            updateFocus(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            removeSelectionObserver()
            updateFocus(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if let editor = field.currentEditor() as? NSTextView {
                observeSelectionIfNeeded(editor)
                if parent.text != editor.string {
                    parent.text = editor.string
                }
                syncComposition(from: editor)
            } else if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                if textView.hasMarkedText() {
                    textView.unmarkText()
                    syncComposition(from: textView)
                    return true
                }
                _ = parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                guard !textView.hasMarkedText() else { return false }
                return parent.onEscape()
            case #selector(NSResponder.moveDown(_:)):
                guard !textView.hasMarkedText() else { return false }
                return parent.onMoveSelectionDown()
            case #selector(NSResponder.moveUp(_:)):
                guard !textView.hasMarkedText() else { return false }
                return parent.onMoveSelectionUp()
            default:
                return false
            }
        }

        @objc private func editorSelectionDidChange(_ notification: Notification) {
            if let editor = notification.object as? NSTextView {
                syncComposition(from: editor)
            }
        }

        func syncComposition(from textView: NSTextView) {
            let composition = HomeSearchComposition.read(from: textView)
            guard composition != lastComposition else { return }
            lastComposition = composition
            parent.onCompositionChange(composition)
        }

        func focusIfNeeded(_ field: NSTextField) {
            guard parent.isFocused.wrappedValue, !isUpdatingFocus else { return }
            guard let window = field.window else { return }
            if field.currentEditor() != nil {
                return
            }
            if window.firstResponder === field {
                return
            }
            isUpdatingFocus = true
            Task { @MainActor [weak self, weak field, weak window] in
                guard let self else { return }
                defer { self.isUpdatingFocus = false }
                guard let window, let field, field.window === window else { return }
                guard self.parent.isFocused.wrappedValue else { return }
                if field.currentEditor() == nil, window.firstResponder !== field {
                    window.makeFirstResponder(field)
                }
            }
        }

        func resignIfEditing(_ field: NSTextField) {
            guard !isUpdatingFocus, let window = field.window else { return }
            let editor = field.currentEditor()
            let isResponder = window.firstResponder === editor || window.firstResponder === field
            guard isResponder else { return }
            isUpdatingFocus = true
            Task { @MainActor [weak self, weak field, weak window] in
                guard let self else { return }
                defer { self.isUpdatingFocus = false }
                guard !self.parent.isFocused.wrappedValue else { return }
                guard let window, let field, field.window === window else { return }
                if let editor = field.currentEditor(), window.firstResponder === editor {
                    window.makeFirstResponder(nil)
                } else if window.firstResponder === field {
                    window.makeFirstResponder(nil)
                }
            }
        }

        private func updateFocus(_ isFocused: Bool) {
            if parent.isFocused.wrappedValue != isFocused {
                parent.isFocused.wrappedValue = isFocused
            }
            parent.onFocusChange(isFocused)
        }

        private func observeSelection(of editor: NSTextView) {
            guard observedEditor !== editor else { return }
            removeSelectionObserver()
            observedEditor = editor
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(editorSelectionDidChange(_:)),
                name: NSTextView.didChangeSelectionNotification,
                object: editor
            )
        }

        private func observeSelectionIfNeeded(_ editor: NSTextView) {
            if observedEditor !== editor {
                observeSelection(of: editor)
            }
        }

        private func removeSelectionObserver() {
            NotificationCenter.default.removeObserver(
                self,
                name: NSTextView.didChangeSelectionNotification,
                object: observedEditor
            )
            observedEditor = nil
        }
    }
}

@MainActor
private final class HomeSearchNSTextField: NSTextField {
    override var acceptsFirstResponder: Bool {
        window?.isKeyWindow == true && super.acceptsFirstResponder
    }

    var onMoveToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?()
    }
}
