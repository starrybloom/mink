import AppKit
import MinkDesignSystem
import Observation
import SwiftUI

/// One open-document row displayed inside `WorkbenchDocumentChooserView`.
public struct DocumentChooserItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let fileName: String
    public let contextLabel: String
    public let iconKind: WorkspaceTreeIconKind
    public let isDirty: Bool
    public let isPinned: Bool

    public init(
        id: String,
        fileName: String,
        contextLabel: String,
        iconKind: WorkspaceTreeIconKind = .csharp,
        isDirty: Bool = false,
        isPinned: Bool = false
    ) {
        self.id = id
        self.fileName = fileName
        self.contextLabel = contextLabel
        self.iconKind = iconKind
        self.isDirty = isDirty
        self.isPinned = isPinned
    }

    /// Short compact leading badge text matching the Domain 13 chooser spec.
    public var leadingBadgeText: String {
        switch iconKind {
        case .csharp:
            return "C#"
        case .braces:
            return "{}"
        default:
            return "C#"
        }
    }
}

/// Filterable selection state for the Open Documents chooser popover.
/// Filtering narrows visible results without mutating or closing any open documents.
@Observable
@MainActor
public final class WorkbenchDocumentChooserState {
    public var items: [DocumentChooserItem]
    public var filterQuery: String = ""
    public var selectedDocumentId: String?
    public var activeDocumentId: String?

    public init(
        items: [DocumentChooserItem],
        activeDocumentId: String? = nil,
        selectedDocumentId: String? = nil,
        filterQuery: String = ""
    ) {
        self.items = items
        self.activeDocumentId = activeDocumentId
        self.selectedDocumentId = selectedDocumentId ?? activeDocumentId ?? items.first?.id
        self.filterQuery = filterQuery
    }

    /// Items matching `filterQuery` against either file name or context path.
    /// Does not modify `items` or close any open documents.
    public var filteredItems: [DocumentChooserItem] {
        let query = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return items }
        return items.filter { item in
            item.fileName.lowercased().contains(query)
                || item.contextLabel.lowercased().contains(query)
        }
    }

    public func moveSelection(delta: Int) {
        let visible = filteredItems
        guard !visible.isEmpty else {
            selectedDocumentId = nil
            return
        }
        guard let currentId = selectedDocumentId,
              let currentIndex = visible.firstIndex(where: { $0.id == currentId }) else {
            selectedDocumentId = visible[0].id
            return
        }
        let wrapped = (currentIndex + delta) % visible.count
        let nextIndex = (wrapped + visible.count) % visible.count
        selectedDocumentId = visible[nextIndex].id
    }

    public func commitSelection() -> String? {
        let visible = filteredItems
        guard !visible.isEmpty else { return nil }
        if let selectedDocumentId,
           visible.contains(where: { $0.id == selectedDocumentId }) {
            activeDocumentId = selectedDocumentId
            return selectedDocumentId
        }
        let fallback = visible[0].id
        selectedDocumentId = fallback
        activeDocumentId = fallback
        return fallback
    }

    /// First index of the visible row window for a fixed-height chooser list.
    /// Keeps the keyboard selection visible while every item remains reachable.
    public func windowStart(capacity: Int) -> Int {
        let visible = filteredItems
        guard capacity > 0, visible.count > capacity else { return 0 }
        let anchorIndex: Int
        if let selectedDocumentId,
           let index = visible.firstIndex(where: { $0.id == selectedDocumentId }) {
            anchorIndex = index
        } else {
            anchorIndex = 0
        }
        return min(max(0, anchorIndex - capacity / 2), visible.count - capacity)
    }

    /// The slice of filtered items visible in a viewport of `capacity` rows.
    public func visibleWindow(capacity: Int) -> [DocumentChooserItem] {
        let visible = filteredItems
        guard capacity > 0, visible.count > capacity else { return visible }
        let start = windowStart(capacity: capacity)
        return Array(visible[start..<(start + capacity)])
    }

    /// Restores the chooser highlight to the active document without switching
    /// documents (used when Escape dismisses the chooser).
    public func resetSelectionToActive() {
        if let activeDocumentId, items.contains(where: { $0.id == activeDocumentId }) {
            selectedDocumentId = activeDocumentId
        } else {
            selectedDocumentId = items.first?.id
        }
    }

    /// Canonical 9-item Domain 13 Open Documents chooser fixture (`OD5jI`/`HcKpj`).
    public static func makeHarborSampleState() -> WorkbenchDocumentChooserState {
        let items: [DocumentChooserItem] = [
            DocumentChooserItem(
                id: "Program.cs",
                fileName: "Program.cs",
                contextLabel: "Harbor.Api",
                iconKind: .csharp
            ),
            DocumentChooserItem(
                id: "Models/Order.cs",
                fileName: "Order.cs",
                contextLabel: "Models",
                iconKind: .csharp,
                isDirty: true
            ),
            DocumentChooserItem(
                id: "Contracts/Order.cs",
                fileName: "Order.cs",
                contextLabel: "Contracts",
                iconKind: .csharp
            ),
            DocumentChooserItem(
                id: "OrderService.cs",
                fileName: "OrderService.cs",
                contextLabel: "Services",
                iconKind: .csharp
            ),
            DocumentChooserItem(
                id: "Tests/Program.cs",
                fileName: "Program.cs",
                contextLabel: "Tests",
                iconKind: .csharp
            ),
            DocumentChooserItem(
                id: "User.cs",
                fileName: "User.cs",
                contextLabel: "Models",
                iconKind: .csharp
            ),
            DocumentChooserItem(
                id: "OrdersController.cs",
                fileName: "OrdersController.cs",
                contextLabel: "Controllers",
                iconKind: .csharp
            ),
            DocumentChooserItem(
                id: "OrderTests.cs",
                fileName: "OrderTests.cs",
                contextLabel: "Tests",
                iconKind: .csharp
            ),
            DocumentChooserItem(
                id: "appsettings.json",
                fileName: "appsettings.json",
                contextLabel: "Harbor.Api",
                iconKind: .braces
            ),
        ]
        return WorkbenchDocumentChooserState(
            items: items,
            activeDocumentId: "Models/Order.cs",
            selectedDocumentId: "Models/Order.cs"
        )
    }
}

/// 378x408 searchable Open Documents popover matching Board 07 (`gikGI`) and
/// Domain 13 (`OD5jI` / `HcKpj`).
@MainActor
public struct WorkbenchDocumentChooserView: View {
    @Bindable private var state: WorkbenchDocumentChooserState
    public let showsInitialFocusRing: Bool
    public let onSelectDocument: ((String) -> Void)?
    public let onDismiss: (() -> Void)?

    @FocusState private var isSearchFocused: Bool
    @State private var hoveredRowId: String?

    public static let width: CGFloat = 378
    public static let height: CGFloat = 408

    public init(
        state: WorkbenchDocumentChooserState,
        showsInitialFocusRing: Bool = true,
        onSelectDocument: ((String) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.state = state
        self.showsInitialFocusRing = showsInitialFocusRing
        self.onSelectDocument = onSelectDocument
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let visibleItems = state.filteredItems
        let showsFocusRing = showsInitialFocusRing || isSearchFocused
        let maximumVisibleRows = 9
        let usesWindowedRows = visibleItems.count > maximumVisibleRows

        ZStack(alignment: .topLeading) {
            // Card surface
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MinkPalette.controlFace.color)
                .frame(width: Self.width, height: Self.height)

            // Header
            WorkbenchLabel(
                text: "Open Documents",
                x: 16,
                y: 15,
                font: WorkbenchNSFonts.ui14Semibold,
                color: MinkPalette.ink.color
            )
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("workbench.chooser.title")

            WorkbenchLabel(
                text: "\(visibleItems.count)",
                x: 340,
                y: 15,
                font: WorkbenchNSFonts.ui13Regular,
                color: MinkPalette.ink.color
            )
            .accessibilityLabel("\(visibleItems.count) open documents")
            .accessibilityIdentifier("workbench.chooser.count")

            // Search focus ring + field
            if showsFocusRing {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(MinkPalette.link.color)
                    .frame(width: 352, height: 32)
                    .offset(x: 13, y: 45)
            }

            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.canvas.color)
                .frame(width: 348, height: 28)
                .offset(x: 15, y: 47)

            WorkbenchIcon(
                .search,
                x: 24,
                y: 53,
                width: 16,
                height: 16,
                tint: MinkPalette.sub.color
            )

            if state.filterQuery.isEmpty {
                WorkbenchLabel(
                    text: "Filter open files",
                    x: 50,
                    y: 53,
                    font: WorkbenchNSFonts.ui13Regular,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                .allowsHitTesting(false)
            }

            TextField("", text: $state.filterQuery)
                .textFieldStyle(.plain)
                .font(WorkbenchFonts.ui13Regular)
                .foregroundStyle(MinkPalette.ink.color)
                .focused($isSearchFocused)
                .onAppear {
                    if showsInitialFocusRing {
                        isSearchFocused = true
                    }
                }
                .onSubmit {
                    if let selectedId = state.commitSelection() {
                        onSelectDocument?(selectedId)
                    }
                }
                .onKeyPress(.downArrow) {
                    state.moveSelection(delta: 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    state.moveSelection(delta: -1)
                    return .handled
                }
                .onKeyPress(.escape) {
                    dismissChooser()
                    return .handled
                }
                .frame(width: 300, height: 18)
                .offset(x: 50, y: 52)
                .accessibilityLabel("Filter open files")
                .accessibilityIdentifier("workbench.chooser.filter")

            // Open document rows
            if visibleItems.isEmpty {
                WorkbenchLabel(
                    text: "No matching open documents",
                    x: 16,
                    y: 108,
                    font: WorkbenchNSFonts.ui13Regular,
                    color: MinkPalette.sub.color,
                    width: Self.width - 32,
                    alignment: .center
                )
                .accessibilityIdentifier("workbench.chooser.empty")
            } else if usesWindowedRows {
                let windowStart = state.windowStart(capacity: maximumVisibleRows)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        chooserRow(
                            item: item,
                            rowY: 7 + CGFloat(index - windowStart) * 34
                        )
                    }
                }
                .frame(
                    width: Self.width,
                    height: CGFloat(maximumVisibleRows) * 34 - 3,
                    alignment: .topLeading
                )
                .clipped()
                .offset(y: 89)
            } else {
                ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                    let rowY: CGFloat = 96 + CGFloat(index) * 34
                    chooserRow(item: item, rowY: rowY)
                }
            }
        }
        .frame(width: Self.width, height: Self.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onDisappear {
            state.resetSelectionToActive()
        }
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
        )
        .background(
            ChooserSoftShadow(
                shapeSize: CGSize(width: Self.width, height: Self.height),
                cornerRadius: 11,
                color: Color(lightHex: "#00000038", darkHex: "#00000038"),
                blurRadius: 12,
                offsetY: 8,
                padding: 48
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open Documents chooser")
        .accessibilityIdentifier("workbench.chooser.popover")
    }

    @ViewBuilder
    private func chooserRow(item: DocumentChooserItem, rowY: CGFloat) -> some View {
        let isSelected = state.selectedDocumentId == item.id
        let isHovered = hoveredRowId == item.id

        ZStack(alignment: .topLeading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.selection.color)
                    .frame(width: 360, height: 31)
                    .offset(x: 9, y: rowY - 7)
            } else if isHovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.hoverHighlightFill.color)
                    .frame(width: 360, height: 31)
                    .offset(x: 9, y: rowY - 7)
            }

            if isSelected || state.activeDocumentId == item.id {
                WorkbenchIcon(
                    .check,
                    x: 15,
                    y: rowY,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.link.color
                )
            }

            WorkbenchLabel(
                text: item.leadingBadgeText,
                x: 39,
                y: rowY,
                font: WorkbenchNSFonts.ui12Semibold,
                color: MinkPalette.pass.color,
                accessibilityHidden: true
            )

            WorkbenchLabel(
                text: item.fileName,
                x: 69,
                y: rowY,
                font: WorkbenchNSFonts.ui13Regular,
                color: MinkPalette.ink.color,
                accessibilityHidden: true
            )

            WorkbenchLabel(
                text: item.contextLabel,
                x: 230,
                y: rowY,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color,
                accessibilityHidden: true
            )

            if item.isPinned {
                WorkbenchIcon(
                    .pin,
                    x: 315,
                    y: rowY,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.link.color
                )
                .accessibilityHidden(true)
            }

            if item.isDirty {
                Circle()
                    .fill(MinkPalette.ink.color)
                    .frame(width: 8.5, height: 8.5)
                    .offset(x: 343.5, y: rowY + 2.5)
                    .accessibilityHidden(true)
            }

            Button {
                state.selectedDocumentId = item.id
                state.activeDocumentId = item.id
                onSelectDocument?(item.id)
            } label: {
                Color.clear
                    .frame(width: 360, height: 31)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 9, y: rowY - 7)
            .onHover { hovering in
                if hovering {
                    hoveredRowId = item.id
                } else if hoveredRowId == item.id {
                    hoveredRowId = nil
                }
            }
            .accessibilityLabel(rowAccessibilityLabel(for: item, isSelected: isSelected))
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.chooser.item.\(item.id)")
        }
    }

    private func rowAccessibilityLabel(for item: DocumentChooserItem, isSelected: Bool) -> String {
        var parts = [item.fileName, item.contextLabel]
        if item.isPinned {
            parts.append("pinned")
        }
        if item.isDirty {
            parts.append("unsaved changes")
        }
        if state.activeDocumentId == item.id {
            parts.append("active")
        }
        if isSelected {
            parts.append("selected")
        }
        return parts.joined(separator: ", ")
    }

    private func dismissChooser() {
        state.resetSelectionToActive()
        isSearchFocused = false
        onDismiss?()
    }
}

/// Renders a blurred rounded-rectangle drop shadow behind the chooser popover
/// using a `Canvas` blur filter, matching Pencil's `effect` spec without
/// SwiftUI `.shadow` Y-inversion under offscreen AppKit rendering.
private struct ChooserSoftShadow: View {
    let shapeSize: CGSize
    let cornerRadius: CGFloat
    let color: Color
    let blurRadius: CGFloat
    let offsetY: CGFloat
    let padding: CGFloat

    var body: some View {
        Canvas { context, _ in
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: blurRadius))
            let rect = CGRect(
                x: padding,
                y: padding + offsetY,
                width: shapeSize.width,
                height: shapeSize.height
            )
            shadowContext.fill(
                Path(roundedRect: rect, cornerRadius: cornerRadius),
                with: .color(color)
            )
        }
        .frame(
            width: shapeSize.width + padding * 2,
            height: shapeSize.height + padding * 2
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
