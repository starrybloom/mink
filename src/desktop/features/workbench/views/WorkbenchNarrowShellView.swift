import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// 720x480 narrow Workbench shell matching Domain 12 `workbench-narrow-{dark,light}`
/// (`k41uPq` / `G16VHO`) and `workbench-narrow-overflow-{dark,light}` (`yojXH` / `QLIcp`).
///
/// Collapses side panels and tool rails while retaining target, configuration,
/// Build, Run, search, open tabs, source editor, document status strip, and
/// the trailing overflow menu popover.
@MainActor
public struct WorkbenchNarrowShellView: View {
    public let workspaceTitle: String
    public let branchName: String
    public let targetName: String
    public let destinationName: String
    public let buildConfiguration: BuildConfiguration
    public let runState: ToolbarRunState
    public let openTabs: [WorkbenchDocument]
    public let activeDocumentId: String
    public let currentLineNumber: Int?
    public let isOverflowMenuOpen: Bool
    public let highlightedOverflowAction: WorkbenchOverflowAction?
    public let showsWindowChrome: Bool
    public let isFullScreen: Bool
    public let isWindowActive: Bool
    public let onToggleSidebar: (() -> Void)?
    public let onSelectTab: ((String) -> Void)?
    public let onCloseTab: ((String) -> Void)?
    public let onOpenDocumentsChooser: (() -> Void)?
    public let onSelectTarget: (() -> Void)?
    public let onSelectConfiguration: (() -> Void)?
    public let onBuild: (() -> Void)?
    public let onRun: (() -> Void)?
    public let onSearch: (() -> Void)?
    public let onToggleOverflow: (() -> Void)?
    public let onOverflowAction: ((WorkbenchOverflowAction) -> Void)?
    public let onExitFullScreen: (() -> Void)?

    public init(
        workspaceTitle: String = SampleHarborWorkspace.workspaceTitle,
        branchName: String = SampleHarborWorkspace.branchName,
        targetName: String = SampleHarborWorkspace.targetName,
        destinationName: String = SampleHarborWorkspace.destinationName,
        buildConfiguration: BuildConfiguration = .debug,
        runState: ToolbarRunState = .ready,
        openTabs: [WorkbenchDocument]? = nil,
        activeDocumentId: String = "Order.cs",
        currentLineNumber: Int? = 8,
        isOverflowMenuOpen: Bool = false,
        highlightedOverflowAction: WorkbenchOverflowAction? = .runDestination,
        showsWindowChrome: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        onToggleSidebar: (() -> Void)? = nil,
        onSelectTab: ((String) -> Void)? = nil,
        onCloseTab: ((String) -> Void)? = nil,
        onOpenDocumentsChooser: (() -> Void)? = nil,
        onSelectTarget: (() -> Void)? = nil,
        onSelectConfiguration: (() -> Void)? = nil,
        onBuild: (() -> Void)? = nil,
        onRun: (() -> Void)? = nil,
        onSearch: (() -> Void)? = nil,
        onToggleOverflow: (() -> Void)? = nil,
        onOverflowAction: ((WorkbenchOverflowAction) -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.workspaceTitle = workspaceTitle
        self.branchName = branchName
        self.targetName = targetName
        self.destinationName = destinationName
        self.buildConfiguration = buildConfiguration
        self.runState = runState
        self.openTabs = openTabs ?? Self.defaultTabs()
        self.activeDocumentId = activeDocumentId
        self.currentLineNumber = currentLineNumber
        self.isOverflowMenuOpen = isOverflowMenuOpen
        self.highlightedOverflowAction = highlightedOverflowAction
        self.showsWindowChrome = showsWindowChrome
        self.isFullScreen = isFullScreen
        self.isWindowActive = isWindowActive
        self.onToggleSidebar = onToggleSidebar
        self.onSelectTab = onSelectTab
        self.onCloseTab = onCloseTab
        self.onOpenDocumentsChooser = onOpenDocumentsChooser
        self.onSelectTarget = onSelectTarget
        self.onSelectConfiguration = onSelectConfiguration
        self.onBuild = onBuild
        self.onRun = onRun
        self.onSearch = onSearch
        self.onToggleOverflow = onToggleOverflow
        self.onOverflowAction = onOverflowAction
        self.onExitFullScreen = onExitFullScreen
    }

    public static func defaultTabs() -> [WorkbenchDocument] {
        [
            WorkbenchShellDocumentFixtures.orderDocument(),
            WorkbenchDocument(
                id: "Program.cs",
                fileName: "Program.cs",
                iconKind: .csharp,
                language: "C#"
            ),
        ]
    }

    private var activeDocument: WorkbenchDocument {
        openTabs.first(where: { $0.id == activeDocumentId })
            ?? openTabs.first
            ?? WorkbenchShellDocumentFixtures.orderDocument()
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let toolbarHeight = MinkMetrics.toolbarHeight
            let tabHeight = MinkMetrics.tabStripHeight
            let statusHeight = MinkMetrics.statusStripHeight
            let editorTop = toolbarHeight + tabHeight
            let editorHeight = max(0, height - editorTop - statusHeight)
            let statusY = height - statusHeight
            let document = activeDocument

            let shell = ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                // Compact 52pt toolbar
                WorkbenchCompactToolbarView(
                    workspaceTitle: workspaceTitle,
                    branchName: branchName,
                    targetName: targetName,
                    buildConfiguration: buildConfiguration,
                    runState: runState,
                    isSidebarVisible: false,
                    isOverflowOpen: isOverflowMenuOpen,
                    showsTrafficLights: showsWindowChrome,
                    isFullScreen: isFullScreen,
                    isWindowActive: isWindowActive,
                    onToggleSidebar: onToggleSidebar,
                    onSelectTarget: onSelectTarget,
                    onSelectConfiguration: onSelectConfiguration,
                    onBuild: onBuild,
                    onRun: onRun,
                    onSearch: onSearch,
                    onToggleOverflow: onToggleOverflow,
                    onExitFullScreen: onExitFullScreen
                )
                .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                .frame(width: width, height: toolbarHeight)

                // Compact 36pt open-documents strip
                compactTabStrip(width: width)
                    .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                    .frame(width: width, height: tabHeight)
                    .offset(x: 0, y: toolbarHeight)

                // Source editor surface
                WorkbenchShellSourceEditorCanvas(
                    document: document,
                    codeFontSize: 14,
                    lineHeight: 20,
                    characterAdvance: 8.4,
                    currentLineNumber: currentLineNumber,
                    showsCodeLens: false
                )
                .frame(width: width, height: editorHeight)
                .offset(x: 0, y: editorTop)

                // 26pt document status bar
                compactStatusStrip(width: width, document: document)
                    .frame(width: width, height: statusHeight)
                    .offset(x: 0, y: statusY)

                // Overflow menu popover anchored to trailing ellipsis button
                if isOverflowMenuOpen {
                    let menuX = max(12, width - WorkbenchToolbarOverflowMenuView.referenceSize.width - 18)
                    WorkbenchToolbarOverflowMenuView(
                        destinationName: destinationName,
                        isNavigatorVisible: false,
                        isInspectorVisible: false,
                        isTerminalVisible: false,
                        highlightedAction: highlightedOverflowAction,
                        onSelectAction: onOverflowAction
                    )
                    .offset(x: menuX, y: 45)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)

            if showsWindowChrome {
                shell
                    .clipShape(RoundedRectangle(cornerRadius: WorkbenchWindowMode.narrow.cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: WorkbenchWindowMode.narrow.cornerRadius, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            } else {
                shell
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func compactTabStrip(width: CGFloat) -> some View {
        let chooserX = max(180, width - 41)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: 36)

            let layouts = computeCompactTabLayouts()

            ForEach(layouts) { tab in
                compactTabItem(tab)
            }

            // Open documents chooser trigger
            WorkbenchIcon(
                .chevronDown,
                x: chooserX,
                y: 10,
                width: 16,
                height: 16,
                tint: MinkPalette.sub.color
            )
            Button {
                onOpenDocumentsChooser?()
            } label: {
                Color.clear
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: chooserX - 5, y: 5)
            .accessibilityLabel("Open Documents")
            .accessibilityIdentifier("workbench.narrow.tabChooser")
        }
        .frame(width: width, height: 36, alignment: .topLeading)
        .clipped()
    }

    private struct CompactTabLayout: Identifiable {
        let document: WorkbenchDocument
        let x: CGFloat
        let width: CGFloat
        let isActive: Bool
        var id: String { document.id }
    }

    private func computeCompactTabLayouts() -> [CompactTabLayout] {
        var result: [CompactTabLayout] = []
        var x: CGFloat = 0
        for doc in openTabs {
            let isActive = doc.id == activeDocumentId
            let tabWidth: CGFloat
            if isActive && doc.fileName == "Order.cs" {
                tabWidth = 161
            } else if !isActive && doc.fileName == "Program.cs" {
                tabWidth = 148
            } else {
                let font = isActive ? WorkbenchNSFonts.ui13Medium : WorkbenchNSFonts.ui13Regular
                let measured = ceil((doc.fileName as NSString).size(withAttributes: [.font: font]).width)
                tabWidth = max(120, measured + (isActive ? 92 : 68))
            }
            result.append(CompactTabLayout(document: doc, x: x, width: tabWidth, isActive: isActive))
            x += tabWidth
        }
        return result
    }

    @ViewBuilder
    private func compactTabItem(_ tab: CompactTabLayout) -> some View {
        let doc = tab.document
        ZStack(alignment: .topLeading) {
            if tab.isActive {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: tab.width, height: 35)
                    .offset(x: 0, y: 1)
            }

            if doc.iconKind == .csharp {
                WorkbenchLabel(
                    text: "C#",
                    x: tab.isActive ? 14 : 17,
                    y: 11,
                    font: WorkbenchNSFonts.ui12Semibold,
                    color: MinkPalette.pass.color,
                    accessibilityHidden: true
                )
            } else {
                WorkbenchIcon(
                    WorkbenchIconCatalog.iconName(for: doc.iconKind),
                    x: tab.isActive ? 14 : 17,
                    y: 10,
                    width: 16,
                    height: 16,
                    tint: WorkbenchIconCatalog.defaultTintColor(for: doc.iconKind)
                )
            }

            WorkbenchLabel(
                text: doc.fileName,
                x: tab.isActive ? 43 : 45,
                y: 10,
                font: tab.isActive ? WorkbenchNSFonts.ui13Medium : WorkbenchNSFonts.ui13Regular,
                color: tab.isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                accessibilityHidden: true
            )

            if tab.isActive {
                WorkbenchIcon(
                    .x,
                    x: tab.width - 25,
                    y: 12,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                Button {
                    onCloseTab?(doc.id)
                } label: {
                    Color.clear
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: tab.width - 30, y: 7)
                .accessibilityLabel("Close \(doc.fileName)")
                .accessibilityIdentifier("workbench.narrow.tab.close.\(doc.id)")
            }

            Button {
                onSelectTab?(doc.id)
            } label: {
                Color.clear
                    .frame(width: max(0, tab.width - (tab.isActive ? 30 : 0)), height: 35)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 0, y: 1)
            .accessibilityLabel(tab.isActive ? "\(doc.fileName) tab, active" : "\(doc.fileName) tab")
            .accessibilityAddTraits(tab.isActive ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.narrow.tab.\(doc.id)")
        }
        .frame(width: tab.width, height: 36, alignment: .topLeading)
        .offset(x: tab.x, y: 0)
    }

    private func compactStatusStrip(width: CGFloat, document: WorkbenchDocument) -> some View {
        let breadcrumbPath = document.breadcrumbs.isEmpty
            ? document.fileName
            : document.breadcrumbs.map(\.title).joined(separator: "     /     ")
        let trailingStatus = "\(document.cursorLabel)      Spaces: 4"
        let trailingX = max(240, width - 159)

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: 26)

            WorkbenchLabel(
                text: breadcrumbPath,
                x: 16,
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityIdentifier("workbench.narrow.status.path")

            WorkbenchLabel(
                text: trailingStatus,
                x: trailingX,
                y: 5,
                font: WorkbenchNSFonts.ui12Regular,
                color: MinkPalette.sub.color
            )
            .accessibilityLabel("\(document.cursorLabel), Spaces: 4")
            .accessibilityIdentifier("workbench.narrow.status.cursor")
        }
        .frame(width: width, height: 26, alignment: .topLeading)
        .clipped()
    }
}

/// Shared crisp CoreText source editor canvas for Domain 12 Narrow (`14pt/20pt`)
/// and Standalone Document (`15pt/22pt` with CodeLens) modes.
@MainActor
struct WorkbenchShellSourceEditorCanvas: View {
    let document: WorkbenchDocument
    let codeFontSize: CGFloat
    let lineHeight: CGFloat
    let characterAdvance: CGFloat
    let currentLineNumber: Int?
    let showsCodeLens: Bool
    let lineTokenOffsets: [Int: CGFloat]
    let showsCaret: Bool

    init(
        document: WorkbenchDocument,
        codeFontSize: CGFloat,
        lineHeight: CGFloat,
        characterAdvance: CGFloat,
        currentLineNumber: Int?,
        showsCodeLens: Bool,
        lineTokenOffsets: [Int: CGFloat] = [:],
        showsCaret: Bool = false
    ) {
        self.document = document
        self.codeFontSize = codeFontSize
        self.lineHeight = lineHeight
        self.characterAdvance = characterAdvance
        self.currentLineNumber = currentLineNumber
        self.showsCodeLens = showsCodeLens
        self.lineTokenOffsets = lineTokenOffsets
        self.showsCaret = showsCaret
    }

    @Environment(\.colorScheme) private var colorScheme

    private static let gutterX: CGFloat = 24
    private static let foldChevronX: CGFloat = 47
    private static let codeLeadingX: CGFloat = 80

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let layout = computeLineLayout()

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                if let activeLine = currentLineNumber,
                   let lineTop = layout.lineTops[activeLine],
                   lineTop + lineHeight <= height {
                    Rectangle()
                        .fill(MinkPalette.rail.color)
                        .frame(width: width, height: lineHeight)
                        .offset(x: 0, y: lineTop - 1)
                }

                sourceTextCanvas(
                    width: width,
                    height: height,
                    lineTops: layout.lineTops,
                    codeLensTops: layout.codeLensTops
                )

                ForEach(layout.codeLensTops.indices, id: \.self) { index in
                    let item = layout.codeLensTops[index]
                    if let passed = item.lens.testsPassedText {
                        Rectangle()
                            .fill(MinkPalette.sub.color)
                            .frame(width: 1, height: 12)
                            .offset(x: 175, y: item.y + 2)
                        WorkbenchIcon(
                            .circleCheck,
                            x: 193,
                            y: item.y,
                            width: 14,
                            height: 14,
                            tint: MinkPalette.pass.color
                        )
                        WorkbenchLabel(
                            text: passed,
                            x: 213,
                            y: item.y,
                            font: WorkbenchNSFonts.ui12Regular,
                            color: MinkPalette.sub.color
                        )
                    }
                }

                ForEach(document.codeLines) { line in
                    if line.isFoldable,
                       let top = layout.lineTops[line.number],
                       top + lineHeight <= height {
                        WorkbenchIcon(
                            .chevronDown,
                            x: Self.foldChevronX,
                            y: top + 3,
                            width: 13,
                            height: 13,
                            tint: MinkPalette.sub.color
                        )
                    }
                }

                if showsCaret,
                   let activeLine = currentLineNumber,
                   let top = layout.lineTops[activeLine],
                   top + 18 <= height {
                    let columnIndex = max(0, document.cursorColumn - 1)
                    let caretX = Self.codeLeadingX + CGFloat(columnIndex) * characterAdvance
                        - (document.cursorColumn <= 1 ? 1 : 0)
                    Rectangle()
                        .fill(MinkPalette.link.color)
                        .frame(width: 2, height: 18)
                        .offset(x: caretX, y: top)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(document.fileName) source editor")
            .accessibilityIdentifier("workbench.shell.editor")
        }
    }

    private struct EditorLayout {
        let lineTops: [Int: CGFloat]
        let codeLensTops: [(lens: CodeLensLine, y: CGFloat)]
    }

    private func computeLineLayout() -> EditorLayout {
        let lensesByAnchor = Dictionary(grouping: document.codeLensLines, by: \.anchorAfterLine)
        var lineTops: [Int: CGFloat] = [:]
        var codeLensTops: [(lens: CodeLensLine, y: CGFloat)] = []
        var y: CGFloat = 15

        for line in document.codeLines {
            lineTops[line.number] = y
            y += lineHeight
            if showsCodeLens, let lenses = lensesByAnchor[line.number] {
                for lens in lenses {
                    codeLensTops.append((lens: lens, y: y + 4))
                    y += 25
                }
            }
        }
        return EditorLayout(lineTops: lineTops, codeLensTops: codeLensTops)
    }

    private func sourceTextCanvas(
        width: CGFloat,
        height: CGFloat,
        lineTops: [Int: CGFloat],
        codeLensTops: [(lens: CodeLensLine, y: CGFloat)]
    ) -> some View {
        let scheme = colorScheme
        let codeFont = MinkTypography.nsFont(size: codeFontSize, weight: .regular, family: .monospaced)
        let gutterFont = MinkTypography.nsFont(size: 13, weight: .regular, family: .monospaced)
        let lensFont = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
        let codeAscent = CTFontGetAscent(codeFont)
        let gutterAscent = CTFontGetAscent(gutterFont)
        let lensAscent = CTFontGetAscent(lensFont)
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)

        let resolveCGColor: (Color) -> CGColor = { color in
            var resolved = NSColor.white.cgColor
            appearance?.performAsCurrentDrawingAppearance {
                let nsColor = NSColor(color)
                resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
            }
            return resolved
        }

        let gutterCG = resolveCGColor(MinkPalette.gutter.color)
        let subCG = resolveCGColor(MinkPalette.sub.color)
        let tokenColors: [SyntaxToken.Kind: CGColor] = [
            .plain: resolveCGColor(MinkPalette.code.color),
            .keyword: resolveCGColor(MinkPalette.keyword.color),
            .activeKeyword: resolveCGColor(WorkbenchColors.activeKeyword),
            .type: resolveCGColor(MinkPalette.type.color),
            .symbol: resolveCGColor(MinkPalette.symbol.color),
            .interface: resolveCGColor(MinkPalette.interface.color),
            .method: resolveCGColor(MinkPalette.method.color),
            .flow: resolveCGColor(MinkPalette.flow.color),
            .number: resolveCGColor(MinkPalette.number.color),
            .string: resolveCGColor(MinkPalette.string.color),
            .comment: resolveCGColor(MinkPalette.comment.color),
        ]

        let lines = document.codeLines
        let advance = characterAdvance

        return Canvas { context, size in
            context.withCGContext { cgContext in
                cgContext.saveGState()
                cgContext.setAllowsAntialiasing(true)
                cgContext.setShouldAntialias(true)
                cgContext.setAllowsFontSmoothing(false)
                cgContext.setShouldSmoothFonts(false)
                cgContext.setAllowsFontSubpixelPositioning(true)
                cgContext.setShouldSubpixelPositionFonts(true)

                cgContext.translateBy(x: 0, y: size.height)
                cgContext.scaleBy(x: 1, y: -1)
                cgContext.textMatrix = .identity

                func drawRun(
                    _ text: String,
                    font: NSFont,
                    ascent: CGFloat,
                    color: CGColor,
                    x: CGFloat,
                    topY: CGFloat
                ) {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: color,
                    ]
                    let ctLine = CTLineCreateWithAttributedString(
                        NSAttributedString(string: text, attributes: attrs)
                    )
                    let baselineY = size.height - (topY + ascent - 0.5)
                    cgContext.textPosition = CGPoint(x: x + 0.125, y: baselineY)
                    CTLineDraw(ctLine, cgContext)
                }

                for line in lines {
                    guard let top = lineTops[line.number],
                          top + lineHeight <= size.height else { continue }
                    let numberText = line.number < 10 ? " \(line.number)" : "\(line.number)"
                    drawRun(
                        numberText,
                        font: gutterFont,
                        ascent: gutterAscent,
                        color: gutterCG,
                        x: Self.gutterX,
                        topY: top + 1
                    )

                    var column = 0
                    for token in line.tokens {
                        let tokenColumn = token.columnOverride ?? column
                        if !token.text.isEmpty {
                            let isWhitespaceOnly = token.text.allSatisfy(\.isWhitespace)
                            if !isWhitespaceOnly {
                                let tokenX = Self.codeLeadingX + CGFloat(tokenColumn) * advance
                                    + (lineTokenOffsets[line.number] ?? 0)
                                let color = tokenColors[token.kind] ?? gutterCG
                                drawRun(
                                    token.text,
                                    font: codeFont,
                                    ascent: codeAscent,
                                    color: color,
                                    x: tokenX,
                                    topY: top
                                )
                            }
                        }
                        column = tokenColumn + token.characterCount
                    }
                }

                for item in codeLensTops {
                    drawRun(
                        item.lens.leadingText,
                        font: lensFont,
                        ascent: lensAscent,
                        color: subCG,
                        x: Self.codeLeadingX,
                        topY: item.y
                    )
                }

                cgContext.restoreGState()
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// Sample `Order.cs` fixture matching Domain 12 Narrow and Standalone Document frames.
public enum WorkbenchShellDocumentFixtures {
    public static func orderDocument() -> WorkbenchDocument {
        WorkbenchDocument(
            id: "Order.cs",
            fileName: "Order.cs",
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "project", icon: .project, title: "Harbor.Core"),
                BreadcrumbSegment(id: "folder", icon: .folder, title: "Models"),
                BreadcrumbSegment(id: "file", icon: .fileCode, title: "Order.cs", isCurrent: true),
            ],
            codeLines: [
                CodeLine(number: 1, tokens: [
                    SyntaxToken("using", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("System", .plain),
                    SyntaxToken(";", .plain),
                ]),
                CodeLine(number: 2, tokens: []),
                CodeLine(number: 3, tokens: [
                    SyntaxToken("namespace", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("Harbor", .plain),
                    SyntaxToken(".", .plain),
                    SyntaxToken("Core", .plain),
                    SyntaxToken(".", .plain),
                    SyntaxToken("Models", .plain),
                    SyntaxToken(";", .plain),
                ]),
                CodeLine(number: 4, tokens: []),
                CodeLine(number: 5, tokens: [
                    SyntaxToken("/// <summary>", .comment),
                ]),
                CodeLine(number: 6, tokens: [
                    SyntaxToken("/// An order submitted by a customer.", .comment),
                ]),
                CodeLine(number: 7, tokens: [
                    SyntaxToken("/// </summary>", .comment),
                ]),
                CodeLine(number: 8, tokens: [
                    SyntaxToken("public", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("sealed", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("record", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("Order", .type),
                    SyntaxToken("(", .plain),
                ], isFoldable: true),
                CodeLine(number: 9, tokens: [
                    SyntaxToken("    ", .plain),
                    SyntaxToken("Guid", .type),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("Id", .plain),
                    SyntaxToken(",", .plain),
                ]),
                CodeLine(number: 10, tokens: [
                    SyntaxToken("    ", .plain),
                    SyntaxToken("Guid", .type),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("CustomerId", .plain),
                    SyntaxToken(",", .plain),
                ]),
                CodeLine(number: 11, tokens: [
                    SyntaxToken("    ", .plain),
                    SyntaxToken("decimal", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("Subtotal", .plain),
                    SyntaxToken(",", .plain),
                ]),
                CodeLine(number: 12, tokens: [
                    SyntaxToken("    ", .plain),
                    SyntaxToken("DateTimeOffset", .type),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("CreatedAt", .plain),
                    SyntaxToken(")", .plain),
                ]),
                CodeLine(number: 13, tokens: [
                    SyntaxToken("{", .plain),
                ]),
                CodeLine(number: 14, tokens: [
                    SyntaxToken("    ", .plain),
                    SyntaxToken("public", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("decimal", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("Total", .method),
                    SyntaxToken("(", .plain),
                    SyntaxToken("decimal", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("discount", .symbol),
                    SyntaxToken(")", .plain),
                ], isFoldable: true),
                CodeLine(number: 15, tokens: [
                    SyntaxToken("    {", .plain),
                ]),
                CodeLine(number: 16, tokens: [
                    SyntaxToken("        ", .plain),
                    SyntaxToken("if", .flow),
                    SyntaxToken(" (", .plain),
                    SyntaxToken("discount", .symbol),
                    SyntaxToken(" < 0 || ", .plain),
                    SyntaxToken("discount", .symbol),
                    SyntaxToken(" > ", .plain),
                    SyntaxToken("Subtotal", .plain),
                    SyntaxToken(")", .plain),
                ]),
                CodeLine(number: 17, tokens: [
                    SyntaxToken("            ", .plain),
                    SyntaxToken("throw", .flow),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("new", .keyword),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("ArgumentOutOfRangeException", .type),
                    SyntaxToken("(", .plain),
                ]),
                CodeLine(number: 18, tokens: [
                    SyntaxToken("                ", .plain),
                    SyntaxToken("nameof", .keyword),
                    SyntaxToken("(", .plain),
                    SyntaxToken("discount", .symbol),
                    SyntaxToken("));", .plain),
                ]),
                CodeLine(number: 19, tokens: []),
                CodeLine(number: 20, tokens: [
                    SyntaxToken("        ", .plain),
                    SyntaxToken("return", .flow),
                    SyntaxToken(" ", .plain),
                    SyntaxToken("Subtotal", .plain),
                    SyntaxToken(" - ", .plain),
                    SyntaxToken("discount", .symbol),
                    SyntaxToken(";", .plain),
                ]),
                CodeLine(number: 21, tokens: [
                    SyntaxToken("    }", .plain),
                ]),
                CodeLine(number: 22, tokens: [
                    SyntaxToken("}", .plain),
                ]),
            ],
            codeLensLines: [
                CodeLensLine(
                    id: "order-record-lens",
                    anchorAfterLine: 7,
                    leadingText: "12 references",
                    testsPassedText: "4 tests passed"
                ),
            ],
            cursorLine: 8,
            cursorColumn: 1,
            encoding: "UTF-8",
            lineEnding: "LF",
            language: "C#",
            sdkLabel: ""
        )
    }
}

// MARK: - Application Shell checkpoint compact shell (720x480, 40pt toolbar)

/// 720x480 compact Application Shell matching Board 10 `P36ZK5`/`S77Nd`,
/// `MoeKW`/`R5a65S`, `X8zom`/`ALQkF`, and `rsDs9`/`YNvMT`:
/// 40pt compact toolbar, optional footer-switcher navigator, 36pt tab strip,
/// compact source editor, 24pt checkpoint status strip, checkpoint overflow
/// menu, and run-unavailable explanation popover.
@MainActor
public struct WorkbenchCheckpointNarrowShellView: View {
    @Bindable private var viewModel: WorkbenchViewModel
    public let showsWindowChrome: Bool
    public let isFullScreen: Bool
    public let isWindowActive: Bool
    public let highlightedOverflowAction: WorkbenchOverflowAction?
    public let onToggleSidebar: (() -> Void)?
    public let onSelectTab: ((String) -> Void)?
    public let onCloseTab: ((String) -> Void)?
    public let onOpenDocumentsChooser: (() -> Void)?
    public let onSelectTarget: (() -> Void)?
    public let onSelectConfiguration: (() -> Void)?
    public let onBuild: (() -> Void)?
    public let onRun: (() -> Void)?
    public let onSearch: (() -> Void)?
    public let onToggleOverflow: (() -> Void)?
    public let onOverflowAction: ((WorkbenchOverflowAction) -> Void)?
    public let onExitFullScreen: (() -> Void)?

    public init(
        viewModel: WorkbenchViewModel,
        showsWindowChrome: Bool = true,
        isFullScreen: Bool = false,
        isWindowActive: Bool = true,
        highlightedOverflowAction: WorkbenchOverflowAction? = .runDestination,
        onToggleSidebar: (() -> Void)? = nil,
        onSelectTab: ((String) -> Void)? = nil,
        onCloseTab: ((String) -> Void)? = nil,
        onOpenDocumentsChooser: (() -> Void)? = nil,
        onSelectTarget: (() -> Void)? = nil,
        onSelectConfiguration: (() -> Void)? = nil,
        onBuild: (() -> Void)? = nil,
        onRun: (() -> Void)? = nil,
        onSearch: (() -> Void)? = nil,
        onToggleOverflow: (() -> Void)? = nil,
        onOverflowAction: ((WorkbenchOverflowAction) -> Void)? = nil,
        onExitFullScreen: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.showsWindowChrome = showsWindowChrome
        self.isFullScreen = isFullScreen
        self.isWindowActive = isWindowActive
        self.highlightedOverflowAction = highlightedOverflowAction
        self.onToggleSidebar = onToggleSidebar
        self.onSelectTab = onSelectTab
        self.onCloseTab = onCloseTab
        self.onOpenDocumentsChooser = onOpenDocumentsChooser
        self.onSelectTarget = onSelectTarget
        self.onSelectConfiguration = onSelectConfiguration
        self.onBuild = onBuild
        self.onRun = onRun
        self.onSearch = onSearch
        self.onToggleOverflow = onToggleOverflow
        self.onOverflowAction = onOverflowAction
        self.onExitFullScreen = onExitFullScreen
    }

    private var activeDocument: WorkbenchDocument {
        viewModel.activeDocument
            ?? viewModel.openDocuments.first
            ?? WorkbenchCheckpointFixtures.compactOrderDocument()
    }

    public var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let toolbarHeight: CGFloat = WorkbenchCheckpointCompactToolbarView.height
            let toolsBarHeight: CGFloat = viewModel.workspaceTools?.showsToolNotice == true ? WorkspaceTrustBarView.height : 0
            let operationsHeight = min(84, CGFloat(viewModel.workspaceTools?.operations.count ?? 0) * 28)
            let contentTop = toolbarHeight + toolsBarHeight + operationsHeight
            let tabHeight: CGFloat = MinkMetrics.tabStripHeight
            let statusHeight: CGFloat = MinkMetrics.checkpointStatusStripHeight
            let showsNavigator = viewModel.isSidebarVisible
            let navigatorWidth: CGFloat = showsNavigator ? MinkMetrics.navigatorWidth : 0
            let tabStartX = navigatorWidth
            let tabStripWidth = max(0, width - tabStartX)
            let editorTop = contentTop + tabHeight
            let editorHeight = max(0, height - editorTop - statusHeight)
            let statusY = height - statusHeight
            let document = activeDocument

            let shell = ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: width, height: height)

                if showsNavigator {
                    WorkbenchNavigatorSidebarView(
                        viewModel: viewModel,
                        isWindowActive: isWindowActive,
                        layoutStyle: .compactCheckpoint
                    )
                    .frame(width: navigatorWidth, height: max(0, height - toolbarHeight - statusHeight))
                    .offset(x: 0, y: toolbarHeight)
                }

                WorkbenchCheckpointCompactToolbarView(
                    viewModel: viewModel,
                    showsTrafficLights: showsWindowChrome && !isFullScreen,
                    isFullScreen: isFullScreen,
                    isWindowActive: isWindowActive,
                    onToggleSidebar: onToggleSidebar,
                    onSelectTarget: onSelectTarget,
                    onSelectConfiguration: onSelectConfiguration,
                    onBuild: onBuild,
                    onRun: onRun,
                    onSearch: onSearch,
                    onToggleOverflow: onToggleOverflow,
                    onExitFullScreen: onExitFullScreen
                )
                .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                .frame(width: width, height: toolbarHeight)

                if let tools = viewModel.workspaceTools, tools.showsToolNotice {
                    WorkspaceTrustBarView(tools: tools)
                        .frame(width: tabStripWidth, height: toolsBarHeight)
                        .offset(x: tabStartX, y: toolbarHeight)
                    if operationsHeight > 0 {
                        WorkspaceToolOperationsView(tools: tools)
                            .frame(width: tabStripWidth, height: operationsHeight)
                            .offset(x: tabStartX, y: toolbarHeight + toolsBarHeight)
                    }
                }

                checkpointTabStrip(
                    width: tabStripWidth,
                    height: tabHeight
                )
                .opacity(isWindowActive ? 1.0 : WorkbenchColors.inactiveChromeOpacity)
                .frame(width: tabStripWidth, height: tabHeight)
                .offset(x: tabStartX, y: contentTop)

                WorkbenchShellSourceEditorCanvas(
                    document: document,
                    codeFontSize: 14,
                    lineHeight: 20,
                    characterAdvance: 8.4,
                    currentLineNumber: viewModel.activeDocument?.cursorLine ?? document.cursorLine,
                    showsCodeLens: false,
                    lineTokenOffsets: showsNavigator ? [16: -44, 17: -44] : [:]
                )
                .frame(width: tabStripWidth, height: editorHeight)
                .offset(x: tabStartX, y: editorTop)

                WorkbenchStatusStripView(
                    viewModel: viewModel,
                    style: .checkpoint,
                    height: statusHeight,
                    metricsText: viewModel.compactStatusMetricsText,
                    metricsX: 522,
                    isZoomHighlighted: viewModel.isZoomPopoverOpen
                )
                .frame(width: width, height: statusHeight)
                .offset(x: 0, y: statusY)

                if viewModel.isOverflowMenuOpen {
                    let menuX = max(12, width - WorkbenchToolbarOverflowMenuView.compactCheckpointSize.width - 18)
                    WorkbenchToolbarOverflowMenuView(
                        destinationName: viewModel.destinationName,
                        isNavigatorVisible: viewModel.isSidebarVisible,
                        isInspectorVisible: viewModel.isInspectorVisible,
                        isTerminalVisible: viewModel.bottomPanelVisible
                            && viewModel.activeBottomPanelTab == .terminal,
                        highlightedAction: highlightedOverflowAction,
                        style: .compactCheckpoint,
                        onSelectAction: { action in
                            if let onOverflowAction {
                                onOverflowAction(action)
                            } else {
                                handleOverflowAction(action)
                            }
                        }
                    )
                    .offset(x: menuX, y: 38)
                }

                if !viewModel.isRunAvailable && viewModel.isRunUnavailablePopoverOpen {
                    WorkbenchTooltipPopoverView(
                        text: viewModel.runUnavailableExplanation,
                        width: WorkbenchTooltipPopoverView.measuredWidth(
                            for: viewModel.runUnavailableExplanation,
                            minimum: 370
                        ),
                        height: 36,
                        cornerRadius: 7
                    )
                    .offset(x: 332, y: 40)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)

            if showsWindowChrome {
                let radius: CGFloat = isFullScreen ? 0 : 12
                shell
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
                    )
            } else {
                shell
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Compact checkpoint document strip

    private struct CompactTabLayout: Identifiable {
        let document: WorkbenchDocument
        let x: CGFloat
        let width: CGFloat
        let isActive: Bool
        var id: String { document.id }
    }

    private func checkpointTabLayouts() -> [CompactTabLayout] {
        var result: [CompactTabLayout] = []
        var x: CGFloat = 0
        for doc in viewModel.openDocuments {
            let isActive = doc.id == viewModel.activeDocumentId
            let width: CGFloat
            if isActive && doc.fileName == "Order.cs" {
                width = 161
            } else if !isActive && doc.fileName == "Program.cs" {
                width = 148
            } else {
                let font = isActive ? WorkbenchNSFonts.ui13Medium : WorkbenchNSFonts.ui13Regular
                let measured = ceil((doc.fileName as NSString).size(withAttributes: [.font: font]).width)
                width = max(120, measured + (isActive ? 92 : 68))
            }
            result.append(CompactTabLayout(document: doc, x: x, width: width, isActive: isActive))
            x += width
        }
        return result
    }

    @ViewBuilder
    private func checkpointTabStrip(width: CGFloat, height: CGFloat) -> some View {
        let layouts = checkpointTabLayouts()
        let chooserX = max(180, width - 38)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.bar.color)
                .frame(width: width, height: height)

            ForEach(layouts) { tab in
                checkpointTabItem(tab)
            }

            WorkbenchIcon(
                .chevronDown,
                x: chooserX,
                y: 10,
                width: 16,
                height: 16,
                tint: MinkPalette.sub.color
            )
            Button {
                if let onOpenDocumentsChooser {
                    onOpenDocumentsChooser()
                } else {
                    viewModel.toggleDocumentChooser()
                }
            } label: {
                Color.clear
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: chooserX - 6, y: 5)
            .accessibilityLabel("Open Documents")
            .accessibilityIdentifier("workbench.narrow.tabChooser")
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private func checkpointTabItem(_ tab: CompactTabLayout) -> some View {
        let doc = tab.document
        ZStack(alignment: .topLeading) {
            if tab.isActive {
                Rectangle()
                    .fill(MinkPalette.canvas.color)
                    .frame(width: tab.width, height: 35)
                    .offset(x: 0, y: 1)
            }

            if doc.iconKind == .csharp {
                WorkbenchLabel(
                    text: "C#",
                    x: tab.isActive ? 14 : 17,
                    y: 11,
                    font: WorkbenchNSFonts.ui12Semibold,
                    color: MinkPalette.pass.color,
                    accessibilityHidden: true
                )
            } else {
                WorkbenchIcon(
                    WorkbenchIconCatalog.iconName(for: doc.iconKind),
                    x: tab.isActive ? 14 : 17,
                    y: 10,
                    width: 16,
                    height: 16,
                    tint: WorkbenchIconCatalog.defaultTintColor(for: doc.iconKind)
                )
            }

            WorkbenchLabel(
                text: doc.fileName,
                x: tab.isActive ? 43 : 45,
                y: 10,
                font: tab.isActive ? WorkbenchNSFonts.ui13Medium : WorkbenchNSFonts.ui13Regular,
                color: tab.isActive ? MinkPalette.ink.color : MinkPalette.sub.color,
                accessibilityHidden: true
            )

            if tab.isActive {
                WorkbenchIcon(
                    .x,
                    x: tab.width - 25,
                    y: 12,
                    width: 13,
                    height: 13,
                    tint: MinkPalette.sub.color
                )
                Button {
                    if let onCloseTab {
                        onCloseTab(doc.id)
                    } else {
                        viewModel.closeTab(doc.id)
                    }
                } label: {
                    Color.clear
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: tab.width - 30, y: 7)
                .accessibilityLabel("Close \(doc.fileName)")
                .accessibilityIdentifier("workbench.narrow.tab.close.\(doc.id)")
            }

            Button {
                if let onSelectTab {
                    onSelectTab(doc.id)
                } else {
                    viewModel.activateDocument(doc.id)
                }
            } label: {
                Color.clear
                    .frame(width: max(0, tab.width - (tab.isActive ? 30 : 0)), height: 35)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 0, y: 1)
            .accessibilityLabel(tab.isActive ? "\(doc.fileName) tab, active" : "\(doc.fileName) tab")
            .accessibilityAddTraits(tab.isActive ? [.isSelected] : [])
            .accessibilityIdentifier("workbench.narrow.tab.\(doc.id)")
        }
        .frame(width: tab.width, height: 36, alignment: .topLeading)
        .offset(x: tab.x, y: 0)
    }

    private func handleOverflowAction(_ action: WorkbenchOverflowAction) {
        viewModel.dismissOverflowMenu()
        switch action {
        case .toggleNavigator:
            viewModel.toggleSidebar()
        case .toggleInspector:
            viewModel.toggleInspector()
        case .toggleTerminal:
            viewModel.selectBottomPanelTab(.terminal)
            viewModel.toggleBottomPanel()
        case .runDestination, .switchBranch, .customizeToolbar:
            break
        }
    }
}
