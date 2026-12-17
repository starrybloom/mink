import AppKit
import CoreGraphics
import CoreText
import SwiftUI

private struct ScreenTextAlignmentKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Live windows align text to their backing pixels. Fixed artwork retains its design coordinates.
    public var alignsTextToScreen: Bool {
        get { self[ScreenTextAlignmentKey.self] }
        set { self[ScreenTextAlignmentKey.self] = newValue }
    }
}

extension CGContext {
    public func alignedBaseline(_ y: CGFloat) -> CGFloat {
        let transform = userSpaceToDeviceSpaceTransform
        // The tool rails rotate their labels by a quarter turn.
        let scale: CGFloat
        let origin: CGFloat
        if abs(transform.b) < 0.000001 {
            (scale, origin) = (transform.d, transform.ty)
        } else if abs(transform.a) < 0.000001 {
            (scale, origin) = (transform.c, transform.tx)
        } else {
            return y
        }
        guard scale != 0 else { return y }
        return ((y * scale + origin).rounded() - origin) / scale
    }
}

/// CoreText-backed Retina text view that disables macOS font-smoothing stem
/// bloat (`CGContext.setShouldSmoothFonts(false)`) while preserving sharp
/// subpixel antialiasing, single-line truncation, multi-line wrapping, and
/// VoiceOver accessibility.
@MainActor
public struct MinkCrispText: View {
    public let text: String
    public let font: NSFont
    public let color: Color
    public let horizontalAlignment: HorizontalAlignment
    public let verticalAlignment: VerticalAlignment
    public let lineLimit: Int?
    public let truncationMode: Text.TruncationMode
    public let lineSpacing: CGFloat
    public let accessibilityHidden: Bool

    @Environment(\.alignsTextToScreen) private var alignsText
    @Environment(\.colorScheme) private var colorScheme

    public init(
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

    public init(
        _ text: String,
        style: MinkTypography.Style,
        color: Color,
        horizontalAlignment: HorizontalAlignment = .leading,
        verticalAlignment: VerticalAlignment = .center,
        lineLimit: Int? = 1,
        truncationMode: Text.TruncationMode = .tail,
        lineSpacing: CGFloat = 0,
        accessibilityHidden: Bool = false
    ) {
        self.init(
            text,
            font: MinkTypography.nsFont(for: style),
            color: color,
            horizontalAlignment: horizontalAlignment,
            verticalAlignment: verticalAlignment,
            lineLimit: lineLimit,
            truncationMode: truncationMode,
            lineSpacing: lineSpacing,
            accessibilityHidden: accessibilityHidden
        )
    }

    public init(
        _ text: String,
        size: CGFloat,
        weight: MinkTypography.Weight,
        family: MinkTypography.Family = .ui,
        color: Color,
        horizontalAlignment: HorizontalAlignment = .leading,
        verticalAlignment: VerticalAlignment = .center,
        lineLimit: Int? = 1,
        truncationMode: Text.TruncationMode = .tail,
        lineSpacing: CGFloat = 0,
        accessibilityHidden: Bool = false
    ) {
        self.init(
            text,
            font: MinkTypography.nsFont(size: size, weight: weight, family: family),
            color: color,
            horizontalAlignment: horizontalAlignment,
            verticalAlignment: verticalAlignment,
            lineLimit: lineLimit,
            truncationMode: truncationMode,
            lineSpacing: lineSpacing,
            accessibilityHidden: accessibilityHidden
        )
    }

    /// Computes the natural size of this text block, optionally constrained to
    /// `maxWidth`.
    public func measuredSize(maxWidth: CGFloat? = nil) -> CGSize {
        let layout = Self.buildLayout(
            text: text,
            font: font,
            cgColor: NSColor.black.cgColor,
            maxWidth: maxWidth,
            lineLimit: lineLimit,
            truncationMode: truncationMode,
            lineSpacing: lineSpacing
        )
        return layout.size
    }

    public var body: some View {
        let snap = alignsText
        let resolvedColor = Self.resolveCGColor(color, colorScheme: colorScheme)
        let currentText = text
        let currentFont = font
        let currentHorizontalAlignment = horizontalAlignment
        let currentVerticalAlignment = verticalAlignment
        let currentLineLimit = lineLimit
        let currentTruncationMode = truncationMode
        let currentLineSpacing = lineSpacing

        CrispTextLayout(
            text: currentText,
            font: currentFont,
            lineLimit: currentLineLimit,
            truncationMode: currentTruncationMode,
            lineSpacing: currentLineSpacing
        ) {
            Canvas { context, size in
                guard size.width > 0, size.height > 0, !currentText.isEmpty else {
                    return
                }
                let textLayout = Self.buildLayout(
                    text: currentText,
                    font: currentFont,
                    cgColor: resolvedColor,
                    maxWidth: size.width,
                    lineLimit: currentLineLimit,
                    truncationMode: currentTruncationMode,
                    lineSpacing: currentLineSpacing
                )
                guard !textLayout.lines.isEmpty else { return }

                context.withCGContext { cgContext in
                    cgContext.saveGState()
                    cgContext.setAllowsAntialiasing(true)
                    cgContext.setShouldAntialias(true)
                    cgContext.setAllowsFontSmoothing(false)
                    cgContext.setShouldSmoothFonts(false)
                    cgContext.setAllowsFontSubpixelPositioning(true)
                    cgContext.setShouldSubpixelPositionFonts(true)

                    // Flip into CoreText Y-up coordinates.
                    cgContext.translateBy(x: 0, y: size.height)
                    cgContext.scaleBy(x: 1, y: -1)
                    cgContext.textMatrix = .identity

                    let blockTopY: CGFloat
                    switch currentVerticalAlignment {
                    case .top:
                        blockTopY = 0
                    case .bottom:
                        blockTopY = size.height - textLayout.totalHeight
                    default:
                        blockTopY = (size.height - textLayout.totalHeight) / 2
                    }

                    var lineTopY = blockTopY
                    for renderedLine in textLayout.lines {
                        let drawX: CGFloat
                        switch currentHorizontalAlignment {
                        case .center:
                            drawX = (size.width - renderedLine.width) / 2
                        case .trailing:
                            drawX = size.width - renderedLine.width
                        default:
                            drawX = 0
                        }

                        let verticalOffset: CGFloat = currentVerticalAlignment == .top
                            ? 0
                            : (renderedLine.lineHeight - (renderedLine.ascent + renderedLine.descent)) / 2
                        let baselineY = size.height - (lineTopY + verticalOffset + renderedLine.ascent)

                        cgContext.textPosition = CGPoint(x: drawX, y: snap ? cgContext.alignedBaseline(baselineY) : baselineY)
                        CTLineDraw(renderedLine.ctLine, cgContext)

                        lineTopY += renderedLine.lineHeight + currentLineSpacing
                    }

                    cgContext.restoreGState()
                }
            }
        }
        .modifier(CrispTextAccessibilityModifier(text: text, isHidden: accessibilityHidden))
    }

    // MARK: - Color resolution

    nonisolated static func resolveCGColor(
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

    // MARK: - CoreText layout engine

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

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: cgColor,
        ]

        if text.isEmpty {
            return MeasuredLayout(
                lines: [],
                size: CGSize(width: 0, height: baseLineHeight),
                totalHeight: baseLineHeight
            )
        }

        let effectiveLimit: Int?
        if let lineLimit {
            effectiveLimit = max(1, lineLimit)
        } else {
            effectiveLimit = nil
        }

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
            let rawLine = CTLineCreateWithAttributedString(
                NSAttributedString(string: rawString, attributes: attributes)
            )
            let measuredRaw = measure(
                line: rawLine,
                baseAscent: baseAscent,
                baseDescent: baseDescent,
                stripTrailingWhitespace: false
            )

            let finalLine: RenderedLine
            if let availableWidth = finiteMaxWidth, measuredRaw.width > availableWidth + 0.01 {
                if availableWidth <= 0 {
                    return MeasuredLayout(
                        lines: [],
                        size: CGSize(width: 0, height: measuredRaw.lineHeight),
                        totalHeight: measuredRaw.lineHeight
                    )
                }
                let tokenLine = CTLineCreateWithAttributedString(
                    NSAttributedString(string: "…", attributes: attributes)
                )
                let sourceLine = hasMoreParagraphs
                    ? CTLineCreateWithAttributedString(
                        NSAttributedString(string: firstParagraph, attributes: attributes)
                    )
                    : rawLine
                if let truncated = CTLineCreateTruncatedLine(
                    sourceLine,
                    Double(availableWidth),
                    truncationType,
                    tokenLine
                ) {
                    finalLine = measure(
                        line: truncated,
                        baseAscent: baseAscent,
                        baseDescent: baseDescent,
                        stripTrailingWhitespace: false
                    )
                } else {
                    finalLine = measure(
                        line: tokenLine,
                        baseAscent: baseAscent,
                        baseDescent: baseDescent,
                        stripTrailingWhitespace: false
                    )
                }
                let width = min(availableWidth, ceil(finalLine.width))
                return MeasuredLayout(
                    lines: [finalLine],
                    size: CGSize(width: width, height: finalLine.lineHeight),
                    totalHeight: finalLine.lineHeight
                )
            } else {
                finalLine = measuredRaw
                return MeasuredLayout(
                    lines: [finalLine],
                    size: CGSize(width: ceil(finalLine.width), height: finalLine.lineHeight),
                    totalHeight: finalLine.lineHeight
                )
            }
        }

        // Multi-line layout: split explicit newlines and wrap words when constrained.
        let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var renderedLines: [RenderedLine] = []
        let tokenLine = CTLineCreateWithAttributedString(
            NSAttributedString(string: "…", attributes: attributes)
        )

        outer: for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            let hasFollowingParagraphs = paragraphIndex < paragraphs.count - 1

            if paragraph.isEmpty {
                let emptyLine = CTLineCreateWithAttributedString(
                    NSAttributedString(string: "", attributes: attributes)
                )
                renderedLines.append(
                    RenderedLine(
                        ctLine: emptyLine,
                        width: 0,
                        ascent: baseAscent,
                        descent: baseDescent,
                        lineHeight: baseLineHeight
                    )
                )
                if let limit = effectiveLimit, renderedLines.count >= limit {
                    break outer
                }
                continue
            }

            let attributedParagraph = NSAttributedString(string: paragraph, attributes: attributes)
            let utf16Length = attributedParagraph.length

            guard let availableWidth = finiteMaxWidth else {
                let ctLine = CTLineCreateWithAttributedString(attributedParagraph)
                renderedLines.append(
                    measure(
                        line: ctLine,
                        baseAscent: baseAscent,
                        baseDescent: baseDescent,
                        stripTrailingWhitespace: true
                    )
                )
                if let limit = effectiveLimit, renderedLines.count >= limit {
                    break outer
                }
                continue
            }

            if availableWidth <= 0 {
                return MeasuredLayout(
                    lines: [],
                    size: CGSize(width: 0, height: baseLineHeight),
                    totalHeight: baseLineHeight
                )
            }

            let typesetter = CTTypesetterCreateWithAttributedString(attributedParagraph)
            var startIndex: CFIndex = 0

            while startIndex < utf16Length {
                let isLastAllowedLine = effectiveLimit.map { renderedLines.count + 1 == $0 } ?? false

                if isLastAllowedLine {
                    let remainingRange = CFRange(location: startIndex, length: utf16Length - startIndex)
                    let remainingLine = CTTypesetterCreateLine(typesetter, remainingRange)
                    let remainingMeasured = measure(
                        line: remainingLine,
                        baseAscent: baseAscent,
                        baseDescent: baseDescent,
                        stripTrailingWhitespace: true
                    )

                    if remainingMeasured.width > availableWidth + 0.01 || hasFollowingParagraphs {
                        let nsParagraph = paragraph as NSString
                        let remainingText = nsParagraph.substring(
                            with: NSRange(location: startIndex, length: utf16Length - startIndex)
                        )
                        let truncatableString = hasFollowingParagraphs && remainingMeasured.width <= availableWidth
                            ? remainingText + "…"
                            : remainingText
                        let sourceLine = CTLineCreateWithAttributedString(
                            NSAttributedString(string: truncatableString, attributes: attributes)
                        )
                        if let truncated = CTLineCreateTruncatedLine(
                            sourceLine,
                            Double(availableWidth),
                            truncationType,
                            tokenLine
                        ) {
                            renderedLines.append(
                                measure(
                                    line: truncated,
                                    baseAscent: baseAscent,
                                    baseDescent: baseDescent,
                                    stripTrailingWhitespace: false
                                )
                            )
                        } else {
                            renderedLines.append(remainingMeasured)
                        }
                    } else {
                        renderedLines.append(remainingMeasured)
                    }
                    break outer
                }

                let suggested = CTTypesetterSuggestLineBreak(
                    typesetter,
                    startIndex,
                    Double(availableWidth)
                )
                let count = max(1, min(suggested, utf16Length - startIndex))
                let line = CTTypesetterCreateLine(
                    typesetter,
                    CFRange(location: startIndex, length: count)
                )
                renderedLines.append(
                    measure(
                        line: line,
                        baseAscent: baseAscent,
                        baseDescent: baseDescent,
                        stripTrailingWhitespace: true
                    )
                )
                startIndex += count
            }
        }

        let maxLineWidth = renderedLines.map(\.width).max() ?? 0
        let totalLineHeights = renderedLines.reduce(CGFloat(0)) { $0 + $1.lineHeight }
        let totalSpacing = renderedLines.count > 1
            ? CGFloat(renderedLines.count - 1) * lineSpacing
            : 0
        let totalHeight = max(baseLineHeight, totalLineHeights + totalSpacing)
        let constrainedWidth: CGFloat
        if let finiteMaxWidth {
            constrainedWidth = min(finiteMaxWidth, ceil(maxLineWidth))
        } else {
            constrainedWidth = ceil(maxLineWidth)
        }

        return MeasuredLayout(
            lines: renderedLines,
            size: CGSize(width: constrainedWidth, height: totalHeight),
            totalHeight: totalHeight
        )
    }

    private nonisolated static func measure(
        line: CTLine,
        baseAscent: CGFloat,
        baseDescent: CGFloat,
        stripTrailingWhitespace: Bool
    ) -> RenderedLine {
        var lineAscent: CGFloat = 0
        var lineDescent: CGFloat = 0
        var lineLeading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &lineAscent, &lineDescent, &lineLeading))
        let trailingWhitespace = stripTrailingWhitespace
            ? CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            : 0
        let width = max(0, rawWidth - trailingWhitespace)
        let ascent = max(baseAscent, lineAscent)
        let descent = max(baseDescent, lineDescent)
        let lineHeight = max(1, ceil(ascent + descent))
        return RenderedLine(
            ctLine: line,
            width: width,
            ascent: ascent,
            descent: descent,
            lineHeight: lineHeight
        )
    }

    private nonisolated static func ctTruncationType(
        for mode: Text.TruncationMode
    ) -> CTLineTruncationType {
        switch mode {
        case .head:
            return .start
        case .middle:
            return .middle
        case .tail:
            return .end
        @unknown default:
            return .end
        }
    }
}

private struct CrispTextLayout: Layout, Equatable {
    let text: String
    let font: NSFont
    let lineLimit: Int?
    let truncationMode: Text.TruncationMode
    let lineSpacing: CGFloat

    struct Cache {
        var measurement: (layout: CrispTextLayout, width: CGFloat?, size: CGSize)?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        let maxWidth: CGFloat? = {
            guard let width = proposal.width, width.isFinite else { return nil }
            return max(0, width)
        }()
        if let previous = cache.measurement, previous.width == maxWidth, previous.layout == self {
            return previous.size
        }
        let measured = MinkCrispText.buildLayout(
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

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        let subviewProposal = ProposedViewSize(width: bounds.width, height: bounds.height)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: subviewProposal)
        }
    }
}

private struct CrispTextAccessibilityModifier: ViewModifier {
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
