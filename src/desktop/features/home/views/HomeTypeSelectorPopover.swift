import MinkDesignSystem
import SwiftUI

/// 183x102 floating popover below the All Types selector with checkmark,
/// hover/keyboard highlight, and the three workspace type filters.
@MainActor
public struct HomeTypeSelectorPopover: View {
    private let selectedFilter: WorkspaceTypeFilter
    private let highlightedFilter: WorkspaceTypeFilter?
    private let onSelect: (WorkspaceTypeFilter) -> Void
    @State private var hoveredFilter: WorkspaceTypeFilter?

    public init(
        selectedFilter: WorkspaceTypeFilter,
        highlightedFilter: WorkspaceTypeFilter? = nil,
        onSelect: @escaping (WorkspaceTypeFilter) -> Void
    ) {
        self.selectedFilter = selectedFilter
        self.highlightedFilter = highlightedFilter
        self.onSelect = onSelect
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: MinkMetrics.homePopoverCornerRadius)
                .fill(MinkPalette.homePopoverFill.color)
                .frame(width: 183, height: 102)

            RoundedRectangle(cornerRadius: MinkMetrics.homePopoverCornerRadius)
                .strokeBorder(MinkPalette.homePopoverBorder.color, lineWidth: 1)
                .frame(width: 183, height: 102)

            ForEach(WorkspaceTypeFilter.allCases) { filter in
                Button {
                    onSelect(filter)
                } label: {
                    row(for: filter)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredFilter = hovering ? filter : (hoveredFilter == filter ? nil : hoveredFilter)
                }
                .accessibilityLabel(Text(filter.title))
                .accessibilityValue(Text(filter == selectedFilter ? "Selected" : ""))
                .accessibilityIdentifier("home.typeFilter.\(filter.rawValue)")
                .homePlaced(x: 5, y: yOffset(for: filter), width: 173, height: 29)
            }
        }
        .frame(width: 183, height: 102, alignment: .topLeading)
        .background(
            HomeSoftShadow(
                shapeSize: CGSize(width: 183, height: 102),
                cornerRadius: MinkMetrics.homePopoverCornerRadius,
                color: HomeColors.popoverShadow.color,
                blurRadius: 8,
                offsetY: 5,
                padding: 40
            )
        )
    }

    private func row(for filter: WorkspaceTypeFilter) -> some View {
        let effectiveHighlight = hoveredFilter ?? highlightedFilter
        let isHighlighted = filter == effectiveHighlight
        let isSelected = filter == selectedFilter
        return ZStack(alignment: .topLeading) {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 5)
                    .fill(HomeColors.popoverHighlight.color)
            }

            if isSelected {
                MinkIcon(.check, size: 14)
                    .foregroundStyle(
                        isHighlighted
                            ? MinkPalette.homeTextOnPrimary.color
                            : MinkPalette.homeTextPrimary.color
                    )
                    .homePlaced(x: 7, y: 7, width: 14, height: 14)
            }

            Text(filter.title)
                .font(MinkTypography.font(for: .body))
                .foregroundStyle(
                    isHighlighted
                        ? MinkPalette.homeTextOnPrimary.color
                        : MinkPalette.homeTextPrimary.color
                )
                .lineLimit(1)
                .homeTextPlaced(x: 28, y: 6, width: 140, height: 16, alignment: .leading)
        }
        .frame(width: 173, height: 29, alignment: .topLeading)
        .contentShape(RoundedRectangle(cornerRadius: 5))
    }

    private func yOffset(for filter: WorkspaceTypeFilter) -> CGFloat {
        switch filter {
        case .all:
            return 6
        case .solutions:
            return 36
        case .projects:
            return 66
        }
    }
}
