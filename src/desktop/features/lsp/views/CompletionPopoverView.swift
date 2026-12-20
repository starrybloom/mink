import MinkDesignSystem
import SwiftUI

/// Member-completion popover matching the Pencil `Editor / Member
/// suggestions` frame (`ZnFJm`): receiver header, member count, 22 pt member
/// rows with symbol glyph, member name and return type.
@MainActor
public struct CompletionPopoverView: View {
    struct Metrics {
        let size: CGSize
        let headerHeight: CGFloat
        let rowHeights: [CGFloat]
        let labelWidths: [CGFloat]
        let detailOffsets: [CGFloat]

        @MainActor
        init(receiver: String, items: [CompletionItem], maxRows: Int, viewport: CGSize) {
            let mono = LspPopoverFonts.mono12Semibold
            let ui = LspPopoverFonts.ui12Regular
            let names = items.map { ceil(MinkTypography.measuredTextWidth($0.label, font: mono)) }
            let details = items.map { ceil(MinkTypography.measuredTextWidth($0.importHint ?? $0.detail ?? "", font: ui)) }
            let name = names.max() ?? 0
            let detail = details.max() ?? 0
            let title = ceil(MinkTypography.measuredTextWidth(receiver, font: mono))
            let width = min(max(130, viewport.width), 540, max(CompletionPopoverLayout.width, title + 112, name + detail + 48))
            let available = max(1, width - 48)
            labelWidths = details.map { min(name, max(0, available - $0)) }
            headerHeight = title <= width - 112 ? CompletionPopoverLayout.headerDividerY
                : 10 + WorkbenchPencilCrispText.wrappedHeight(receiver, font: mono, width: width - 112)
            var heights: [CGFloat] = []
            var offsets: [CGFloat] = []
            for index in items.indices {
                let item = items[index]
                let stacked = details[index] > 0 && names[index] + details[index] > available
                let nameHeight = names[index] <= width - 40 ? 15
                    : WorkbenchPencilCrispText.wrappedHeight(item.label, font: mono, width: width - 40)
                let detailHeight = !stacked ? 0 : WorkbenchPencilCrispText.wrappedHeight(
                    item.importHint ?? item.detail ?? "", font: ui, width: width - 40
                )
                offsets.append(stacked ? nameHeight + 1 : 0)
                heights.append(nameHeight + detailHeight + (stacked ? 8 : 7))
            }
            rowHeights = heights
            detailOffsets = offsets
            let height = headerHeight + 6 + min(heights.reduce(0, +), CGFloat(maxRows) * CompletionPopoverLayout.rowPitch)
            size = CGSize(width: width, height: min(viewport.height, height))
        }
    }

    private var measured: Metrics?
    private let controller: CompletionController?
    private let receiverValue: String
    private let itemsValue: [CompletionItem]
    private let selectedIndexValue: Int
    private let maxVisibleRows: Int
    private let onSelect: ((Int) -> Void)?
    private let onAccept: ((Int) -> Void)?

    public init(
        receiver: String,
        items: [CompletionItem],
        selectedIndex: Int,
        maxVisibleRows: Int = CompletionPopoverLayout.maxVisibleRows,
        onSelect: ((Int) -> Void)? = nil,
        onAccept: ((Int) -> Void)? = nil
    ) {
        self.controller = nil
        self.receiverValue = receiver
        self.itemsValue = items
        self.selectedIndexValue = selectedIndex
        self.maxVisibleRows = max(1, maxVisibleRows)
        self.onSelect = onSelect
        self.onAccept = onAccept
    }

    public init(
        controller: CompletionController,
        maxVisibleRows: Int = CompletionPopoverLayout.maxVisibleRows,
        onSelect: ((Int) -> Void)? = nil,
        onAccept: ((Int) -> Void)? = nil
    ) {
        self.controller = controller
        self.receiverValue = controller.receiver
        self.itemsValue = controller.items
        self.selectedIndexValue = controller.selectedIndex
        self.maxVisibleRows = max(1, maxVisibleRows)
        self.onSelect = onSelect
        self.onAccept = onAccept
    }

    public static func size(
        itemCount: Int,
        maxVisibleRows: Int = CompletionPopoverLayout.maxVisibleRows
    ) -> CGSize {
        let visible = min(max(itemCount, 1), max(1, maxVisibleRows))
        return CGSize(
            width: CompletionPopoverLayout.width,
            height: CompletionPopoverLayout.height(forRowCount: visible)
        )
    }

    public var body: some View {
        // The overlay measures one immutable snapshot, including its row indices.
        let live = measured == nil ? controller : nil
        let receiver = live?.receiver ?? receiverValue
        let items = live?.items ?? itemsValue
        let selectedIndex = live?.selectedIndex ?? selectedIndexValue
        let select: (Int) -> Void = onSelect ?? { controller?.select(index: $0) }
        let accept = onAccept ?? select
        let metrics = measured ?? Metrics(receiver: receiver, items: items, maxRows: maxVisibleRows,
                                          viewport: CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
        let width = metrics.size.width
        let shape = RoundedRectangle(cornerRadius: CompletionPopoverLayout.cornerRadius, style: .continuous)
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                WorkbenchLabel(text: receiver, x: 10, y: 5, font: LspPopoverFonts.mono12Semibold,
                               color: MinkPalette.link.color, width: width - 112, lineLimit: nil)
                WorkbenchLabel(text: Self.memberCountText(items.count), x: width - 98, y: 6,
                               font: LspPopoverFonts.ui12Regular, color: MinkPalette.sub.color, width: 70)
                WorkbenchIcon(.listFilter, x: width - 23, y: 6, width: 13, height: 13, tint: MinkPalette.sub.color)
            }
            .frame(width: width, height: metrics.headerHeight, alignment: .topLeading)
            Rectangle().fill(MinkPalette.line.color).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(items.indices, id: \.self) { index in
                            let item = items[index]
                            let selected = index == selectedIndex
                            let detail = item.importHint ?? item.detail
                            let height = metrics.rowHeights[index]
                            let offset = metrics.detailOffsets[index]
                            let labelWidth = offset > 0 || detail?.isEmpty != false ? width - 40
                                : metrics.labelWidths[index]
                            ZStack(alignment: .topLeading) {
                                if selected {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(MinkPalette.selection.color)
                                        .frame(width: width - 8, height: height - 1)
                                        .offset(x: 4)
                                }
                                LspSymbolGlyph(completionKind: item.kind, width: 13, height: 13,
                                               tint: LspSymbolGlyph.tint(for: item.kind))
                                    .offset(x: 10, y: 4)
                                WorkbenchLabel(text: item.label, x: 30, y: 3,
                                               font: selected ? LspPopoverFonts.mono12Semibold : LspPopoverFonts.mono12Regular,
                                               color: MinkPalette.ink.color,
                                               width: labelWidth, lineLimit: nil)
                                if let detail, !detail.isEmpty {
                                    let x = offset > 0 ? 30 : 38 + labelWidth
                                    WorkbenchLabel(text: detail, x: x, y: 3 + offset,
                                                   font: LspPopoverFonts.ui12Regular, color: MinkPalette.sub.color,
                                                   width: width - x - 10, alignment: offset > 0 ? .leading : .trailing, lineLimit: nil)
                                }
                            }
                            .frame(width: width, height: height, alignment: .topLeading)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Self.accessibilityLabel(for: item))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("editor.completion.row.\(index)")
                            .accessibilityAction { accept(index) }
                            .onTapGesture { accept(index) }
                            .onHover { if $0 { select(index) } }
                            .onAppear { controller?.revealMore(after: index) }
                            .id(index)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: selectedIndex, initial: true) { _, index in proxy.scrollTo(index) }
            }
            .padding(.top, 3)
            .padding(.bottom, 2)
        }
        .frame(width: width, height: metrics.size.height)
        .background(MinkPalette.rail.color, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(MinkPalette.line.color).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(receiver), \(Self.memberCountText(items.count))")
        .accessibilityIdentifier("editor.completion.popover")
    }

    func measured(_ metrics: Metrics) -> Self {
        var view = self
        view.measured = metrics
        return view
    }

    private static func memberCountText(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    private static func accessibilityLabel(for item: CompletionItem) -> String {
        if let detail = item.importHint ?? item.detail, !detail.isEmpty {
            return "\(item.label), \(item.kind.rawValue), \(detail)"
        }
        return "\(item.label), \(item.kind.rawValue)"
    }
}
