import MinkDesignSystem
import SwiftUI

/// Right-hand pane listing pinned and recently opened workspaces, the search
/// field, type selector, empty state, and footer.
@MainActor
public struct HomeRecentsListView: View {
    private let viewModel: HomeViewModel

    public init(viewModel: HomeViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let pinned = viewModel.pinnedWorkspaces
        let recently = viewModel.recentlyOpenedWorkspaces
        let layout = HomeListLayout.make(pinned: pinned, recently: recently)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.homeWindowBackground.color)
                .frame(width: 512, height: 540)

            Rectangle()
                .fill(MinkPalette.homePaneDivider.color)
                .homePlaced(x: 0, y: 0, width: 1, height: 540)

            titleView

            if viewModel.recents.isEmpty {
                HomeEmptyRecentsView()
            } else {
                moreButton
                searchField
                typeSelectorButton
                sectionHeaders(layout: layout)
                clippedRows(layout: layout)

                if layout.showsFooter {
                    footer
                }

                if viewModel.isTypeSelectorOpen {
                    HomeTypeSelectorPopover(
                        selectedFilter: viewModel.typeFilter,
                        highlightedFilter: viewModel.highlightedTypeFilter,
                        onSelect: { viewModel.selectTypeFilter($0) }
                    )
                    .homePlaced(x: 306, y: 94, width: 183, height: 102)
                    .zIndex(10)
                }
            }
        }
        .frame(width: 512, height: 540, alignment: .topLeading)
    }

    // MARK: - Header and controls

    private var titleView: some View {
        Text("Projects and Solutions")
            .font(MinkTypography.font(for: .homeTitle))
            .foregroundStyle(MinkPalette.homeTextPrimary.color)
            .tracking(0.16)
            .lineLimit(1)
            .homePlaced(x: 24, y: 21, width: 280, height: 24, alignment: .leading)
    }

    private var moreButton: some View {
        Button {
        } label: {
            MinkIcon(.ellipsis, size: 19)
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .frame(width: 19, height: 19)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("More options"))
        .accessibilityIdentifier("home.moreMenu")
        .homePlaced(x: 468, y: 26, width: 19, height: 19)
    }

    private var searchField: some View {
        HomeSearchField(
            query: Binding(
                get: { viewModel.searchQuery },
                set: { viewModel.searchQuery = $0 }
            )
        )
        .homePlaced(x: 23, y: 60, width: 319, height: 30)
    }

    private var typeSelectorButton: some View {
        Button {
            viewModel.toggleTypeSelector()
        } label: {
            ZStack(alignment: .topLeading) {
                Color.clear

                MinkIcon(.listFilter, size: 15)
                    .foregroundStyle(MinkPalette.homeTextSubtle.color)
                    .homePlaced(x: 10, y: 8, width: 15, height: 15)

                Text(viewModel.typeFilter.title)
                    .font(MinkTypography.font(for: .control))
                    .foregroundStyle(MinkPalette.homeTextPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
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
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Filter by type, \(viewModel.typeFilter.title)"))
        .accessibilityIdentifier("home.typeSelector")
        .homePlaced(x: 351, y: 60, width: 138, height: 30)
    }

    // MARK: - List sections

    @ViewBuilder
    private func sectionHeaders(layout: HomeListLayout) -> some View {
        if let y = layout.pinnedHeaderY {
            Text("Pinned")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .lineLimit(1)
                .homePlaced(x: 24, y: y, width: 120, height: 15, alignment: .leading)
        }

        if let y = layout.recentHeaderY {
            Text("Recently Opened")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .lineLimit(1)
                .homePlaced(x: 24, y: y, width: 160, height: 15, alignment: .leading)
        }
    }

    /// Clips the rows to the visible list viewport (540pt window height minus
    /// a 30pt bottom margin), hiding rows that would start below it.
    private func clippedRows(layout: HomeListLayout) -> some View {
        ZStack(alignment: .topLeading) {
            rows(layout: layout)
        }
        .frame(width: 512, height: 510, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private func rows(layout: HomeListLayout) -> some View {
        ForEach(layout.slots) { slot in
            if slot.workspace.isMissing {
                HomeMissingWorkspaceCardView(
                    workspace: slot.workspace,
                    onRemove: { viewModel.removeWorkspace(id: slot.workspace.id) },
                    onRetry: { viewModel.retryWorkspace(id: slot.workspace.id) },
                    onLocate: { viewModel.requestLocateWorkspace(for: slot.workspace.id) }
                )
                .homePlaced(x: slot.x, y: slot.y, width: 484, height: slot.height)
            } else {
                HomeRecentRowView(
                    workspace: slot.workspace,
                    isSelected: viewModel.selectedWorkspaceID == slot.workspace.id,
                    onOpen: { viewModel.openWorkspace(id: slot.workspace.id) },
                    onTogglePin: { viewModel.togglePin(for: slot.workspace.id) },
                    onShowInFinder: { viewModel.showInFinder(for: slot.workspace.id) },
                    onRemove: { viewModel.removeWorkspace(id: slot.workspace.id) }
                )
                .homePlaced(x: slot.x, y: slot.y, width: 484, height: 49)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.homeFooterDivider.color)
                .homePlaced(x: 23, y: 487, width: 466, height: 1)

            Button {
                viewModel.openSelectedWorkspace()
            } label: {
                ZStack(alignment: .topLeading) {
                    Color.clear

                    MinkIcon(.cornerDownLeft, size: 14)
                        .foregroundStyle(MinkPalette.homeTextSecondary.color)
                        .homePlaced(x: 8, y: 10, width: 14, height: 14)

                    Text("Open selected")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.homeTextSecondary.color)
                        .lineLimit(1)
                        .homePlaced(x: 30, y: 8, width: 100, height: 15, alignment: .leading)
                }
                .frame(width: 150, height: 32, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.openSelected")
            .homePlaced(x: 16, y: 496, width: 150, height: 32)

            Button {
                viewModel.showSelectedInFinder()
            } label: {
                ZStack(alignment: .topLeading) {
                    Color.clear

                    Text("Show in Finder")
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.homeTextSecondary.color)
                        .lineLimit(1)
                        .homePlaced(x: 8, y: 8, width: 90, height: 15, alignment: .leading)

                    MinkIcon(.chevronRight, size: 16)
                        .foregroundStyle(MinkPalette.homeTextSecondary.color)
                        .homePlaced(x: 105, y: 8, width: 16, height: 16)
                }
                .frame(width: 124, height: 32, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.showInFinder")
            .homePlaced(x: 365, y: 496, width: 124, height: 32)
        }
        .frame(width: 512, height: 540, alignment: .topLeading)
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

    var showsFooter: Bool {
        contentBottom <= 487
    }

    static func make(
        pinned: [RecentWorkspace],
        recently: [RecentWorkspace]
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
            contentBottom: contentBottom
        )
    }
}

// MARK: - Search field

private struct HomeSearchField: View {
    @Binding var query: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7)
                .fill(MinkPalette.homeSearchBackground.color)
                .frame(width: 319, height: 30)

            MinkIcon(.search, size: 15)
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .homePlaced(x: 10, y: 8, width: 15, height: 15)

            if query.isEmpty {
                Text("Filter by name or path")
                    .font(MinkTypography.font(for: .body))
                    .foregroundStyle(MinkPalette.homeTextSecondary.color)
                    .lineLimit(1)
                    .homePlaced(x: 33, y: 7, width: 240, height: 16, alignment: .leading)
                    .accessibilityHidden(true)
            }

            TextField("", text: $query)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(for: .body))
                .foregroundStyle(MinkPalette.homeTextPrimary.color)
                .frame(width: 240, height: 16)
                .homePlaced(x: 33, y: 7, width: 240, height: 16, alignment: .leading)
                .accessibilityLabel(Text("Filter by name or path"))
                .accessibilityIdentifier("home.searchField")

            Text("⌘F")
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.homeTextSecondary.color)
                .lineLimit(1)
                .homePlaced(x: 286, y: 8, width: 20, height: 15, alignment: .leading)
                .accessibilityHidden(true)
        }
        .frame(width: 319, height: 30, alignment: .topLeading)
    }
}
