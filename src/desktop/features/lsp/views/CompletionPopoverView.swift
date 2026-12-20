import MinkDesignSystem
import SwiftUI

/// Member-completion popover matching the Pencil `Editor / Member
/// suggestions` frame (`ZnFJm`): receiver header, member count, 22 pt member
/// rows with symbol glyph, member name and return type.
@MainActor
public struct CompletionPopoverView: View {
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
        let receiver = controller?.receiver ?? receiverValue
        let items = controller?.items ?? itemsValue
        let selectedIndex = controller?.selectedIndex ?? selectedIndexValue
        let visibleCount = min(max(items.count, 1), maxVisibleRows)
        let height = CompletionPopoverLayout.height(forRowCount: visibleCount)
        let select: (Int) -> Void = onSelect ?? { index in controller?.select(index: index) }
        let accept: (Int) -> Void = onAccept ?? { index in controller?.select(index: index) }

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: CompletionPopoverLayout.cornerRadius, style: .continuous)
                .fill(MinkPalette.rail.color)

            header(receiver: receiver, memberCount: items.count)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: CompletionPopoverLayout.width - 2, height: 1)
                .offset(x: 1, y: CompletionPopoverLayout.headerDividerY)

            if items.count > maxVisibleRows {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        rows(
                            items: items,
                            selectedIndex: selectedIndex,
                            select: select,
                            accept: accept
                        )
                        .frame(
                            width: CompletionPopoverLayout.width,
                            height: CompletionPopoverLayout.rowPitch * CGFloat(items.count),
                            alignment: .topLeading
                        )
                    }
                    .frame(
                        width: CompletionPopoverLayout.width,
                        height: height - CompletionPopoverLayout.firstRowY
                    )
                    .offset(y: CompletionPopoverLayout.firstRowY)
                    .onChange(of: selectedIndex) { _, newValue in
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            } else {
                rows(
                    items: items,
                    selectedIndex: selectedIndex,
                    select: select,
                    accept: accept
                )
                .frame(
                    width: CompletionPopoverLayout.width,
                    height: height,
                    alignment: .topLeading
                )
                .offset(y: CompletionPopoverLayout.firstRowY)
            }

            RoundedRectangle(cornerRadius: CompletionPopoverLayout.cornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        }
        .frame(
            width: CompletionPopoverLayout.width,
            height: height,
            alignment: .topLeading
        )
        .clipShape(
            RoundedRectangle(cornerRadius: CompletionPopoverLayout.cornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(receiver), \(Self.memberCountText(items.count))")
        .accessibilityIdentifier("editor.completion.popover")
    }

    private func header(receiver: String, memberCount: Int) -> some View {
        ZStack(alignment: .topLeading) {
            WorkbenchLabel(
                text: receiver,
                x: 10,
                y: 5,
                font: LspPopoverFonts.mono12Semibold,
                color: MinkPalette.link.color,
                width: 102,
                truncationMode: .tail
            )
            WorkbenchLabel(
                text: Self.memberCountText(memberCount),
                x: 116,
                y: 6,
                font: LspPopoverFonts.ui12Regular,
                color: MinkPalette.sub.color,
                width: 70,
                truncationMode: .tail
            )
            WorkbenchIcon(
                .listFilter,
                x: 191,
                y: 6,
                width: 13,
                height: 13,
                tint: MinkPalette.sub.color
            )
        }
        .frame(
            width: CompletionPopoverLayout.width,
            height: CompletionPopoverLayout.headerDividerY,
            alignment: .topLeading
        )
    }

    private func rows(
        items: [CompletionItem],
        selectedIndex: Int,
        select: @escaping (Int) -> Void,
        accept: @escaping (Int) -> Void
    ) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                row(item: item, index: index, isSelected: index == selectedIndex)
                    .offset(y: CompletionPopoverLayout.rowPitch * CGFloat(index))
                    .id(index)
                    .accessibilityAction { accept(index) }
                    .onTapGesture {
                        accept(index)
                    }
                    .onHover { hovering in
                        if hovering {
                            select(index)
                        }
                    }
            }
        }
    }

    private func row(item: CompletionItem, index: Int, isSelected: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(MinkPalette.selection.color)
                    .frame(
                        width: CompletionPopoverLayout.width - 8,
                        height: CompletionPopoverLayout.selectedRowHeight
                    )
                    .offset(x: 4)
            }
            LspSymbolGlyph(
                completionKind: item.kind,
                width: 13,
                height: 13,
                tint: LspSymbolGlyph.tint(for: item.kind)
            )
            .offset(x: 10, y: 4)
            WorkbenchLabel(
                text: item.label,
                x: 30,
                y: 3,
                font: isSelected ? LspPopoverFonts.mono12Semibold : LspPopoverFonts.mono12Regular,
                color: MinkPalette.ink.color,
                width: 95,
                truncationMode: .tail
            )
            if let detail = item.importHint ?? item.detail {
                WorkbenchLabel(
                    text: detail,
                    x: 129,
                    y: 3,
                    font: LspPopoverFonts.ui12Regular,
                    color: MinkPalette.sub.color,
                    width: 75,
                    alignment: .trailing,
                    truncationMode: .tail
                )
            }
        }
        .frame(width: CompletionPopoverLayout.width, height: CompletionPopoverLayout.rowHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(for: item))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("editor.completion.row.\(index)")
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
