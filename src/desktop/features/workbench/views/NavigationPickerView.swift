import MinkDesignSystem
import SwiftUI

/// Location picker for multiple definition or implementation destinations (#72,
/// #74), matching the Pencil `Symbol location picker` components.
@MainActor
struct NavigationLocationPickerView: View {
    let model: WorkbenchViewModel
    let state: NavigationPickerState
    let availableWidth: CGFloat

    @FocusState private var focused: Bool
    @State private var hoveredIndex: Int?

    static let headerHeight: CGFloat = 30
    static let rowHeight: CGFloat = 37
    static let rowSpacing: CGFloat = 1
    static let previewHeight: CGFloat = 46
    static let footerHeight: CGFloat = 21
    static let maximumVisibleRows = 6

    static func panelWidth(for kind: NavigationKind, availableWidth: CGFloat) -> CGFloat {
        max(240, min(kind.pickerWidth, availableWidth - 16))
    }

    static func visibleRowCount(for state: NavigationPickerState) -> Int {
        min(max(1, state.targets.count), maximumVisibleRows)
    }

    static func panelHeight(for state: NavigationPickerState) -> CGFloat {
        let rows = CGFloat(visibleRowCount(for: state))
        let listHeight = rows * rowHeight + max(0, rows - 1) * rowSpacing
        return headerHeight + listHeight + 3 + previewHeight + 5 + footerHeight
    }

    private var panelWidth: CGFloat {
        Self.panelWidth(for: state.kind, availableWidth: availableWidth)
    }

    private var rowWidth: CGFloat {
        panelWidth - 8
    }

    private var visibleRows: CGFloat {
        CGFloat(Self.visibleRowCount(for: state))
    }

    private var listHeight: CGFloat {
        visibleRows * Self.rowHeight + max(0, visibleRows - 1) * Self.rowSpacing
    }

    private var panelHeight: CGFloat {
        Self.panelHeight(for: state)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.rail.color)

            header

            rows
                .frame(width: rowWidth, height: listHeight, alignment: .topLeading)
                .offset(x: 4, y: Self.headerHeight)

            preview
                .frame(width: panelWidth - 2, height: Self.previewHeight, alignment: .topLeading)
                .offset(x: 1, y: Self.headerHeight + listHeight + 3)

            Text(state.footerHint)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .offset(x: 11, y: Self.headerHeight + listHeight + 3 + Self.previewHeight + 5)

            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .frame(width: panelWidth, height: panelHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.rail.color)
                .shadow(color: .black.opacity(0.22), radius: 9, y: 6)
        )
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.downArrow) {
            model.moveNavigationPickerSelection(1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            model.moveNavigationPickerSelection(-1)
            return .handled
        }
        .onKeyPress(.return) {
            model.openNavigationPickerSelection()
            return .handled
        }
        .onKeyPress(.escape) {
            model.cancelNavigationPicker()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(state.title), \(state.countLabel)")
        .accessibilityIdentifier("navigation.picker")
    }

    private var header: some View {
        ZStack(alignment: .topLeading) {
            WorkbenchLabel(
                text: state.title,
                x: 11,
                y: 6,
                font: WorkbenchNSFonts.ui14Semibold,
                color: MinkPalette.ink.color,
                width: panelWidth - 130,
                lineLimit: 1
            )
            WorkbenchLabel(
                text: state.countLabel,
                x: max(80, panelWidth - 11 - 80),
                y: 7,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color,
                width: 80,
                alignment: .trailing,
                lineLimit: 1
            )
        }
        .frame(width: panelWidth, height: Self.headerHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private var rows: some View {
        if state.targets.count > Self.maximumVisibleRows {
            ScrollViewReader { reader in
                ScrollView(.vertical, showsIndicators: false) {
                    rowStack
                }
                .onChange(of: state.selectedIndex) { _, index in
                    reader.scrollTo(index)
                }
            }
        } else {
            rowStack
        }
    }

    private var rowStack: some View {
        VStack(spacing: Self.rowSpacing) {
            ForEach(Array(state.targets.enumerated()), id: \.offset) { index, target in
                row(target, at: index)
                    .id(index)
            }
        }
    }

    private func row(_ target: NavigationTarget, at index: Int) -> some View {
        let selected = index == state.selectedIndex
        let hovered = hoveredIndex == index && !selected
        let showsDetail = state.kind == .implementation && target.detail != nil
        let textWidth = showsDetail ? max(100, 216 - 28 - 8) : rowWidth - 28 - 10
        let locationWidth = showsDetail ? max(100, 216 - 28 - 8) : rowWidth - 28 - 10
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    selected
                        ? MinkPalette.selection.color
                        : (hovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
                )
            if selected {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.link.color, lineWidth: 1)
            }
            MinkIcon(.box, size: 14, tint: MinkPalette.type.color)
                .offset(x: 7, y: 11)
            WorkbenchLabel(
                text: target.symbol,
                x: 28,
                y: 2,
                font: WorkbenchNSFonts.mono13Regular,
                color: MinkPalette.ink.color,
                width: textWidth,
                lineLimit: 1
            )
            WorkbenchLabel(
                text: target.locationLabel,
                x: 28,
                y: 19,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color,
                width: locationWidth,
                lineLimit: 1
            )
            if showsDetail, let detail = target.detail {
                MinkIcon(.braces, size: 15, tint: MinkPalette.method.color)
                    .offset(x: 216, y: 3)
                WorkbenchLabel(
                    text: detail,
                    x: 235,
                    y: 2,
                    font: MinkTypography.nsFont(size: 12, weight: .regular, family: .monospaced),
                    color: MinkPalette.code.color,
                    width: max(40, rowWidth - 235 - 6),
                    lineLimit: 1
                )
            }
            Button {
                model.selectNavigationPickerRow(index)
                model.openNavigationPickerSelection()
            } label: {
                Color.clear
                    .frame(width: rowWidth, height: Self.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(target.symbol), \(target.locationLabel)")
            .accessibilityIdentifier("navigation.picker.row.\(index)")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .frame(width: rowWidth, height: Self.rowHeight, alignment: .topLeading)
        .onHover { hovering in
            if hovering {
                hoveredIndex = index
            } else if hoveredIndex == index {
                hoveredIndex = nil
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        let target = state.selectedTarget
        let lines = target.flatMap { state.previewLines(for: $0) } ?? target.map {
            [$0.detail ?? $0.symbol]
        } ?? []
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.console.color)
            if let target {
                ForEach(Array(lines.prefix(2).enumerated()), id: \.offset) { index, line in
                    WorkbenchLabel(
                        text: "\(target.displayLine + index)   \(line)",
                        x: 11,
                        y: index == 0 ? 5 : 23,
                        font: WorkbenchNSFonts.mono13Regular,
                        color: index == 0 ? MinkPalette.type.color : MinkPalette.code.color,
                        width: panelWidth - 2 - 22,
                        lineLimit: 1
                    )
                }
            }
        }
        .accessibilityHidden(true)
    }
}
