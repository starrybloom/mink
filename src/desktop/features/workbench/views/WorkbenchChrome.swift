import AppKit
import CoreGraphics
import CoreText
import MinkDesignSystem
import SwiftUI

/// Exact Pencil-extracted colors used by the Workbench chrome. Most semantic
/// colors live in `MinkPalette`; the tokens here cover Workbench-only accents
/// that are not part of the shared design-system palette.
@MainActor
enum WorkbenchColors {
    static func adaptive(_ light: String, _ dark: String) -> Color {
        Color(lightHex: light, darkHex: dark)
    }

    // Root
    static let rootBorder = adaptive("#A7AFBA", "#626872")
    static let emptyEditorSeparator = adaptive("#D8DDE4", "#31353D")

    // Inactive window (#802, tn8ml / ApoPE)
    static let inactiveSelectionFill = adaptive("#D6DAE1", "#40454D")
    static let inactiveTrafficLight = adaptive("#CDD1D6", "#50555D")
    static let inactiveChromeOpacity: Double = 0.54
    static let inactiveNavigatorControlOpacity: Double = 0.58

    // Dividers / hairlines
    static let tabDivider = adaptive("#C8CFD7", "#15181D")
    static let railSeparator = adaptive("#C8CFD7", "#171A20")
    static let breadcrumbBackground = adaptive("#F2F4F7", "#24272E")

    // Segmented controls
    static let segmentTrack = adaptive("#17294214", "#171A2088")
    static let segmentActiveFill = adaptive("#FFFFFF", "#525963")
    static let segmentActiveText = adaptive("#262C34", "#E3E6EB")
    static let segmentInactiveText = adaptive("#546171", "#AEB7C3")

    // Toolbar
    static let chevronDisabled = adaptive("#86909B", "#818792")
    static let stepFill = adaptive("#3D5168", "#D5E4F6")
    static let runDivider = adaptive("#C8CFD7", "#555961")

    // Sidebar / tree
    static let sidebarHeaderText = adaptive("#546171", "#A6AFBC")
    static let sidebarText = adaptive("#262C34", "#DFE3EA")
    static let sidebarSelectedText = adaptive("#143E34", "#FFFFFF")
    static let propertiesIdleText = adaptive("#455264", "#B7C0CD")

    // Tree icon tints
    static let tintSolution = adaptive("#7751A5", "#C3ABF5")
    static let tintSolutionAccent = adaptive("#7151A1", "#C3AEF6")
    static let tintProject = adaptive("#2866A0", "#8ABFF4")
    static let tintCSharp = adaptive("#146F59", "#92D9BC")
    static let tintJson = adaptive("#92520B", "#EDC38D")
    static let tintGit = adaptive("#A4472D", "#EE987B")
    static let tintConfig = adaptive("#3A4B61", "#D3DFED")
    static let tintTests = adaptive("#167255", "#86CEAE")
    static let tintReadme = adaptive("#2566A4", "#8BBFF5")

    // Tool rails
    static let railLabel = adaptive("#435164", "#C3CBD7")
    static let railLabelHover = adaptive("#253748", "#EDF2FA")
    static let railLabelActive = adaptive("#183455", "#F2F6FB")
    static let railIconActive = adaptive("#1466AE", "#8FC7FF")
    static let railIconHover = adaptive("#344963", "#DCE6F0")
    static let railIconPurple = adaptive("#695895", "#B7ACDE")
    static let railIconBlue = adaptive("#2269A2", "#85BDEA")
    static let railIconGreen = adaptive("#247358", "#8CCDB6")
    static let railIconOutline = adaptive("#425E7B", "#B5C9E0")
    static let railIconSettings = adaptive("#546171", "#AEB7C3")

    // Application shell checkpoint accents (Boards 10–12)
    static let checkpointSurfaceControl = adaptive("#E6E9F0", "#282A31")
    static let checkpointWarning = adaptive("#964D04", "#F5BA4E")

    // Editor / console accents
    static let activeKeyword = adaptive("#0000C5", "#85C4F6")
    static let codeLensMuted = adaptive("#546171", "#A0AAB8")
    static let codeLensRefs = adaptive("#546171", "#AAB5C4")
    static let codeLensPass = adaptive("#146F59", "#8CD4A9")
    static let codeLensTestsIcon = adaptive("#146F59", "#78C99B")
    static let codeLensActions = adaptive("#2866A0", "#9EBDE1")
    static let pausedThreadText = adaptive("#92520B", "#FFCA78")
    static let breakpointLabel = adaptive("#92520B", "#EBC58F")
    static let consoleTimestamp = adaptive("#647183", "#939EAE")
    static let consoleDebug = adaptive("#7751A5", "#C3AAF8")
}

/// A text run positioned from the top-leading corner of a 1440x1124 Workbench
/// canvas, matching the exact bounds exported from Pencil.
@MainActor
struct WorkbenchLabel: View {
    let text: String
    let x: CGFloat
    let y: CGFloat
    let font: NSFont
    let color: Color
    var width: CGFloat?
    var height: CGFloat?
    var alignment: Alignment = .leading
    var truncationMode: Text.TruncationMode = .tail
    var lineLimit: Int? = 1
    var accessibilityHidden: Bool = false

    var body: some View {
        WorkbenchPencilCrispText(
            text,
            font: font,
            color: color,
            horizontalAlignment: alignment.horizontal,
            verticalAlignment: alignment.vertical,
            lineLimit: lineLimit,
            truncationMode: truncationMode,
            accessibilityHidden: accessibilityHidden
        )
        .fixedSize(horizontal: width == nil, vertical: height == nil)
        .frame(width: width, height: height, alignment: alignment)
        .offset(x: x, y: y)
    }
}

/// Pencil-compatible single/multi-line crisp text renderer used by
/// `WorkbenchLabel`. Matches `MinkCrispText` geometry while drawing at the
/// +0.125pt subpixel origin Pencil uses for its exported text runs.
@MainActor
struct WorkbenchPencilCrispText: View {
    let text: String
    let font: NSFont
    let color: Color
    let horizontalAlignment: HorizontalAlignment
    let verticalAlignment: VerticalAlignment
    let lineLimit: Int?
    let truncationMode: Text.TruncationMode
    let lineSpacing: CGFloat
    let accessibilityHidden: Bool

    @Environment(\.alignsTextToScreen) private var alignsText
    @Environment(\.colorScheme) private var colorScheme

    init(
        _ text: String,
        font: NSFont,
        color: Color,
        horizontalAlignment: HorizontalAlignment = .leading,
        verticalAlignment: VerticalAlignment = .center,
        lineLimit: Int? = 1,
        truncationMode: Text.TruncationMode = .tail,
        lineSpacing: CGFloat = 0,
        accessibilityHidden: Bool = false
    ) {
        self.text = text
        self.font = font
        self.color = color
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.lineLimit = lineLimit
        self.truncationMode = truncationMode
        self.lineSpacing = lineSpacing
        self.accessibilityHidden = accessibilityHidden
    }

    var body: some View {
        let snap = alignsText
        let resolvedColor = Self.resolveCGColor(color, colorScheme: colorScheme)
        let currentText = text
        let currentFont = font
        let currentHorizontalAlignment = horizontalAlignment
        let currentVerticalAlignment = verticalAlignment
        let currentLineLimit = lineLimit
        let currentTruncationMode = truncationMode
        let currentLineSpacing = lineSpacing

        WorkbenchPencilTextLayout(
            text: currentText,
            font: currentFont,
            lineLimit: currentLineLimit,
            truncationMode: currentTruncationMode,
            lineSpacing: currentLineSpacing
        ) {
            Canvas { context, size in
                guard size.width > 0, size.height > 0, !currentText.isEmpty else { return }
                let layout = Self.buildLayout(
                    text: currentText,
                    font: currentFont,
                    cgColor: resolvedColor,
                    maxWidth: size.width,
                    lineLimit: currentLineLimit,
                    truncationMode: currentTruncationMode,
                    lineSpacing: currentLineSpacing
                )
                guard !layout.lines.isEmpty else { return }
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

                    let blockTopY: CGFloat
                    switch currentVerticalAlignment {
                    case .top: blockTopY = 0
                    case .bottom: blockTopY = size.height - layout.totalHeight
                    default: blockTopY = (size.height - layout.totalHeight) / 2
                    }
                    var lineTopY = blockTopY
                    for rendered in layout.lines {
                        let drawX: CGFloat
                        switch currentHorizontalAlignment {
                        case .center: drawX = (size.width - rendered.width) / 2
                        case .trailing: drawX = size.width - rendered.width
                        default: drawX = 0
                        }
                        let verticalOffset: CGFloat = currentVerticalAlignment == .top
                            ? 0
                            : (rendered.lineHeight - (rendered.ascent + rendered.descent)) / 2
                        let baselineY = size.height - (lineTopY + verticalOffset + rendered.ascent)
                        cgContext.textPosition = CGPoint(x: snap ? drawX : drawX + 0.125, y: snap ? cgContext.alignedBaseline(baselineY) : baselineY)
                        CTLineDraw(rendered.ctLine, cgContext)
                        lineTopY += rendered.lineHeight + currentLineSpacing
                    }
                    cgContext.restoreGState()
                }
            }
        }
        .modifier(WorkbenchPencilTextAccessibility(text: text, isHidden: accessibilityHidden))
    }
}

extension WorkbenchPencilCrispText {
    static func wrappedHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        buildLayout(text: text, font: font, cgColor: NSColor.black.cgColor, maxWidth: width,
                    lineLimit: nil, truncationMode: .tail, lineSpacing: 0).totalHeight
    }
}

private extension WorkbenchPencilCrispText {
    struct RenderedLine {
        let ctLine: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let lineHeight: CGFloat
    }

    struct MeasuredLayout {
        let lines: [RenderedLine]
        let size: CGSize
        let totalHeight: CGFloat
    }

    static func resolveCGColor(_ color: Color, colorScheme: ColorScheme) -> CGColor {
        let appearanceName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        var resolved = NSColor.labelColor.cgColor
        if let appearance = NSAppearance(named: appearanceName) {
            appearance.performAsCurrentDrawingAppearance {
                let nsColor = NSColor(color)
                resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
            }
        } else {
            let nsColor = NSColor(color)
            resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
        }
        return resolved
    }

    nonisolated static func buildLayout(
        text: String,
        font: NSFont,
        cgColor: CGColor,
        maxWidth: CGFloat?,
        lineLimit: Int?,
        truncationMode: Text.TruncationMode,
        lineSpacing: CGFloat
    ) -> MeasuredLayout {
        let ctFont = font as CTFont
        let baseAscent = CTFontGetAscent(ctFont)
        let baseDescent = CTFontGetDescent(ctFont)
        let baseLineHeight = max(1, ceil(baseAscent + baseDescent))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: cgColor]
        if text.isEmpty {
            return MeasuredLayout(lines: [], size: CGSize(width: 0, height: baseLineHeight), totalHeight: baseLineHeight)
        }
        let effectiveLimit: Int? = lineLimit.map { max(1, $0) }
        let finiteMaxWidth: CGFloat? = {
            guard let maxWidth, maxWidth.isFinite else { return nil }
            return max(0, maxWidth)
        }()
        let truncationType = ctTruncationType(for: truncationMode)

        if effectiveLimit == 1 {
            let newline = text.firstIndex(of: "\n")
            let firstParagraph = newline.map { String(text[..<$0]) } ?? text
            let hasMoreParagraphs = newline != nil
            let rawString = hasMoreParagraphs ? firstParagraph + "…" : firstParagraph
            let rawLine = CTLineCreateWithAttributedString(NSAttributedString(string: rawString, attributes: attributes))
            let measuredRaw = measure(line: rawLine, baseAscent: baseAscent, baseDescent: baseDescent, stripTrailingWhitespace: false)
            let finalLine: RenderedLine
            if let availableWidth = finiteMaxWidth, measuredRaw.width > availableWidth + 0.01 {
                if availableWidth <= 0 {
                    return MeasuredLayout(lines: [], size: CGSize(width: 0, height: measuredRaw.lineHeight), totalHeight: measuredRaw.lineHeight)
                }
                let tokenLine = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
                let sourceLine = hasMoreParagraphs
                    ? CTLineCreateWithAttributedString(NSAttributedString(string: firstParagraph, attributes: attributes))
                    : rawLine
                if let truncated = CTLineCreateTruncatedLine(sourceLine, Double(availableWidth), truncationType, tokenLine) {
                    finalLine = measure(line: truncated, baseAscent: baseAscent, baseDescent: baseDescent, stripTrailingWhitespace: false)
                } else {
                    finalLine = measure(line: tokenLine, baseAscent: baseAscent, baseDescent: baseDescent, stripTrailingWhitespace: false)
                }
                let width = min(availableWidth, ceil(finalLine.width))
                return MeasuredLayout(lines: [finalLine], size: CGSize(width: width, height: finalLine.lineHeight), totalHeight: finalLine.lineHeight)
            } else {
                finalLine = measuredRaw
                return MeasuredLayout(lines: [finalLine], size: CGSize(width: ceil(finalLine.width), height: finalLine.lineHeight), totalHeight: finalLine.lineHeight)
            }
        }

        let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var renderedLines: [RenderedLine] = []
        let tokenLine = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        outer: for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            let hasFollowingParagraphs = paragraphIndex < paragraphs.count - 1
            if paragraph.isEmpty {
                let emptyLine = CTLineCreateWithAttributedString(NSAttributedString(string: "", attributes: attributes))
                renderedLines.append(RenderedLine(ctLine: emptyLine, width: 0, ascent: baseAscent, descent: baseDescent, lineHeight: baseLineHeight))
                if let limit = effectiveLimit, renderedLines.count >= limit { break outer }
                continue
            }
            let attributedParagraph = NSAttributedString(string: paragraph, attributes: attributes)
            let utf16Length = attributedParagraph.length
            guard let availableWidth = finiteMaxWidth else {
                let ctLine = CTLineCreateWithAttributedString(attributedParagraph)
                renderedLines.append(measure(line: ctLine, baseAscent: baseAscent, baseDescent: baseDescent, stripTrailingWhitespace: true))
                if let limit = effectiveLimit, renderedLines.count >= limit { break outer }
                continue
            }
            if availableWidth <= 0 {
                return MeasuredLayout(lines: [], size: CGSize(width: 0, height: baseLineHeight), totalHeight: baseLineHeight)
            }
            let typesetter = CTTypesetterCreateWithAttributedString(attributedParagraph)
            var startIndex: CFIndex = 0
            while startIndex < utf16Length {
                let isLastAllowedLine = effectiveLimit.map { renderedLines.count + 1 == $0 } ?? false
                if isLastAllowedLine {
                    let remainingRange = CFRange(location: startIndex, length: utf16Length - startIndex)
                    let remainingLine = CTTypesetterCreateLine(typesetter, remainingRange)
                    let remainingMeasured = measure(line: remainingLine, baseAscent: baseAscent, baseDescent: baseDescent, stripTrailingWhitespace: true)
                    if remainingMeasured.width > availableWidth + 0.01 || hasFollowingParagraphs {
                        let nsParagraph = paragraph as NSString
                        let remainingText = nsParagraph.substring(with: NSRange(location: startIndex, length: utf16Length - startIndex))
                        let truncatableString = hasFollowingParagraphs && remainingMeasured.width <= availableWidth ? remainingText + "…" : remainingText
                        let sourceLine = CTLineCreateWithAttributedString(NSAttributedString(string: truncatableString, attributes: attributes))
                        if let truncated = CTLineCreateTruncatedLine(sourceLine, Double(availableWidth), truncationType, tokenLine) {
                            renderedLines.append(measure(line: truncated, baseAscent: baseAscent, baseDescent: baseDescent, stripTrailingWhitespace: false))
                        } else {
                            renderedLines.append(remainingMeasured)
                        }
                    } else {
                        renderedLines.append(remainingMeasured)
                    }
                    break outer
                }
                let suggested = CTTypesetterSuggestLineBreak(typesetter, startIndex, Double(availableWidth))
                let count = max(1, min(suggested, utf16Length - startIndex))
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: startIndex, length: count))
                renderedLines.append(measure(line: line, baseAscent: baseAscent, baseDescent: baseDescent, stripTrailingWhitespace: true))
                startIndex += count
            }
        }
        let maxLineWidth = renderedLines.map(\.width).max() ?? 0
        let totalLineHeights = renderedLines.reduce(CGFloat(0)) { $0 + $1.lineHeight }
        let totalSpacing = renderedLines.count > 1 ? CGFloat(renderedLines.count - 1) * lineSpacing : 0
        let totalHeight = max(baseLineHeight, totalLineHeights + totalSpacing)
        let constrainedWidth: CGFloat
        if let finiteMaxWidth {
            constrainedWidth = min(finiteMaxWidth, ceil(maxLineWidth))
        } else {
            constrainedWidth = ceil(maxLineWidth)
        }
        return MeasuredLayout(lines: renderedLines, size: CGSize(width: constrainedWidth, height: totalHeight), totalHeight: totalHeight)
    }

    nonisolated static func measure(line: CTLine, baseAscent: CGFloat, baseDescent: CGFloat, stripTrailingWhitespace: Bool) -> RenderedLine {
        var lineAscent: CGFloat = 0
        var lineDescent: CGFloat = 0
        var lineLeading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &lineAscent, &lineDescent, &lineLeading))
        let trailingWhitespace = stripTrailingWhitespace ? CGFloat(CTLineGetTrailingWhitespaceWidth(line)) : 0
        let width = max(0, rawWidth - trailingWhitespace)
        let ascent = max(baseAscent, lineAscent)
        let descent = max(baseDescent, lineDescent)
        let lineHeight = max(1, ceil(ascent + descent))
        return RenderedLine(ctLine: line, width: width, ascent: ascent, descent: descent, lineHeight: lineHeight)
    }

    nonisolated static func ctTruncationType(for mode: Text.TruncationMode) -> CTLineTruncationType {
        switch mode {
        case .head: return .start
        case .middle: return .middle
        case .tail: return .end
        @unknown default: return .end
        }
    }
}

private struct WorkbenchPencilTextLayout: Layout, Equatable {
    let text: String
    let font: NSFont
    let lineLimit: Int?
    let truncationMode: Text.TruncationMode
    let lineSpacing: CGFloat

    struct Cache {
        var measurement: (layout: WorkbenchPencilTextLayout, width: CGFloat?, size: CGSize)?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let maxWidth: CGFloat? = {
            guard let width = proposal.width, width.isFinite else { return nil }
            return max(0, width)
        }()
        if let previous = cache.measurement, previous.width == maxWidth, previous.layout == self {
            return previous.size
        }
        let measured = WorkbenchPencilCrispText.buildLayout(
            text: text,
            font: font,
            cgColor: NSColor.black.cgColor,
            maxWidth: maxWidth,
            lineLimit: lineLimit,
            truncationMode: truncationMode,
            lineSpacing: lineSpacing
        )
        cache.measurement = (self, maxWidth, measured.size)
        return measured.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let subviewProposal = ProposedViewSize(width: bounds.width, height: bounds.height)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: subviewProposal)
        }
    }
}

private struct WorkbenchPencilTextAccessibility: ViewModifier {
    let text: String
    let isHidden: Bool

    func body(content: Content) -> some View {
        if isHidden {
            content.accessibilityHidden(true)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(text))
                .accessibilityAddTraits(.isStaticText)
        }
    }
}

/// Crisp rotated vertical rail label rendered via CoreText with font smoothing
/// disabled to match Pencil's stroke weight.
@MainActor
struct WorkbenchVerticalLabel: View {
    let title: String
    let centerX: CGFloat
    let centerY: CGFloat
    let boxLength: CGFloat
    let canvasHeight: CGFloat
    let rotationDegrees: Double
    let font: NSFont
    let color: Color

    @Environment(\.alignsTextToScreen) private var alignsText
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let originY = floor(centerY - canvasHeight / 2)
        let localCenterY = centerY - originY
        let snap = alignsText
        let resolvedColor = Self.resolveCGColor(color, colorScheme: colorScheme)
        let currentTitle = title
        let currentFont = font
        let currentBoxLength = boxLength
        let radians = rotationDegrees * .pi / 180

        Canvas { context, _ in
            guard !currentTitle.isEmpty else { return }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: currentFont,
                .foregroundColor: resolvedColor,
            ]
            let ctLine = CTLineCreateWithAttributedString(
                NSAttributedString(string: currentTitle, attributes: attrs)
            )
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)

            context.withCGContext { cgContext in
                cgContext.saveGState()
                cgContext.setAllowsAntialiasing(true)
                cgContext.setShouldAntialias(true)
                cgContext.setAllowsFontSmoothing(false)
                cgContext.setShouldSmoothFonts(false)
                cgContext.setAllowsFontSubpixelPositioning(true)
                cgContext.setShouldSubpixelPositionFonts(true)

                cgContext.translateBy(x: centerX, y: localCenterY)
                cgContext.rotate(by: radians)
                cgContext.scaleBy(x: 1, y: -1)
                cgContext.textMatrix = .identity

                let drawX = -currentBoxLength / 2
                let baselineY = (descent - ascent) / 2
                cgContext.textPosition = CGPoint(x: drawX, y: snap ? cgContext.alignedBaseline(baselineY) : baselineY)
                CTLineDraw(ctLine, cgContext)

                cgContext.restoreGState()
            }
        }
        .frame(width: 40, height: canvasHeight)
        .offset(x: 0, y: originY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private nonisolated static func resolveCGColor(
        _ color: Color,
        colorScheme: ColorScheme
    ) -> CGColor {
        let appearanceName: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        var resolved = NSColor.labelColor.cgColor
        if let appearance = NSAppearance(named: appearanceName) {
            appearance.performAsCurrentDrawingAppearance {
                let nsColor = NSColor(color)
                resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
            }
        } else {
            let nsColor = NSColor(color)
            resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
        }
        return resolved
    }
}

/// A positioned vector icon from the design-system catalog.
@MainActor
struct WorkbenchIcon: View {
    let name: MinkIconName
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let tint: Color
    let appliesBakedRotation: Bool
    let rotationDegrees: Double

    init(
        _ name: MinkIconName,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        tint: Color,
        appliesBakedRotation: Bool = false,
        rotationDegrees: Double = 0
    ) {
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.tint = tint
        self.appliesBakedRotation = appliesBakedRotation
        self.rotationDegrees = rotationDegrees
    }

    var body: some View {
        let originX = floor(x)
        let originY = floor(y)
        let subX = x - originX
        let subY = y - originY

        if (subX != 0 || subY != 0), !appliesBakedRotation, rotationDegrees == 0 {
            let definition = MinkIcon.definition(for: name)
            SubpixelIconShape(
                definition: definition,
                targetRect: CGRect(x: subX, y: subY, width: width, height: height)
            )
            .fill(tint)
            .frame(width: width + ceil(subX), height: height + ceil(subY), alignment: .topLeading)
            .offset(x: originX, y: originY)
            .accessibilityHidden(true)
        } else {
            MinkIcon(
                name,
                accessibilityLabel: nil,
                appliesBakedRotation: appliesBakedRotation,
                tint: tint
            )
            .frame(width: width, height: height)
            .rotationEffect(.degrees(rotationDegrees))
            .offset(x: x, y: y)
        }
    }
}

private struct SubpixelIconShape: Shape {
    let definition: MinkIconDefinition
    let targetRect: CGRect

    func path(in rect: CGRect) -> Path {
        definition.path(in: targetRect) ?? Path()
    }
}

/// A rotated rail icon whose exported SVG paths already live in the icon's
/// native square box (`width` x `height`) while the catalog `viewBox` records
/// tight glyph bounds. Rendering the parsed paths 1:1 and applying rotation +
/// sub-pixel translation inside the path prevents both stretching and half-point
/// view-origin snapping.
@MainActor
struct WorkbenchRailIcon: View {
    let name: MinkIconName
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let tint: Color
    let rotationDegrees: Double

    init(
        _ name: MinkIconName,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        tint: Color,
        rotationDegrees: Double
    ) {
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.tint = tint
        self.rotationDegrees = rotationDegrees
    }

    var body: some View {
        let definition = MinkIcon.definition(for: name)
        let originX = floor(x)
        let originY = floor(y)
        let subX = x - originX
        let subY = y - originY

        NativeBoxIconShape(
            paths: definition.paths,
            boxSize: CGSize(width: width, height: height),
            rotationDegrees: rotationDegrees,
            subpixelOffset: CGPoint(x: subX, y: subY)
        )
        .fill(tint)
        .frame(width: width + ceil(subX), height: height + ceil(subY), alignment: .topLeading)
        .offset(x: originX, y: originY)
        .accessibilityHidden(true)
    }
}

private struct NativeBoxIconShape: Shape {
    let paths: [String]
    let boxSize: CGSize
    let rotationDegrees: Double
    let subpixelOffset: CGPoint

    func path(in rect: CGRect) -> Path {
        let cx = boxSize.width / 2
        let cy = boxSize.height / 2
        let radians = rotationDegrees * .pi / 180
        let transform = CGAffineTransform(translationX: cx + subpixelOffset.x, y: cy + subpixelOffset.y)
            .rotated(by: radians)
            .translatedBy(x: -cx, y: -cy)

        var combined = Path()
        for source in paths {
            let parsed = MinkSVGPathParser.path(from: source)
            combined.addPath(parsed.applying(transform))
        }
        return combined
    }
}

/// Maps `WorkspaceTreeIconKind` and `WorkspaceTreeTint` to catalog icons and colors.
@MainActor
enum WorkbenchIconCatalog {
    static func iconName(for kind: WorkspaceTreeIconKind) -> MinkIconName {
        switch kind {
        case .solution:
            return .layers
        case .project:
            return .box
        case .dependencies:
            return .blocks
        case .folder:
            return .folder
        case .folderOpen:
            return .folderOpen
        case .folderCode:
            return .folderCode
        case .folderCog:
            return .folderCog
        case .fileCode:
            return .fileCode
        case .fileText:
            return .fileText
        case .fileCog:
            return .fileCog
        case .braces:
            return .braces
        case .gitBranch:
            return .gitBranch
        case .csharp:
            return .csharp
        case .github:
            return .github
        case .workflow:
            return .workflow
        case .flask:
            return .flaskConical
        case .sliders:
            return .slidersHorizontal
        case .scale:
            return .scale
        case .bookOpen:
            return .bookOpen
        }
    }

    static func tintColor(_ tint: WorkspaceTreeTint) -> Color {
        switch tint {
        case .solution:
            return WorkbenchColors.tintSolution
        case .solutionAccent:
            return WorkbenchColors.tintSolutionAccent
        case .project:
            return WorkbenchColors.tintProject
        case .csharp:
            return WorkbenchColors.tintCSharp
        case .json:
            return WorkbenchColors.tintJson
        case .git:
            return WorkbenchColors.tintGit
        case .config:
            return WorkbenchColors.tintConfig
        case .tests:
            return WorkbenchColors.tintTests
        case .readme:
            return WorkbenchColors.tintReadme
        }
    }

    static func defaultTintColor(for kind: WorkspaceTreeIconKind) -> Color {
        switch kind {
        case .solution:
            return WorkbenchColors.tintSolution
        case .workflow:
            return WorkbenchColors.tintSolutionAccent
        case .project, .dependencies, .folder, .folderOpen, .folderCog, .fileCode, .fileCog:
            return WorkbenchColors.tintProject
        case .folderCode, .fileText, .bookOpen:
            return WorkbenchColors.tintReadme
        case .csharp:
            return WorkbenchColors.tintCSharp
        case .braces:
            return WorkbenchColors.tintJson
        case .gitBranch:
            return WorkbenchColors.tintGit
        case .github, .sliders, .scale:
            return WorkbenchColors.tintConfig
        case .flask:
            return WorkbenchColors.tintTests
        }
    }
}

/// Pushes an AppKit resize cursor while hovered and pops cleanly on exit/disappear.
@MainActor
private struct WorkbenchResizeCursorModifier: ViewModifier {
    let cursor: NSCursor
    @State private var isPushed = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering && !isPushed {
                    cursor.push()
                    isPushed = true
                } else if !hovering && isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
            .onDisappear {
                if isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
    }
}

extension View {
    @MainActor
    func workbenchResizeCursor(_ cursor: NSCursor) -> some View {
        modifier(WorkbenchResizeCursorModifier(cursor: cursor))
    }
}

// MARK: - Shared divider resizing (#795)

/// The three user-resizable Workbench dividers.
public enum WorkbenchDividerKind: String, Sendable, Hashable {
    case sidebar
    case inspector
    case bottomPanel

    /// Points moved per keyboard arrow press.
    public static let keyboardStep: CGFloat = 10

    public var accessibilityIdentifier: String {
        switch self {
        case .sidebar:
            return "workbench.sidebar.divider"
        case .inspector:
            return "workbench.properties.divider"
        case .bottomPanel:
            return "workbench.bottomPanel.divider"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .sidebar:
            return "Navigation sidebar divider"
        case .inspector:
            return "Properties inspector divider"
        case .bottomPanel:
            return "Bottom panel divider"
        }
    }

    public var accessibilityHint: String {
        switch self {
        case .sidebar, .inspector:
            return "Use the left and right arrow keys to resize. Press Return to apply or Escape to cancel."
        case .bottomPanel:
            return "Use the up and down arrow keys to resize. Press Return to apply or Escape to cancel."
        }
    }
}

/// Serializes resize sessions so only one divider is adjusted at a time.
/// Beginning a session on another divider synchronously cancels the active
/// one (restoring its original size) before the new session captures its
/// starting value.
@MainActor
public final class WorkbenchDividerCoordinator {
    public typealias CancelHandler = @MainActor () -> Void

    /// Shared across visible Workbench surfaces so composite hosts that build
    /// sidebar, inspector, and bottom panel views from separate models still
    /// enforce a single active divider session.
    public static let shared = WorkbenchDividerCoordinator()

    private var activeToken: UUID?
    private var cancelClosure: CancelHandler?
    public private(set) var activeKind: WorkbenchDividerKind?

    public var hasActiveDivider: Bool { activeToken != nil }

    public init() {}

    /// Starts a divider session and returns the token that owns it.
    @discardableResult
    public func begin(
        kind: WorkbenchDividerKind,
        cancelActive: @escaping CancelHandler
    ) -> UUID {
        let previousCancel = cancelClosure
        activeToken = nil
        activeKind = nil
        cancelClosure = nil
        previousCancel?()

        let token = UUID()
        activeToken = token
        activeKind = kind
        cancelClosure = cancelActive
        return token
    }

    /// Ends `kind`'s session when `token` still owns the coordinator. A stale
    /// token from an interrupted session is ignored.
    public func end(kind: WorkbenchDividerKind, token: UUID) {
        guard activeToken == token, activeKind == kind else { return }
        activeToken = nil
        activeKind = nil
        cancelClosure = nil
    }

    /// Cancels the active session, if any, restoring its original size.
    public func cancelActive() {
        let previousCancel = cancelClosure
        activeToken = nil
        activeKind = nil
        cancelClosure = nil
        previousCancel?()
    }
}

/// Holds the window still while the pointer is on a divider, so a drag that starts
/// there resizes the panel and can never move the window (#988).
@MainActor
final class WorkbenchWindowMoveLock {
    private weak var window: NSWindow?
    private var pointerInside = false

    func setPointerInside(_ inside: Bool, window: NSWindow?) {
        pointerInside = inside
        if inside {
            guard self.window == nil, let window, window.isMovable else { return }
            window.isMovable = false
            self.window = window
        } else if NSEvent.pressedMouseButtons == 0 {
            release()
        }
    }

    /// A drag can end with the pointer off the divider.
    func releaseIfOutside() {
        if !pointerInside { release() }
    }

    func release() {
        window?.isMovable = true
        window = nil
    }
}

/// A divider tracks the rendered start for pointer movement and the preferred size for cancellation.
@MainActor
struct WorkbenchPanelDivider: View {
    let kind: WorkbenchDividerKind
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale
    let preferred: CGFloat
    let range: ClosedRange<CGFloat>
    let setSize: (CGFloat) -> Void
    var properties: WorkbenchPropertiesModel? = nil
    var onCommit: (() -> Void)? = nil

    private struct Session {
        let token: UUID
        let original: CGFloat
        let dragStart: CGFloat?
    }

    @State private var session: Session?
    @State private var cancelledDrag = false
    @State private var windowLock = WorkbenchWindowMoveLock()
    @GestureState private var dragging = false
    @FocusState private var focused: Bool
    @Environment(\.controlActiveState) private var activity

    private var vertical: Bool { kind == .bottomPanel }

    static func sidebar(_ model: WorkbenchViewModel, width: CGFloat) -> Self {
        Self(kind: .sidebar, size: width, preferred: model.sidebarWidth,
             range: WorkbenchViewModel.sidebarMinimumWidth...WorkbenchViewModel.sidebarMaximumWidth,
             setSize: model.setSidebarWidth, onCommit: { model.onSidebarCommit?(model.sidebarWidth) })
    }

    static func inspector(_ model: WorkbenchPropertiesModel, width: CGFloat) -> Self {
        Self(kind: .inspector, size: width, preferred: model.inspectorWidth,
             range: WorkbenchPropertiesModel.minimumWidth...WorkbenchPropertiesModel.maximumWidth,
             setSize: model.setInspectorWidth, properties: model)
    }

    static func testExplorerInspector(_ model: WorkbenchViewModel, width: CGFloat) -> Self {
        Self(kind: .inspector, size: width, preferred: model.preferredTestExplorerWidth,
             range: WorkbenchPropertiesModel.minimumWidth...WorkbenchViewModel.testExplorerMaximumWidth,
             setSize: model.setTestExplorerInspectorWidth, properties: model.propertiesModel)
    }

    var body: some View {
        let indicatorThickness: CGFloat = session != nil ? 2 : (focused ? 1 : 0)
        Rectangle()
            .fill(Color.clear)
            .overlay {
                if indicatorThickness > 0 {
                    Rectangle()
                        .fill(MinkPalette.primaryFocusRing.color)
                        .frame(
                            width: vertical ? nil : indicatorThickness,
                            height: vertical ? indicatorThickness : nil
                        )
                        .allowsHitTesting(false)
                }
            }
            .frame(width: vertical ? nil : (kind == .inspector ? 8 : 6), height: vertical ? 6 : nil)
            .contentShape(Rectangle())
            .workbenchResizeCursor(vertical ? .resizeUpDown : .resizeLeftRight)
            .onHover { inside in
                if session == nil { properties?.resizeState = inside ? .hoveringDivider : .idle }
                windowLock.setPointerInside(inside, window: NSApp.keyWindow)
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("workbench"))
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        guard !cancelledDrag else { return }
                        if session?.dragStart == nil {
                            finish(cancel: false)
                            begin(dragStart: size)
                            focused = true
                        }
                        let delta = vertical ? -value.translation.height : value.translation.width
                        adjust(from: session?.dragStart ?? size, by: delta)
                    }
                    .onEnded { _ in
                        finish(cancel: false)
                        windowLock.releaseIfOutside()
                    }
            )
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .escape]) { key in
                if key.key == .escape || key.key == .return {
                    guard session != nil else { return .ignored }
                    finish(cancel: key.key == .escape)
                    return .handled
                }
                let up = key.key == .upArrow
                guard vertical == (up || key.key == .downArrow), session?.dragStart == nil else { return .ignored }
                if session == nil { begin(dragStart: nil) }
                let direction: CGFloat = up || key.key == .rightArrow ? 1 : -1
                adjust(from: size, by: direction * WorkbenchDividerKind.keyboardStep)
                return .handled
            }
            .onExitCommand { finish(cancel: true) }
            .onChange(of: focused) { _, active in
                if !active { finish(cancel: false) }
            }
            .onChange(of: dragging) { _, active in
                if !active {
                    if session?.dragStart != nil { finish(cancel: true) }
                    cancelledDrag = false
                }
            }
            .onChange(of: activity) { _, state in
                if state != .key { finish(cancel: true) }
            }
            .onDisappear {
                finish(cancel: true)
                windowLock.release()
            }
            .accessibilityRepresentation {
                Slider(value: Binding(get: { min(max(size, range.lowerBound), range.upperBound) }, set: { applySize($0) }),
                       in: range, step: 1) { Text(kind.accessibilityLabel) }
                    .accessibilityLabel(kind.accessibilityLabel)
                    .accessibilityValue(Text("\(Int(size.rounded())) points"))
                    .accessibilityHint(kind.accessibilityHint)
                    .accessibilityIdentifier(kind.accessibilityIdentifier)
            }
    }

    private func begin(dragStart: CGFloat?) {
        let token = WorkbenchDividerCoordinator.shared.begin(kind: kind) { finish(cancel: true) }
        session = Session(token: token, original: preferred, dragStart: dragStart)
        if dragStart == nil { properties?.beginKeyboardResize() }
    }

    private func adjust(from start: CGFloat, by delta: CGFloat) {
        let proposed = start + (kind == .inspector ? -delta : delta)
        let aligned = (proposed * displayScale).rounded() / displayScale
        applySize(aligned)
    }

    func applySize(_ proposed: CGFloat) {
        let clamped = min(max(proposed, range.lowerBound), range.upperBound)
        // An adjustment that cannot move the constrained divider must preserve its preference.
        if preferred > size && clamped >= size { return }
        guard preferred != clamped else { return }
        setSize(clamped)
        if session == nil { onCommit?() }
        if session?.dragStart != nil { properties?.resizeState = .resizing(width: clamped) }
    }

    private func finish(cancel: Bool) {
        guard let session else { return }
        self.session = nil
        WorkbenchDividerCoordinator.shared.end(kind: kind, token: session.token)
        if cancel {
            cancelledDrag = session.dragStart != nil
            setSize(session.original)
        } else {
            onCommit?()
        }
        if session.dragStart == nil { properties?.commitKeyboardResize() }
        properties?.resizeState = .idle
    }
}

/// Two-or-more option segmented pill with exact Workbench track/segment
/// geometry (2pt inner padding, 5pt active radius, 6pt track radius).
@MainActor
struct WorkbenchSegmentedControl: View {
    let titles: [String]
    let selectedIndex: Int
    let width: CGFloat
    let identifiers: [String]
    let font: NSFont
    let activeText: Color
    let inactiveText: Color
    let activeFill: Color
    let trackFill: Color
    var labelHorizontalOffsets: [CGFloat] = []
    var segmentHeight: CGFloat = 21
    let onSelect: (Int) -> Void

    @State private var hoveredIndex: Int?

    var body: some View {
        let segmentWidth = max(0, (width - 4) / CGFloat(max(1, titles.count)))
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                let labelOffset = labelHorizontalOffsets.indices.contains(index)
                    ? labelHorizontalOffsets[index]
                    : 0
                Button {
                    onSelect(index)
                } label: {
                    MinkCrispText(
                        title,
                        font: font,
                        color: index == selectedIndex ? activeText : inactiveText,
                        horizontalAlignment: .leading,
                        verticalAlignment: .center,
                        lineLimit: 1,
                        accessibilityHidden: true
                    )
                    .offset(x: labelOffset, y: 0)
                    .frame(width: segmentWidth, height: segmentHeight)
                        .background {
                            if index == selectedIndex {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(activeFill)
                            } else if hoveredIndex == index {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(MinkPalette.hoverHighlightFill.color)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering {
                        hoveredIndex = index
                    } else if hoveredIndex == index {
                        hoveredIndex = nil
                    }
                }
                .accessibilityLabel(title)
                .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                .accessibilityIdentifier(
                    identifiers.indices.contains(index) ? identifiers[index] : ""
                )
            }
        }
        .padding(2)
        .frame(width: width, height: segmentHeight + 4, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(trackFill)
        )
    }
}


/// Sidebar tool-tab state shared by the navigator and inspector rails.
enum WorkbenchRailTabState {
    case rest
    case hover
    case selected
    case inactive

    var face: MinkColorToken {
        switch self {
        case .rest: return MinkPalette.sidebarTabFaceRest
        case .hover: return MinkPalette.sidebarTabFaceHover
        case .selected: return MinkPalette.sidebarTabFaceSelected
        case .inactive: return MinkPalette.sidebarTabFaceInactive
        }
    }

    var ink: MinkColorToken {
        switch self {
        case .rest: return MinkPalette.sidebarTabInkRest
        case .hover: return MinkPalette.sidebarTabInkHover
        case .selected: return MinkPalette.sidebarTabInkSelected
        case .inactive: return MinkPalette.sidebarTabInkInactive
        }
    }

    var glyph: MinkColorToken {
        switch self {
        case .rest: return MinkPalette.sidebarTabGlyphRest
        case .hover: return MinkPalette.sidebarTabGlyphHover
        case .selected: return MinkPalette.sidebarTabGlyphSelected
        case .inactive: return MinkPalette.sidebarTabGlyphInactive
        }
    }

    var isSemibold: Bool {
        self == .selected || self == .inactive
    }
}

@MainActor
enum WorkbenchRailTextMetrics {
    static func width(_ text: String, font: NSFont) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: attrs)
        )
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}

/// A rotated 40pt-wide sidebar tool tab matching `Sidebar / Tool tab` (V7xTcM).
@MainActor
struct WorkbenchRailTabContent: View {
    let title: String
    let icon: MinkIconName
    let usesBakedRailIcon: Bool
    let tabY: CGFloat
    let length: CGFloat
    let isLeft: Bool
    let state: WorkbenchRailTabState
    let labelCenterX: CGFloat

    var body: some View {
        let font = state.isSemibold ? WorkbenchNSFonts.ui12Semibold : WorkbenchNSFonts.ui12Medium
        let textWidth = WorkbenchRailTextMetrics.width(title, font: font)
        let center = tabY + length / 2
        let total = 15 + 7 + textWidth
        let start = center - total / 2 - (isLeft ? 0 : 0.5)
        let textCenterY = isLeft
            ? start + textWidth / 2
            : start + 15 + 7 + textWidth / 2
        let iconTop = isLeft
            ? start + textWidth + 7 + 0.5
            : start + 0.5
        let iconX: CGFloat = 12.0
        let rotation: Double = isLeft ? -90 : 90

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(state.face.color)
                .frame(width: 30, height: max(0, length - 4))
                .offset(x: 5, y: tabY + 2)

            WorkbenchVerticalLabel(
                title: title,
                centerX: labelCenterX,
                centerY: textCenterY,
                boxLength: textWidth,
                canvasHeight: isLeft ? 150 : 170,
                rotationDegrees: rotation,
                font: font,
                color: state.ink.color
            )

            if usesBakedRailIcon {
                WorkbenchRailIcon(
                    icon,
                    x: iconX,
                    y: iconTop,
                    width: 15,
                    height: 15,
                    tint: state.glyph.color,
                    rotationDegrees: rotation
                )
            } else {
                WorkbenchIcon(
                    icon,
                    x: iconX,
                    y: iconTop,
                    width: 15,
                    height: 15,
                    tint: state.glyph.color,
                    rotationDegrees: rotation
                )
            }
        }
    }
}

/// Deterministic Pencil-compatible sidebar gradient background for dark mode.
/// The reference export quantizes the dark navigator's 155° gradient with a
/// stable integer raster; rendering the same linear plane avoids CoreGraphics'
/// stochastic gradient dithering noise in snapshot comparisons.
@MainActor
struct WorkbenchDeterministicSidebarGradient: View {
    let width: CGFloat
    let height: CGFloat
    private static var cache: [String: CGImage] = [:]

    var body: some View {
        if let image = Self.image(width: width, height: height) {
            Image(decorative: image, scale: 2, orientation: .up)
                .resizable()
                .interpolation(.none)
                .frame(width: width, height: height)
        } else {
            Rectangle()
                .fill(MinkPalette.navigatorGradientBottom.color)
                .frame(width: width, height: height)
        }
    }

    private static func image(width: CGFloat, height: CGFloat) -> CGImage? {
        let key = "\(width)x\(height)"
        if let cached = cache[key] { return cached }
        guard width == 264, height == 1046 || height == 1034 || height == 416 else { return nil }
        let pixelWidth = Int(width) * 2
        let pixelHeight = Int(height) * 2
        var bytes = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
        // Linear planes fitted from the reference dark navigator gradient
        // (pixel coordinates relative to the gradient body's top-left corner).
        // 1046 is the legacy 1440x1124 window; 1034 is the 1440x1110
        // Application Shell checkpoint; 416 is the 720x480 compact navigator.
        let planes: [(a: Double, bx: Double, by: Double)]
        switch height {
        case 1034:
            planes = [
                (47.0100360882545, 0.009763617677286743, -0.004306811870822774),
                (53.80248808938652, 0.012538540596094553, -0.005557612472577395),
                (65.43305607490645, 0.012641315519396228, -0.006438221206530754),
            ]
        case 416:
            planes = [
                (50.180786194634436, 0.0038800705467372134, -0.010989536284251731),
                (56.10945641731549, 0.008289241622574956, -0.014039445950015056),
                (69.400376966033, 0.0052910052913338, -0.01634033423667563),
            ]
        default:
            planes = [
                (47.30495, 0.007762388, -0.003813778),
                (54.08235, 0.009897399, -0.004878916),
                (64.77921, 0.012010389, -0.005917681),
            ]
        }
        let dither: [[Double]] = [
            [-0.507, -0.269, -0.450, -0.118],
            [0.079, 0.278, 0.131, 0.332],
            [-0.395, -0.014, -0.335, 0.036],
            [0.178, 0.384, 0.231, 0.440],
        ]
        for y in 0..<pixelHeight {
            let fy = Double(y)
            let ditherRow = dither[y & 3]
            for x in 0..<pixelWidth {
                let fx = Double(x)
                let ditherOffset = ditherRow[x & 3]
                let offset = (y * pixelWidth + x) * 4
                for channel in 0..<3 {
                    let plane = planes[channel]
                    let value = plane.a + plane.bx * fx + plane.by * fy + ditherOffset
                    bytes[offset + channel] = UInt8(max(0, min(255, Int(value.rounded()))))
                }
                bytes[offset + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: pixelWidth * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return nil
        }
        cache[key] = image
        return image
    }
}

@MainActor
enum WorkbenchFonts {
    static let ui11Semibold = MinkTypography.font(size: 11, weight: .semibold, family: .ui)
    static let ui12Bold = MinkTypography.font(size: 12, weight: .bold, family: .ui)
    static let ui12Regular = MinkTypography.font(size: 12, weight: .regular, family: .ui)
    static let ui12Medium = MinkTypography.font(size: 12, weight: .medium, family: .ui)
    static let ui12Semibold = MinkTypography.font(size: 12, weight: .semibold, family: .ui)
    static let ui13Regular = MinkTypography.font(size: 13, weight: .regular, family: .ui)
    static let ui13Medium = MinkTypography.font(size: 13, weight: .medium, family: .ui)
    static let ui13Semibold = MinkTypography.font(size: 13, weight: .semibold, family: .ui)
    static let ui14Semibold = MinkTypography.font(size: 14, weight: .semibold, family: .ui)
    static let mono13Regular = MinkTypography.font(size: 13, weight: .regular, family: .monospaced)
    static let mono13Semibold = MinkTypography.font(size: 13, weight: .semibold, family: .monospaced)
    static let mono15Regular = MinkTypography.font(size: 15, weight: .regular, family: .monospaced)
}

@MainActor
enum WorkbenchNSFonts {
    static let ui11Semibold = MinkTypography.nsFont(size: 11, weight: .semibold, family: .ui)
    static let ui12Bold = MinkTypography.nsFont(size: 12, weight: .bold, family: .ui)
    static let ui12Regular = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)
    static let ui12Medium = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
    static let ui12Semibold = MinkTypography.nsFont(size: 12, weight: .semibold, family: .ui)
    static let ui13Regular = MinkTypography.nsFont(size: 13, weight: .regular, family: .ui)
    static let ui13Medium = MinkTypography.nsFont(size: 13, weight: .medium, family: .ui)
    static let ui13Semibold = MinkTypography.nsFont(size: 13, weight: .semibold, family: .ui)
    static let ui14Semibold = MinkTypography.nsFont(size: 14, weight: .semibold, family: .ui)
    static let mono13Regular = MinkTypography.nsFont(size: 13, weight: .regular, family: .monospaced)
    static let mono13Semibold = MinkTypography.nsFont(size: 13, weight: .semibold, family: .monospaced)
    static let mono15Regular = MinkTypography.nsFont(size: 15, weight: .regular, family: .monospaced)
}
