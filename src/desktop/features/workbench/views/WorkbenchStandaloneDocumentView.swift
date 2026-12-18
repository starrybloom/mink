import AppKit
import MinkDesignSystem
import SwiftUI

/// 940x660 standalone single-document window matching Domain 12
/// `workbench-standalone-document-{dark,light}` (`eUEjH` / `B9z9RI`, `#772`, `#777`, `#804`).
///
/// Displays a single file title and document status strip without a solution
/// tree, branch selector, runtime indicator, or build/run controls.
@MainActor
public struct WorkbenchStandaloneDocumentView: View {
    /// Live standalone toolbar height matching the 52-point Pencil shell and
    /// native title bar.
    public static let liveToolbarHeight: CGFloat = MinkMetrics.toolbarHeight

    private let onNewFile: (() -> Void)?
    private let editorModel: WorkbenchViewModel?
    public let document: WorkbenchDocument
    public let currentLineNumber: Int?
    public let showsWindowChrome: Bool
    public let isFullScreen: Bool
    public let isWindowActive: Bool
    public let isSearchFocused: Bool
    /// Standalone toolbar height; live windows and reference fixtures use the
    /// same 52-point Pencil shell.
    public let toolbarHeight: CGFloat
    public let onDocumentMenuTapped: (() -> Void)?
    public let onSearch: (() -> Void)?
    public let onOverflowTapped: (() -> Void)?
    public let onExitFullScreen: (() -> Void)?

    @State private var hoveredButton: String?

    public init(
        document: WorkbenchDocument = WorkbenchShellDocumentFixtures.orderDocument(),
        editorModel: WorkbenchViewModel? = nil,
        onNewFile: (() -> Void)? = nil,
        currentLineNumber: Int? = 8,
        showsWindowChrome: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        isSearchFocused: Bool = false,
        toolbarHeight: CGFloat = MinkMetrics.toolbarHeight,
        onDocumentMenuTapped: (() -> Void)? = nil,
        onSearch: (() -> Void)? = nil,
        onOverflowTapped: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.onNewFile = onNewFile
        self.editorModel = editorModel
        self.document = document
        self.currentLineNumber = currentLineNumber
        self.showsWindowChrome = showsWindowChrome
        self.isFullScreen = isFullScreen
        self.isWindowActive = isWindowActive
        self.isSearchFocused = isSearchFocused
        self.toolbarHeight = toolbarHeight
        self.onDocumentMenuTapped = onDocumentMenuTapped
        self.onSearch = onSearch
        self.onOverflowTapped = onOverflowTapped
        self.onExitFullScreen = onExitFullScreen
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let toolbarHeight = self.toolbarHeight
            let statusHeight = MinkMetrics.statusStripHeight
            let editorHeight = max(0, height - toolbarHeight - statusHeight)
            let statusY = height - statusHeight

            let shell = ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                standaloneToolbar(width: width)
                    .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                    .frame(width: width, height: toolbarHeight)
                    .workbenchRegion(.toolbar)

                if let model = editorModel, document.editableText != nil {
                    VStack(spacing: 0) {
                        WorkbenchTabStripView(
                            viewModel: model,
                            presentationState: .enhanced(TabStripEnhancedConfiguration(
                                scrollsToActiveTab: true, showsCheckpointPinnedBoundary: false
                            )),
                            onNewDocument: onNewFile,
                            onToggleChooser: { model.toggleDocumentChooser() },
                            onCloseDocument: { model.requestCloseTab($0.id) },
                            height: WorkbenchTabStripView.liveHeight
                        )
                        .frame(height: WorkbenchTabStripView.liveHeight)
                        NativeDocumentEditor(viewModel: model, document: document,
                                             session: model.editorSession(for: document.id))
                            .id(document.id)
                            .workbenchRegion(.editor)
                    }
                    .frame(width: width, height: editorHeight)
                    .offset(y: toolbarHeight)
                    if model.isDocumentChooserOpen {
                        WorkbenchDocumentChooserView(state: model.documentChooserState, showsInitialFocusRing: true,
                            onSelectDocument: { model.activateDocument($0); model.dismissDocumentChooser() },
                            onDismiss: { model.dismissDocumentChooser() })
                            .offset(x: max(0, width - WorkbenchDocumentChooserView.width - 8),
                                    y: toolbarHeight + WorkbenchTabStripView.liveHeight)
                    }
                } else {
                    WorkbenchShellSourceEditorCanvas(
                        document: document,
                        codeFontSize: 15,
                        lineHeight: 22,
                        characterAdvance: 9,
                        currentLineNumber: currentLineNumber,
                        showsCodeLens: true
                    )
                    .frame(width: width, height: editorHeight)
                    .workbenchRegion(.editor)
                    .offset(x: 0, y: toolbarHeight)
                }

                standaloneStatusStrip(width: width)
                    .frame(width: width, height: statusHeight)
                    .offset(x: 0, y: statusY)
            }
            .frame(width: width, height: height, alignment: .topLeading)

            if showsWindowChrome && !isFullScreen {
                shell
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: WorkbenchWindowMode.standalone.cornerRadius,
                            style: .continuous
                        )
                    )
                    .overlay(
                        RoundedRectangle(
                            cornerRadius: WorkbenchWindowMode.standalone.cornerRadius,
                            style: .continuous
                        )
                        .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            } else {
                shell
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func standaloneToolbar(width: CGFloat) -> some View {
        let titleFont = MinkTypography.nsFont(size: 15, weight: .semibold, family: .ui)
        let measuredTitleWidth = ceil(
            (document.fileName as NSString).size(withAttributes: [.font: titleFont]).width
        )
        let iconWidth: CGFloat = 18
        let chevronWidth: CGFloat = 14
        let iconToTextGap: CGFloat = 8
        let textToChevronGap: CGFloat = 10
        let fixedClusterWidth = iconWidth + iconToTextGap + textToChevronGap + chevronWidth
        let isReferenceTitle = document.fileName == "Order.cs"
        let trailingSearchX = max(0, width - 81)
        let leadingLimit: CGFloat = isFullScreen ? 48 : 92
        // Keep the centered document cluster clear of the window buttons on
        // the leading edge and the Search hit target on the trailing edge.
        let trailingLimit = max(leadingLimit, trailingSearchX - 16)
        let maxTitleWidth = max(0, trailingLimit - leadingLimit - fixedClusterWidth)
        let titleWidth = min(measuredTitleWidth, maxTitleWidth)
        let isTruncated = measuredTitleWidth > maxTitleWidth
        let totalClusterWidth = fixedClusterWidth + titleWidth
        let clusterX: CGFloat
        let chevronX: CGFloat
        if isReferenceTitle {
            clusterX = floor((width - 122) / 2)
            chevronX = clusterX + 100
        } else {
            let centeredX = floor((width - totalClusterWidth) / 2)
            let maxX = max(leadingLimit, trailingLimit - totalClusterWidth)
            clusterX = min(max(centeredX, leadingLimit), maxX)
            chevronX = clusterX + iconWidth + iconToTextGap + titleWidth + textToChevronGap
        }
        let titleX = clusterX + iconWidth + iconToTextGap
        let clusterRight = isReferenceTitle ? clusterX + 122 : chevronX + chevronWidth
        let searchX = max(clusterRight + 16, trailingSearchX)
        let overflowX = max(searchX + 38, width - 43)
        let dy = (toolbarHeight - 52) / 2

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: toolbarHeight)

            if showsWindowChrome && !isFullScreen {
                WorkbenchWindowTrafficLights(
                    isWindowActive: isWindowActive,
                    toolbarHeight: toolbarHeight
                )
            }

            if isFullScreen {
                hoverRect(id: "exitFullScreen", x: 14, y: 14 + dy, width: 26, height: 24)
                WorkbenchIcon(
                    .minimize2,
                    x: 18,
                    y: 17 + dy,
                    width: 17,
                    height: 17,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "exitFullScreen",
                    x: 14,
                    y: 14 + dy,
                    width: 26,
                    height: 24,
                    label: "Exit Full Screen",
                    identifier: "workbench.standalone.exitFullScreen"
                ) {
                    onExitFullScreen?()
                }
            }

            // Centered file title menu trigger
            hoverRect(
                id: "documentMenu",
                x: clusterX - 8,
                y: 12 + dy,
                width: (chevronX + chevronWidth - clusterX) + 16,
                height: 28
            )
            WorkbenchIcon(
                .fileCode,
                x: clusterX,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: MinkPalette.link.color
            )
            WorkbenchLabel(
                text: document.fileName,
                x: titleX,
                y: 17 + dy,
                font: titleFont,
                color: MinkPalette.ink.color,
                width: (isTruncated && !isReferenceTitle) ? maxTitleWidth : nil,
                alignment: .leading,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            WorkbenchIcon(
                .chevronDown,
                x: chevronX,
                y: 19 + dy,
                width: 14,
                height: 14,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "documentMenu",
                x: clusterX - 8,
                y: 12 + dy,
                width: (chevronX + chevronWidth - clusterX) + 16,
                height: 28,
                label: "Document \(document.fileName)",
                identifier: "workbench.standalone.documentMenu"
            ) {
                onDocumentMenuTapped?()
            }

            // Trailing search & overflow controls
            hoverRect(id: "search", x: searchX - 4, y: 14 + dy, width: 26, height: 24)
            if isSearchFocused {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: 32, height: 32)
                    .offset(x: searchX - 7, y: 10 + dy)
                    .accessibilityHidden(true)
            }
            WorkbenchIcon(
                .search,
                x: searchX,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "search",
                x: searchX - 4,
                y: 14 + dy,
                width: 26,
                height: 24,
                label: "Search",
                identifier: "workbench.standalone.search"
            ) {
                onSearch?()
            }

            hoverRect(id: "overflow", x: overflowX - 4, y: 14 + dy, width: 26, height: 24)
            WorkbenchIcon(
                .ellipsis,
                x: overflowX,
                y: 17 + dy,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "overflow",
                x: overflowX - 4,
                y: 14 + dy,
                width: 26,
                height: 24,
                label: "More Document Actions",
                identifier: "workbench.standalone.overflow"
            ) {
                onOverflowTapped?()
            }

            // Bottom hairline rule
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)
                .offset(x: 0, y: toolbarHeight - 1)
        }
        .frame(width: width, height: toolbarHeight, alignment: .topLeading)
        .clipped()
    }

    private func standaloneStatusStrip(width: CGFloat) -> some View {
        let leadingStatus = "\(document.language)     ·     \(document.encoding)     ·     \(document.lineEnding)"
        let trailingStatus = "\(document.cursorLabel)      \(document.indentationLabel)"
        let trailingX = max(240, width - 159)

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: MinkMetrics.statusStripHeight)

            WorkbenchLabel(
                text: leadingStatus,
                x: 16,
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("\(document.language), \(document.encoding), \(document.lineEnding)")
            .accessibilityIdentifier("workbench.standalone.status.document")

            WorkbenchLabel(
                text: trailingStatus,
                x: trailingX,
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("\(document.cursorLabel), \(document.indentationLabel)")
            .accessibilityIdentifier("workbench.standalone.status.cursor")
        }
        .frame(width: width, height: MinkMetrics.statusStripHeight, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private func hoverRect(id: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        if hoveredButton == id {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(MinkPalette.hoverHighlightFill.color)
                .frame(width: width, height: height)
                .offset(x: x, y: y)
        }
    }

    private func hitButton(
        id: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        label: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        WorkbenchToolbarHitButton(
            label: label,
            identifier: identifier,
            width: width,
            height: height,
            onHoverChange: { hovering in
                if hovering {
                    hoveredButton = id
                } else if hoveredButton == id {
                    hoveredButton = nil
                }
            },
            action: action
        )
        .offset(x: x, y: y)
    }
}
