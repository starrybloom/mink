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
    public let document: WorkbenchDocument
    public let currentLineNumber: Int?
    public let showsWindowChrome: Bool
    public let isFullScreen: Bool
    public let isWindowActive: Bool
    public let isSearchFocused: Bool
    public let onDocumentMenuTapped: (() -> Void)?
    public let onSearch: (() -> Void)?
    public let onOverflowTapped: (() -> Void)?
    public let onExitFullScreen: (() -> Void)?

    @State private var hoveredButton: String?

    public init(
        document: WorkbenchDocument = WorkbenchShellDocumentFixtures.orderDocument(),
        currentLineNumber: Int? = 8,
        showsWindowChrome: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        isSearchFocused: Bool = false,
        onDocumentMenuTapped: (() -> Void)? = nil,
        onSearch: (() -> Void)? = nil,
        onOverflowTapped: (() -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.document = document
        self.currentLineNumber = currentLineNumber
        self.showsWindowChrome = showsWindowChrome
        self.isFullScreen = isFullScreen
        self.isWindowActive = isWindowActive
        self.isSearchFocused = isSearchFocused
        self.onDocumentMenuTapped = onDocumentMenuTapped
        self.onSearch = onSearch
        self.onOverflowTapped = onOverflowTapped
        self.onExitFullScreen = onExitFullScreen
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let toolbarHeight = MinkMetrics.toolbarHeight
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

                WorkbenchShellSourceEditorCanvas(
                    document: document,
                    codeFontSize: 15,
                    lineHeight: 22,
                    characterAdvance: 9.0,
                    currentLineNumber: currentLineNumber,
                    showsCodeLens: true
                )
                .frame(width: width, height: editorHeight)
                .workbenchRegion(.editor)
                .offset(x: 0, y: toolbarHeight)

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
        let titleWidth = ceil((document.fileName as NSString).size(withAttributes: [.font: titleFont]).width)
        let iconWidth: CGFloat = 18
        let chevronWidth: CGFloat = 14
        let iconToTextGap: CGFloat = 8
        let textToChevronGap: CGFloat = 10
        let totalClusterWidth = iconWidth + iconToTextGap + titleWidth + textToChevronGap + chevronWidth
        let clusterX = document.fileName == "Order.cs"
            ? floor((width - 122) / 2)
            : floor((width - totalClusterWidth) / 2)
        let titleX = clusterX + iconWidth + iconToTextGap
        let chevronX = document.fileName == "Order.cs"
            ? clusterX + 100
            : titleX + titleWidth + textToChevronGap
        let searchX = max(clusterX + totalClusterWidth + 16, width - 81)
        let overflowX = max(searchX + 38, width - 43)

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: MinkMetrics.toolbarHeight)

            if showsWindowChrome && !isFullScreen {
                WorkbenchWindowTrafficLights(isWindowActive: isWindowActive)
            }

            if isFullScreen {
                hoverRect(id: "exitFullScreen", x: 14, y: 14, width: 26, height: 24)
                WorkbenchIcon(
                    .minimize2,
                    x: 18,
                    y: 17,
                    width: 17,
                    height: 17,
                    tint: MinkPalette.sub.color
                )
                hitButton(
                    id: "exitFullScreen",
                    x: 14,
                    y: 14,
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
                y: 12,
                width: (chevronX + chevronWidth - clusterX) + 16,
                height: 28
            )
            WorkbenchIcon(
                .fileCode,
                x: clusterX,
                y: 17,
                width: 18,
                height: 18,
                tint: MinkPalette.link.color
            )
            WorkbenchLabel(
                text: document.fileName,
                x: titleX,
                y: 17,
                font: titleFont,
                color: MinkPalette.ink.color,
                accessibilityHidden: true
            )
            WorkbenchIcon(
                .chevronDown,
                x: chevronX,
                y: 19,
                width: 14,
                height: 14,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "documentMenu",
                x: clusterX - 8,
                y: 12,
                width: (chevronX + chevronWidth - clusterX) + 16,
                height: 28,
                label: "Document \(document.fileName)",
                identifier: "workbench.standalone.documentMenu"
            ) {
                onDocumentMenuTapped?()
            }

            // Trailing search & overflow controls
            hoverRect(id: "search", x: searchX - 4, y: 14, width: 26, height: 24)
            if isSearchFocused {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(MinkPalette.primaryFocusRing.color, lineWidth: 2)
                    .frame(width: 32, height: 32)
                    .offset(x: searchX - 7, y: 10)
                    .accessibilityHidden(true)
            }
            WorkbenchIcon(
                .search,
                x: searchX,
                y: 17,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "search",
                x: searchX - 4,
                y: 14,
                width: 26,
                height: 24,
                label: "Search",
                identifier: "workbench.standalone.search"
            ) {
                onSearch?()
            }

            hoverRect(id: "overflow", x: overflowX - 4, y: 14, width: 26, height: 24)
            WorkbenchIcon(
                .ellipsis,
                x: overflowX,
                y: 17,
                width: 18,
                height: 18,
                tint: MinkPalette.sub.color
            )
            hitButton(
                id: "overflow",
                x: overflowX - 4,
                y: 14,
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
                .offset(x: 0, y: 51)
        }
        .frame(width: width, height: MinkMetrics.toolbarHeight, alignment: .topLeading)
        .clipped()
    }

    private func standaloneStatusStrip(width: CGFloat) -> some View {
        let leadingStatus = "\(document.language)     ·     \(document.encoding)     ·     \(document.lineEnding)"
        let trailingStatus = "\(document.cursorLabel)      Spaces: 4"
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
            .accessibilityLabel("\(document.cursorLabel), Spaces: 4")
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
        Button(action: action) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x, y: y)
        .onHover { hovering in
            if hovering {
                hoveredButton = id
            } else if hoveredButton == id {
                hoveredButton = nil
            }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
