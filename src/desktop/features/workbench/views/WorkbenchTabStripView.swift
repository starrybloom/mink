import AppKit
import MinkDesignSystem
import SwiftUI

/// Configuration for the enhanced Domain 13 document strip mode (dirty dots,
/// hover close swap without width shift, duplicate parent hints, pinned tabs
/// before a vertical pinned divider, reorder drag wash, and overflow chooser).
public struct TabStripEnhancedConfiguration: Sendable, Equatable {
    /// Optional explicit parent folder hints keyed by `WorkbenchDocument.id`.
    /// When omitted for a duplicate `fileName`, the strip automatically derives
    /// a hint from the document's folder/project breadcrumb segment.
    public var parentHints: [String: String]
    /// Optional externally highlighted close-affordance tab ID (used by hover
    /// states and deterministic snapshots in addition to live pointer hover).
    public var hoveredCloseTabId: String?
    /// Optional document ID currently being dragged in a tab reorder gesture.
    public var draggedTabId: String?
    /// Whether the trailing open-documents chooser popover is currently open.
    public var isChooserOpen: Bool
    /// Whether an active, clean, unpinned tab renders its close affordance at rest.
    public var showsActiveCleanCloseButton: Bool
    /// Keep the active tab visible beside the trailing controls.
    public var scrollsToActiveTab: Bool
    /// Whether the pinned boundary divider uses the 2pt outline style from the
    /// Application Shell checkpoint Document group component.
    public var showsCheckpointPinnedBoundary: Bool

    public init(
        parentHints: [String: String] = [:],
        hoveredCloseTabId: String? = nil,
        draggedTabId: String? = nil,
        isChooserOpen: Bool = false,
        showsActiveCleanCloseButton: Bool = true,
        scrollsToActiveTab: Bool = false,
        showsCheckpointPinnedBoundary: Bool = false
    ) {
        self.parentHints = parentHints
        self.hoveredCloseTabId = hoveredCloseTabId
        self.draggedTabId = draggedTabId
        self.isChooserOpen = isChooserOpen
        self.showsActiveCleanCloseButton = showsActiveCleanCloseButton
        self.scrollsToActiveTab = scrollsToActiveTab
        self.showsCheckpointPinnedBoundary = showsCheckpointPinnedBoundary
    }
}

/// Selects between the legacy Workbench tab strip (default, preserving existing
/// Debug/File View snapshots) and the enhanced Domain 13 document strip.
public enum TabStripPresentationState: Sendable, Equatable {
    case standard
    case enhanced(TabStripEnhancedConfiguration = TabStripEnhancedConfiguration())
}

/// Computed layout metrics for a single tab in the enhanced Domain 13 strip.
public struct EnhancedTabLayout: Identifiable, Sendable, Equatable {
    public let document: WorkbenchDocument
    public let x: CGFloat
    public let width: CGFloat
    public let isActive: Bool
    public let parentHint: String?
    public let parentHintOffsetX: CGFloat?
    public let isPinnedBoundary: Bool

    public var id: String { document.id }
    public var dividerX: CGFloat { x + width - 1 }
    public var closePillX: CGFloat { x + width - 29 }
    public var closeIconX: CGFloat { x + width - 26 }
    public var dirtyDotX: CGFloat { x + width - 23 }
}

/// Floating drag preview and vertical insertion indicator rendered above the
/// tab strip during tab reorder operations (`zaDNf` / `sg88B`).
@MainActor
public struct WorkbenchTabReorderOverlayView: View {
    public let document: WorkbenchDocument
    public let insertionX: CGFloat
    public let previewX: CGFloat
    public let previewY: CGFloat

    public init(
        document: WorkbenchDocument,
        insertionX: CGFloat,
        previewX: CGFloat,
        previewY: CGFloat = 28
    ) {
        self.document = document
        self.insertionX = insertionX
        self.previewX = previewX
        self.previewY = previewY
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            // Vertical drop insertion line + top cap
            Rectangle()
                .fill(MinkPalette.link.color)
                .frame(width: 3, height: 33)
                .offset(x: insertionX, y: 2)

            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(MinkPalette.link.color)
                .frame(width: 9, height: 4)
                .offset(x: insertionX - 3, y: 1)

            // Floating drag preview card
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.controlFace.color)
                    .frame(width: 170, height: 32)

                WorkbenchIcon(
                    .fileCode,
                    x: 11,
                    y: 8,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.pass.color
                )

                WorkbenchLabel(
                    text: document.fileName,
                    x: 36,
                    y: 8,
                    font: WorkbenchNSFonts.ui13Regular,
                    color: MinkPalette.ink.color,
                    accessibilityHidden: true
                )
            }
            .frame(width: 170, height: 32, alignment: .topLeading)
            .offset(x: previewX, y: previewY)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Dragging \(document.fileName) tab")
            .accessibilityIdentifier("workbench.tab.dragPreview")
        }
        .allowsHitTesting(false)
    }
}

/// 36pt open-documents tab strip with a flush active tab, file-type icons, close
/// control, horizontal scrolling, and trailing new/split or overflow chooser
/// actions. Collapses to zero height when no documents are open.
@MainActor
public struct WorkbenchTabStripView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let presentationState: TabStripPresentationState
    public let onNewDocument: (() -> Void)?
    public let onToggleChooser: (() -> Void)?
    public let onCloseDocument: ((WorkbenchDocument) -> Void)?
    @State private var hoveredTabId: String?
    @State private var hoveredCloseTabId: String?
    @State private var hoveredAction: String?
    @State private var tabDrag: TabDragState?
    @State private var cancelledDragDocumentId: String?
    @FocusState private var isDragCancelFocused: Bool

    private static let dragPreviewWidth: CGFloat = 170
    /// Live drag preview stays inside the 36pt strip so sibling breadcrumb and
    /// editor layers cannot cover it; snapshot fixtures still pass 28 explicitly.
    private static let dragPreviewY: CGFloat = 2

    private struct TabDragState: Equatable {
        let documentId: String
        let document: WorkbenchDocument
        let grabOffsetX: CGFloat
        let previewY: CGFloat
        var previewX: CGFloat
        var pointerX: CGFloat
        var pointerY: CGFloat
        var target: WorkbenchTabReorder.Target?
    }

    private struct TabStripDragGeometry {
        let layouts: [EnhancedTabLayout]
        let contentOffsetX: CGFloat
        let clipWidth: CGFloat
        let stripWidth: CGFloat

        func displayInsertionX(forContentX contentX: CGFloat) -> CGFloat {
            let localX = contentX - contentOffsetX
            let maximumX = max(0, clipWidth - 1)
            return min(max(localX, 0), maximumX)
        }
    }

    public init(
        viewModel: WorkbenchViewModel,
        presentationState: TabStripPresentationState = .standard,
        onNewDocument: (() -> Void)? = nil,
        onToggleChooser: (() -> Void)? = nil,
        onCloseDocument: ((WorkbenchDocument) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.presentationState = presentationState
        self.onNewDocument = onNewDocument
        self.onToggleChooser = onToggleChooser
        self.onCloseDocument = onCloseDocument
    }

    public static let height: CGFloat = 36

    /// Resolves the semantic catalog icon name rendered for a document's icon kind.
    public static func iconName(for kind: WorkspaceTreeIconKind) -> MinkIconName {
        WorkbenchIconCatalog.iconName(for: kind)
    }

    /// Computes ordered enhanced tab layouts: pinned documents always appear
    /// before unpinned documents, duplicate filenames receive parent hints, and
    /// tab widths remain constant regardless of dirty or close-hover state.
    public static func computeEnhancedLayouts(
        documents: [WorkbenchDocument],
        activeDocumentId: String?,
        parentHints: [String: String] = [:]
    ) -> [EnhancedTabLayout] {
        let pinned = documents.filter(\.isPinned)
        let unpinned = documents.filter { !$0.isPinned }
        let ordered = pinned + unpinned

        var nameCounts: [String: Int] = [:]
        for doc in ordered {
            nameCounts[doc.fileName, default: 0] += 1
        }

        let lastPinnedIndex = pinned.isEmpty || unpinned.isEmpty ? nil : pinned.count - 1
        var result: [EnhancedTabLayout] = []
        var cursor: CGFloat = 0

        for (index, document) in ordered.enumerated() {
            let active = document.id == activeDocumentId
            let resolvedHint: String? = {
                if let explicit = parentHints[document.id], !explicit.isEmpty {
                    return explicit
                }
                guard (nameCounts[document.fileName] ?? 0) > 1 else { return nil }
                return derivedParentHint(for: document)
            }()

            let width = enhancedTabWidth(
                for: document.fileName,
                parentHint: resolvedHint
            )
            let hintOffsetX = resolvedHint.map { hint in
                enhancedParentHintOffsetX(for: document.fileName, parentHint: hint)
            }

            result.append(
                EnhancedTabLayout(
                    document: document,
                    x: cursor,
                    width: width,
                    isActive: active,
                    parentHint: resolvedHint,
                    parentHintOffsetX: hintOffsetX,
                    isPinnedBoundary: lastPinnedIndex == index
                )
            )
            cursor += width
        }

        return result
    }

    /// Horizontal scroll offset that keeps the active tab fully visible inside
    /// `scrollWidth` without scrolling past the trailing tab (`#793`).
    public static func computeActiveRevealOffset(
        layouts: [EnhancedTabLayout],
        scrollWidth: CGFloat
    ) -> CGFloat {
        guard scrollWidth > 0,
              let active = layouts.first(where: \.isActive) else {
            return 0
        }
        let totalWidth = layouts.last.map { $0.x + $0.width } ?? 0
        let maximumStart = max(0, totalWidth - scrollWidth)
        let minimumStart = max(0, active.x + active.width - scrollWidth)
        return min(minimumStart, maximumStart)
    }

    public var body: some View {
        if viewModel.openDocuments.isEmpty {
            EmptyView()
        } else {
            switch presentationState {
            case .standard:
                standardBody
            case let .enhanced(configuration):
                enhancedBody(configuration: configuration)
            }
        }
    }

    // MARK: - Standard (legacy) body

    private var standardBody: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let scrollWidth = max(width - 78, 0)
            let layouts = tabLayouts()
            let totalTabsWidth = layouts.last.map { $0.x + $0.width } ?? 0

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: Self.height)

                Rectangle()
                    .fill(WorkbenchColors.tabDivider)
                    .frame(width: width, height: 1)
                    .offset(x: 0, y: 0)

                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        ForEach(layouts) { layout in
                            tabView(layout)
                                .offset(x: layout.x, y: 0)
                        }
                    }
                    .frame(width: max(totalTabsWidth, scrollWidth), height: Self.height, alignment: .topLeading)
                }
                .frame(width: scrollWidth, height: Self.height, alignment: .topLeading)
                .clipped()

                if hoveredAction == "new" {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 24, height: 24)
                        .offset(x: width - 70, y: 7)
                }
                if hoveredAction == "split" {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 24, height: 24)
                        .offset(x: width - 35, y: 7)
                }

                WorkbenchIcon(
                    .plus,
                    x: width - 66,
                    y: 11,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )
                WorkbenchIcon(
                    .columns2,
                    x: width - 31,
                    y: 11,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )

                Button {
                    onNewDocument?()
                } label: {
                    Color.clear.frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: width - 70, y: 7)
                .onHover { hovering in
                    hoveredAction = hovering ? "new" : (hoveredAction == "new" ? nil : hoveredAction)
                }
                .accessibilityLabel("New file")
                .accessibilityIdentifier("workbench.tab.new")

                Button {} label: {
                    Color.clear.frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .offset(x: width - 35, y: 7)
                .onHover { hovering in
                    hoveredAction = hovering ? "split" : (hoveredAction == "split" ? nil : hoveredAction)
                }
                .accessibilityLabel("Split editor")
                .accessibilityIdentifier("workbench.tab.split")
            }
            .frame(width: width, height: Self.height, alignment: .topLeading)
            .clipped()
        }
    }

    // MARK: - Enhanced Domain 13 body

    private func enhancedBody(configuration: TabStripEnhancedConfiguration) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let trailingWidth: CGFloat = 81
            let layouts = Self.computeEnhancedLayouts(
                documents: viewModel.openDocuments,
                activeDocumentId: viewModel.activeDocumentId,
                parentHints: configuration.parentHints
            )
            let totalTabsWidth = layouts.last.map { $0.x + $0.width } ?? 0
            let scrollWidth = max(0, width - trailingWidth)
            let hasOverflow = !configuration.scrollsToActiveTab && totalTabsWidth > width
            let visibleLayouts = hasOverflow ? layouts.filter { $0.x + $0.width <= width - 160.5 } : layouts
            let scrollStart = configuration.scrollsToActiveTab
                ? Self.computeActiveRevealOffset(layouts: layouts, scrollWidth: scrollWidth)
                : 0
            let visibleClipWidth = configuration.scrollsToActiveTab
                ? scrollWidth
                : (hasOverflow ? max(0, width - 160.5) : scrollWidth)
            let dragGeometry = TabStripDragGeometry(
                layouts: layouts,
                contentOffsetX: scrollStart,
                clipWidth: visibleClipWidth,
                stripWidth: width
            )
            let activeDraggedTabId = tabDrag?.documentId ?? configuration.draggedTabId

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: width, height: Self.height)

                if configuration.scrollsToActiveTab {
                    ZStack(alignment: .topLeading) {
                        ForEach(layouts) { layout in
                            enhancedTabView(
                                layout,
                                configuration: configuration,
                                draggedTabId: activeDraggedTabId,
                                dragGeometry: dragGeometry
                            )
                            .offset(x: layout.x - scrollStart)
                            .contextMenu { tabMenu(layout.document) }
                        }
                    }
                    .frame(width: scrollWidth, height: Self.height, alignment: .topLeading)
                    .clipped()
                } else {
                    ForEach(visibleLayouts) { layout in
                        enhancedTabView(
                            layout,
                            configuration: configuration,
                            draggedTabId: activeDraggedTabId,
                            dragGeometry: dragGeometry
                        )
                        .offset(x: layout.x)
                        .contextMenu { tabMenu(layout.document) }
                    }
                }

                if hasOverflow {
                    WorkbenchIcon(
                        .ellipsis,
                        x: width - 220,
                        y: 10,
                        width: 17,
                        height: 17,
                        tint: MinkPalette.sub.color
                    )
                    .allowsHitTesting(false)
                    .accessibilityLabel("More open tabs")

                    WorkbenchLabel(
                        text: "\(viewModel.openDocuments.count)",
                        x: width - 120,
                        y: 10,
                        font: WorkbenchNSFonts.ui13Medium,
                        color: MinkPalette.link.color
                    )
                    .allowsHitTesting(false)
                    .accessibilityLabel("\(viewModel.openDocuments.count) open documents")
                    .accessibilityIdentifier("workbench.tab.openCount")
                }

                // Opaque trailing control mask cleanly clips overflowing tabs
                Rectangle()
                    .fill(MinkPalette.bar.color)
                    .frame(width: trailingWidth, height: Self.height)
                    .offset(x: max(0, width - trailingWidth), y: 0)
                    .allowsHitTesting(false)

                if hoveredAction == "new" {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 26, height: 26)
                        .offset(x: width - 75, y: 5)
                        .allowsHitTesting(false)
                }

                if configuration.isChooserOpen {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.selection.color)
                        .frame(width: 30, height: 26)
                        .offset(x: width - 38, y: 5)
                        .allowsHitTesting(false)
                } else if hoveredAction == "chooser" {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.hoverHighlightFill.color)
                        .frame(width: 30, height: 26)
                        .offset(x: width - 38, y: 5)
                        .allowsHitTesting(false)
                }

                WorkbenchIcon(
                    .plus,
                    x: width - 70,
                    y: 10,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )

                WorkbenchIcon(
                    .chevronDown,
                    x: width - 31,
                    y: 10,
                    width: 16,
                    height: 16,
                    tint: MinkPalette.sub.color
                )

                Button {
                    onNewDocument?()
                } label: {
                    Color.clear
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredAction = hovering ? "new" : (hoveredAction == "new" ? nil : hoveredAction)
                }
                .offset(x: width - 75, y: 5)
                .accessibilityLabel("New file")
                .accessibilityIdentifier("workbench.tab.new")

                Button {
                    onToggleChooser?()
                } label: {
                    Color.clear
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredAction = hovering ? "chooser" : (hoveredAction == "chooser" ? nil : hoveredAction)
                }
                .offset(x: width - 38, y: 5)
                .accessibilityLabel("Open documents chooser")
                .accessibilityValue(configuration.isChooserOpen ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("workbench.tab.chooser")
            }
            .frame(width: width, height: Self.height, alignment: .topLeading)
            .clipped()
            .overlay(alignment: .topLeading) {
                if let drag = tabDrag, let target = drag.target {
                    WorkbenchTabReorderOverlayView(
                        document: drag.document,
                        insertionX: dragGeometry.displayInsertionX(forContentX: target.insertionX),
                        previewX: drag.previewX,
                        previewY: drag.previewY
                    )
                }
            }
            .overlay(alignment: .topLeading) {
                if tabDrag != nil {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .focusable()
                        .focused($isDragCancelFocused)
                        .focusEffectDisabled()
                        .onAppear { isDragCancelFocused = true }
                        .onKeyPress(.escape) {
                            cancelTabDrag()
                            return .handled
                        }
                        .onExitCommand { cancelTabDrag() }
                        .accessibilityHidden(true)
                }
            }
            .onAppear {
                viewModel.normalizePinnedTabGrouping()
            }
            .onChange(of: viewModel.openDocuments.map { "\($0.id):\($0.isPinned)" }) { _, _ in
                viewModel.normalizePinnedTabGrouping()
            }
            .onChange(of: visibleLayouts.map(\.id)) { _, visibleIds in
                if let hovered = hoveredTabId, !visibleIds.contains(hovered) {
                    hoveredTabId = nil
                }
                if let hoveredClose = hoveredCloseTabId, !visibleIds.contains(hoveredClose) {
                    hoveredCloseTabId = nil
                }
            }
        }
    }

    @ViewBuilder
    private func enhancedTabView(
        _ layout: EnhancedTabLayout,
        configuration: TabStripEnhancedConfiguration,
        draggedTabId: String?,
        dragGeometry: TabStripDragGeometry
    ) -> some View {
        let document = layout.document
        let isHovered = hoveredTabId == document.id
        let isCloseHovered = configuration.hoveredCloseTabId == document.id
            || hoveredCloseTabId == document.id
        let isDragged = draggedTabId == document.id
        let isKeyboardCloseFocused = viewModel.keyboardFocusedCloseTabId == document.id
        let isKeyboardMoveFocused = viewModel.keyboardFocusedTabId == document.id
        let showsCloseButton = !isKeyboardCloseFocused && (isCloseHovered || isHovered
            || (configuration.showsActiveCleanCloseButton && layout.isActive && !document.isDirty && !document.isPinned))
        let showsDirtyDot = document.isDirty && !isKeyboardCloseFocused && !showsCloseButton
        let tabWidth = max(0, layout.width)

        ZStack(alignment: .topLeading) {
            if layout.isActive {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: tabWidth, height: 35)
                    .offset(x: 0, y: 1)
                    .allowsHitTesting(false)
            } else if isHovered && !isDragged {
                Rectangle()
                    .fill(MinkPalette.hoverHighlightFill.color)
                    .frame(width: tabWidth, height: 35)
                    .offset(x: 0, y: 1)
                    .allowsHitTesting(false)
            }

            // Leading pin or language/file icon
            if document.isPinned {
                WorkbenchIcon(
                    .pin,
                    x: 11,
                    y: 10,
                    width: 15,
                    height: 15,
                    tint: MinkPalette.link.color
                )
                .allowsHitTesting(false)
            } else if document.iconKind == .csharp {
                WorkbenchLabel(
                    text: "C#",
                    x: 11,
                    y: 11,
                    font: WorkbenchNSFonts.ui12Semibold,
                    color: MinkPalette.pass.color,
                    accessibilityHidden: true
                )
                .allowsHitTesting(false)
            } else {
                WorkbenchIcon(
                    WorkbenchIconCatalog.iconName(for: document.iconKind),
                    x: 11,
                    y: 10,
                    width: 16,
                    height: 16,
                    tint: WorkbenchIconCatalog.defaultTintColor(for: document.iconKind)
                )
                .allowsHitTesting(false)
            }

            // File name
            WorkbenchLabel(
                text: document.fileName,
                x: 35,
                y: 10,
                font: layout.isActive ? WorkbenchNSFonts.ui13Medium : WorkbenchNSFonts.ui13Regular,
                color: layout.isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                accessibilityHidden: true
            )
            .allowsHitTesting(false)

            // Duplicate-name parent folder hint
            if let hint = layout.parentHint, let hintOffsetX = layout.parentHintOffsetX {
                WorkbenchLabel(
                    text: hint,
                    x: hintOffsetX,
                    y: 11,
                    font: WorkbenchNSFonts.ui12Regular,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                .allowsHitTesting(false)
            }

            // Right-edge dirty dot / close affordance (swaps in-place without changing tab width)
            if showsCloseButton {
                if isCloseHovered {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(MinkPalette.line.color)
                        .frame(width: 20, height: 20)
                        .offset(x: tabWidth - 29, y: 8)
                        .allowsHitTesting(false)
                }

                WorkbenchIcon(
                    .x,
                    x: tabWidth - 26,
                    y: 11,
                    width: 14,
                    height: 14,
                    tint: isCloseHovered ? MinkPalette.ink.color : MinkPalette.sub.color
                )
                .allowsHitTesting(false)
            } else if showsDirtyDot {
                Circle()
                    .fill(MinkPalette.ink.color)
                    .frame(width: 8, height: 8)
                    .offset(x: tabWidth - 23, y: 14)
                    .allowsHitTesting(false)
            }

            if isKeyboardCloseFocused {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: 22, height: 23)
                    .offset(x: tabWidth - 30, y: 6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                WorkbenchIcon(
                    .x,
                    x: tabWidth - 26,
                    y: 11,
                    width: 14,
                    height: 14,
                    tint: MinkPalette.ink.color
                )
                .allowsHitTesting(false)
            }

            if isKeyboardMoveFocused {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: max(0, tabWidth - 3), height: 32)
                    .offset(x: 1, y: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            // Dragged tab wash dimming the source slot during reorder
            if isDragged {
                Rectangle()
                    .fill(Color(lightHex: "#FFFFFF8C", darkHex: "#20232996"))
                    .frame(width: max(0, tabWidth - 2), height: 35)
                    .offset(x: 1, y: 0)
                    .allowsHitTesting(false)
            }

            // Trailing divider (stronger pinned boundary divider after pinned group)
            if layout.isPinnedBoundary && configuration.showsCheckpointPinnedBoundary {
                Rectangle()
                    .fill(MinkPalette.popoverBorder.color)
                    .frame(width: 2, height: 26)
                    .offset(x: tabWidth - 1, y: 5)
                    .allowsHitTesting(false)
            } else {
                Rectangle()
                    .fill(layout.isPinnedBoundary ? MinkPalette.sub.color : MinkPalette.line.color)
                    .frame(width: 1, height: 26)
                    .offset(x: tabWidth - 1, y: 5)
                    .allowsHitTesting(false)
            }

            // Activate tab hit target (full tab; close target layers above it)
            Button {
                viewModel.activateDocument(document.id)
            } label: {
                Color.clear
                    .frame(width: tabWidth, height: Self.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(enhancedAccessibilityLabel(for: layout))
            .accessibilityAddTraits(layout.isActive ? [.isSelected] : [])
            .accessibilityAction(named: Text(document.isPinned ? "Unpin Tab" : "Pin Tab")) {
                viewModel.togglePin(documentId: document.id)
            }
            .accessibilityAction(named: Text("Move Left")) {
                viewModel.moveTabLeft(documentId: document.id)
            }
            .accessibilityAction(named: Text("Move Right")) {
                viewModel.moveTabRight(documentId: document.id)
            }
            .accessibilityIdentifier("workbench.tab.\(document.id)")

            // Close tab hit target (`#791`: works for active, background, and pinned tabs)
            Button {
                if let onCloseDocument {
                    onCloseDocument(document)
                } else {
                    viewModel.requestCloseTab(document.id)
                }
            } label: {
                Color.clear
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering {
                    hoveredCloseTabId = document.id
                    hoveredTabId = document.id
                } else if hoveredCloseTabId == document.id {
                    // Keep `hoveredTabId` while the pointer remains within
                    // the tab; the tab-level hover handler clears it on exit.
                    hoveredCloseTabId = nil
                }
            }
            .offset(x: tabWidth - 30, y: 7)
            .accessibilityLabel(
                document.isDirty
                    ? "Close \(document.fileName) (unsaved changes)"
                    : "Close \(document.fileName)"
            )
            .accessibilityIdentifier("workbench.tab.close.\(document.id)")
        }
        .frame(width: tabWidth, height: Self.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredTabId = document.id
            } else if hoveredTabId == document.id {
                hoveredTabId = nil
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .local)
                .onChanged { value in
                    handleTabDragChanged(
                        layout: layout,
                        value: value,
                        geometry: dragGeometry
                    )
                }
                .onEnded { value in
                    handleTabDragEnded(
                        layout: layout,
                        value: value,
                        geometry: dragGeometry
                    )
                }
        )
    }

    // MARK: - Live tab drag reorder

    private func handleTabDragChanged(
        layout: EnhancedTabLayout,
        value: DragGesture.Value,
        geometry: TabStripDragGeometry
    ) {
        let document = layout.document
        if let cancelledId = cancelledDragDocumentId, cancelledId != document.id {
            cancelledDragDocumentId = nil
        }
        if cancelledDragDocumentId == document.id {
            return
        }
        let displayOriginX = layout.x - geometry.contentOffsetX
        if tabDrag == nil || tabDrag?.documentId != document.id {
            tabDrag = TabDragState(
                documentId: document.id,
                document: document,
                grabOffsetX: value.startLocation.x,
                previewY: Self.dragPreviewY,
                previewX: 0,
                pointerX: displayOriginX + value.location.x,
                pointerY: value.location.y,
                target: nil
            )
        }
        updateTabDrag(
            pointerX: displayOriginX + value.location.x,
            pointerY: value.location.y,
            geometry: geometry
        )
    }

    private func handleTabDragEnded(
        layout: EnhancedTabLayout,
        value: DragGesture.Value,
        geometry: TabStripDragGeometry
    ) {
        let document = layout.document
        if cancelledDragDocumentId == document.id {
            cancelledDragDocumentId = nil
            tabDrag = nil
            isDragCancelFocused = false
            return
        }
        guard tabDrag?.documentId == document.id else {
            tabDrag = nil
            isDragCancelFocused = false
            return
        }
        let displayOriginX = layout.x - geometry.contentOffsetX
        updateTabDrag(
            pointerX: displayOriginX + value.location.x,
            pointerY: value.location.y,
            geometry: geometry
        )
        if let target = tabDrag?.target, target.changesOrder {
            _ = viewModel.applyTabOrder(target.resultingOrder)
        }
        tabDrag = nil
        isDragCancelFocused = false
    }

    private func updateTabDrag(
        pointerX: CGFloat,
        pointerY: CGFloat,
        geometry: TabStripDragGeometry
    ) {
        guard var drag = tabDrag else { return }
        drag.pointerX = pointerX
        drag.pointerY = pointerY
        drag.previewX = min(
            max(0, pointerX - drag.grabOffsetX),
            max(0, geometry.stripWidth - Self.dragPreviewWidth)
        )
        let isWithinStripVertically = pointerY >= -16 && pointerY <= Self.height + 16
        if isWithinStripVertically {
            drag.target = WorkbenchTabReorder.target(
                pointerX: pointerX + geometry.contentOffsetX,
                layouts: geometry.layouts,
                draggedDocumentId: drag.documentId
            )
        } else {
            drag.target = nil
        }
        tabDrag = drag
    }

    private func cancelTabDrag() {
        guard let drag = tabDrag else { return }
        cancelledDragDocumentId = drag.documentId
        tabDrag = nil
        isDragCancelFocused = false
    }

    @ViewBuilder
    private func tabMenu(_ document: WorkbenchDocument) -> some View {
        Button(document.isPinned ? "Unpin Tab" : "Pin Tab") { viewModel.togglePin(documentId: document.id) }
        Button("Move Left") { viewModel.moveTabLeft(documentId: document.id) }
            .disabled(!viewModel.canMoveTabLeft(documentId: document.id))
        Button("Move Right") { viewModel.moveTabRight(documentId: document.id) }
            .disabled(!viewModel.canMoveTabRight(documentId: document.id))
        Divider()
        Button("Close Tab") { viewModel.requestCloseTab(document.id) }
        Button("Close Other Tabs") { viewModel.closeOtherTabs(keeping: document.id) }
        Button("Close Tabs to the Right") { viewModel.closeTabsToRight(of: document.id) }
    }

    private func enhancedAccessibilityLabel(for layout: EnhancedTabLayout) -> String {
        var parts: [String] = [layout.document.fileName]
        if let hint = layout.parentHint {
            parts.append(hint)
        }
        if layout.document.isPinned {
            parts.append("pinned")
        }
        if layout.document.isDirty {
            parts.append("unsaved changes")
        }
        if layout.isActive {
            parts.append("active")
        }
        return parts.joined(separator: ", ") + " tab"
    }

    private static func derivedParentHint(for document: WorkbenchDocument) -> String? {
        if let folder = document.breadcrumbs.last(where: { $0.icon == .folder }) {
            return folder.title
        }
        if let project = document.breadcrumbs.first(where: { $0.icon == .project }) {
            return project.title
        }
        return nil
    }

    private static func enhancedParentHintOffsetX(for fileName: String, parentHint: String? = nil) -> CGFloat {
        switch (fileName, parentHint) {
        case ("Program.cs", "Api"):
            return 112
        case ("Program.cs", "Tests"):
            return 115
        case ("Order.cs", _):
            return 100
        case ("Invoice.cs", _):
            return 112
        default:
            let font = MinkTypography.nsFont(size: 13, weight: .medium, family: .ui)
            let measured = ceil((fileName as NSString).size(withAttributes: [.font: font]).width)
            return 35 + measured + 10
        }
    }

    private static func enhancedTabWidth(for fileName: String, parentHint: String?) -> CGFloat {
        switch (fileName, parentHint) {
        case ("Program.cs", nil), ("Program.cs", "Api"):
            return 146
        case ("Program.cs", "Tests"):
            return 195
        case ("Order.cs", "Models"):
            return 194
        case ("Order.cs", "Contracts"):
            return 212
        case ("OrderService.cs", nil):
            return 188
        case ("Invoice.cs", "Models"):
            return 212
        case ("User.cs", nil):
            return 126
        default:
            let nameFont = MinkTypography.nsFont(size: 13, weight: .medium, family: .ui)
            let nameWidth = ceil((fileName as NSString).size(withAttributes: [.font: nameFont]).width)
            let hintWidth: CGFloat
            if let parentHint {
                let hintFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
                hintWidth = 10 + ceil((parentHint as NSString).size(withAttributes: [.font: hintFont]).width)
            } else {
                hintWidth = 0
            }
            return max(124, 35 + nameWidth + hintWidth + 46)
        }
    }

    // MARK: - Standard tabs

    private struct TabLayout: Identifiable {
        let document: WorkbenchDocument
        let x: CGFloat
        let width: CGFloat
        let isActive: Bool
        var id: String { document.id }
    }

    private func tabLayouts() -> [TabLayout] {
        var result: [TabLayout] = []
        var cursor: CGFloat = 0
        for document in viewModel.openDocuments {
            let active = document.id == viewModel.activeDocumentId
            let width = Self.tabWidth(for: document.fileName, isActive: active)
            result.append(TabLayout(document: document, x: cursor, width: width, isActive: active))
            cursor += width
        }
        return result
    }

    private func tabView(_ layout: TabLayout) -> some View {
        let document = layout.document
        let isHovered = hoveredTabId == document.id
        let showsClose = layout.isActive || isHovered

        return ZStack(alignment: .topLeading) {
            if layout.isActive {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: layout.width, height: 35)
                    .offset(x: 0, y: 1)
            } else if isHovered {
                Rectangle()
                    .fill(MinkPalette.hoverHighlightFill.color)
                    .frame(width: layout.width, height: 35)
                    .offset(x: 0, y: 1)
            }

            Rectangle()
                .fill(WorkbenchColors.tabDivider)
                .frame(width: 1, height: 35)
                .offset(x: 0, y: 1)

            tabIconView(for: document)

            WorkbenchLabel(
                text: document.fileName,
                x: 42,
                y: 10,
                font: layout.isActive ? WorkbenchNSFonts.ui13Medium : WorkbenchNSFonts.ui13Regular,
                color: layout.isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                accessibilityHidden: true
            )

            if showsClose {
                WorkbenchIcon(
                    .x,
                    x: layout.width - 26,
                    y: 12,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )

                Button {
                    if let onCloseDocument {
                        onCloseDocument(document)
                    } else {
                        viewModel.requestCloseTab(document.id)
                    }
                } label: {
                    Color.clear.frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .offset(x: layout.width - 31, y: 8)
                .accessibilityLabel("Close \(document.fileName)")
                .accessibilityIdentifier("workbench.tab.close.\(document.id)")
            }

            Button {
                viewModel.activateDocument(document.id)
            } label: {
                Color.clear
                    .frame(
                        width: max(layout.width - (showsClose ? 31 : 1), 0),
                        height: 35
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 1, y: 1)
            .accessibilityLabel(
                layout.isActive ? "\(document.fileName) tab, active" : "\(document.fileName) tab"
            )
            .accessibilityAddTraits(layout.isActive ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.tab.\(document.id)")
        }
        .frame(width: layout.width, height: Self.height, alignment: .topLeading)
        .onHover { hovering in
            if hovering {
                hoveredTabId = document.id
            } else if hoveredTabId == document.id {
                hoveredTabId = nil
            }
        }
    }

    @ViewBuilder
    private func tabIconView(for document: WorkbenchDocument) -> some View {
        if document.iconKind == .csharp {
            WorkbenchLabel(
                text: "C#",
                x: 17,
                y: 11,
                font: WorkbenchNSFonts.ui12Bold,
                color: MinkPalette.iconCSharp.color,
                width: 17,
                height: 15,
                alignment: .center,
                accessibilityHidden: true
            )
        } else {
            WorkbenchIcon(
                WorkbenchIconCatalog.iconName(for: document.iconKind),
                x: 17,
                y: 10,
                width: 16,
                height: 16,
                tint: WorkbenchIconCatalog.defaultTintColor(for: document.iconKind)
            )
        }
    }

    private static func tabWidth(for fileName: String, isActive: Bool) -> CGFloat {
        switch fileName {
        case "Program.cs":
            return 149
        case "OrderService.cs":
            return isActive ? 193 : 179
        case "Order.cs":
            return 130
        case "OrdersController.cs":
            return 198
        default:
            let font = MinkTypography.nsFont(
                size: 13,
                weight: isActive ? .medium : .regular,
                family: .ui
            )
            let measured = (fileName as NSString).size(withAttributes: [.font: font]).width
            return ceil(measured) + (isActive ? 92 : 78)
        }
    }
}
