import AppKit
import MinkDesignSystem

// #53: Display-only editor options (soft wrapping and visible whitespace).
// Everything in this file affects drawing/layout of the existing text view
// without touching text storage, undo history, or the document model.

/// The kind of whitespace a visible-whitespace marker represents.
enum DocumentWhitespaceKind: Equatable, Hashable, Sendable {
    case space
    case tab

    /// Distinct marker glyph/description used to distinguish tabs from spaces.
    var symbol: String {
        switch self {
        case .space: return "·"
        case .tab: return "→"
        }
    }

    static func kind(for character: unichar) -> DocumentWhitespaceKind? {
        switch character {
        case 0x0020: return .space
        case 0x0009: return .tab
        default: return nil
        }
    }
}

/// One invisible-character marker laid out over a whitespace glyph.
struct DocumentWhitespaceMarker: Equatable {
    let kind: DocumentWhitespaceKind
    let characterRange: NSRange
    let glyphRange: NSRange
    /// Bounding rect in text-container coordinates.
    let rect: NSRect
}

/// Exact Pencil diagnostic squiggle geometry (`f1HJqL`/`Zdnks` Error `$mink-fail`,
/// `kdffJ`/`rnVAk` Warning `$mink-warn`, `cP036`/`l6vPj5` Info `$mink-link`):
/// `M0 1.5 l3 1.5 3-3 ...`, 3 pt height (±1.5 pt), 3 pt half-period, 1.3 pt round-joined stroke.
enum DiagnosticSquiggleGeometry {
    static let halfPeriod: CGFloat = 3.0
    static let amplitude: CGFloat = 1.5
    static let strokeWidth: CGFloat = 1.3
    static let baselineDrop: CGFloat = 3.0
    static let lineSpacing: CGFloat = 3.0

    /// Continuous triangle-wave Y offset around `0` at horizontal position `x`,
    /// anchored to `phaseOriginX` so multi-token syntax runs join seamlessly.
    static func waveOffset(
        at x: CGFloat,
        phaseOriginX: CGFloat,
        halfPeriod: CGFloat,
        amplitude: CGFloat
    ) -> CGFloat {
        guard halfPeriod > 0 else { return 0 }
        let u = (x - phaseOriginX) / halfPeriod
        let k = Int(floor(u))
        let frac = u - CGFloat(k)
        let startSign: CGFloat = (k & 1) == 0 ? -1 : 1
        let endSign: CGFloat = -startSign
        return (startSign + frac * (endSign - startSign)) * amplitude
    }

    /// Builds the round-joined zig-zag underline path spanning `minX...maxX`.
    static func path(
        minX: CGFloat,
        maxX: CGFloat,
        centerY: CGFloat,
        phaseOriginX: CGFloat,
        scale: CGFloat
    ) -> NSBezierPath {
        let clampedScale = max(0.5, min(3.0, scale))
        let step = halfPeriod * clampedScale
        let amp = amplitude * clampedScale
        let path = NSBezierPath()
        path.lineWidth = strokeWidth * clampedScale
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        guard maxX > minX else { return path }

        let startY = centerY + waveOffset(at: minX, phaseOriginX: phaseOriginX, halfPeriod: step, amplitude: amp)
        path.move(to: NSPoint(x: minX, y: startY))

        let firstVertexIndex = Int(floor((minX - phaseOriginX) / step)) + 1
        let lastVertexIndex = Int(ceil((maxX - phaseOriginX) / step)) - 1
        if firstVertexIndex <= lastVertexIndex {
            for idx in firstVertexIndex...lastVertexIndex {
                let vx = phaseOriginX + CGFloat(idx) * step
                if vx > minX && vx < maxX {
                    let sign: CGFloat = (idx & 1) == 0 ? -1 : 1
                    path.line(to: NSPoint(x: vx, y: centerY + sign * amp))
                }
            }
        }

        let endY = centerY + waveOffset(at: maxX, phaseOriginX: phaseOriginX, halfPeriod: step, amplitude: amp)
        path.line(to: NSPoint(x: maxX, y: endY))
        return path
    }
}

/// Exact Pencil spelling dotted underline geometry (`yGZmv` Dark `#4EC9B0`,
/// `kGBBt` Light `#267F99`): rounded teal dots below the baseline that coexist
/// cleanly with compiler zig-zag squiggles.
enum DiagnosticSpellingUnderlineGeometry {
    static let dotLength: CGFloat = 1.5
    static let gapLength: CGFloat = 2.5
    static let strokeWidth: CGFloat = 1.4
    static let baselineDrop: CGFloat = DiagnosticSquiggleGeometry.baselineDrop

    static func path(
        minX: CGFloat,
        maxX: CGFloat,
        centerY: CGFloat,
        scale: CGFloat
    ) -> NSBezierPath {
        let clampedScale = max(0.5, min(3.0, scale))
        let path = NSBezierPath()
        path.lineWidth = strokeWidth * clampedScale
        path.lineCapStyle = .round
        let dashPattern: [CGFloat] = [dotLength * clampedScale, gapLength * clampedScale]
        path.setLineDash(dashPattern, count: dashPattern.count, phase: 0)
        guard maxX > minX else { return path }
        path.move(to: NSPoint(x: minX, y: centerY))
        path.line(to: NSPoint(x: maxX, y: centerY))
        return path
    }
}

/// Layout manager that paints visible whitespace in `drawBackground` so the
/// underlying characters, layout metrics, undo stack, and save state are never
/// modified (`#53`).
final class DocumentEditorLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    private(set) var lensStarts = Set<Int>()
    private var lensHeight: CGFloat = 0
    /// Invoked after CodeLens spacing changes layout geometry (#994).
    var onLensSpacingChange: (() -> Void)?
    private(set) var editorScale: CGFloat = 1
    /// Character range rendered with a crisp straight link underline during ⌘+Hover (`yoJCC`/`u2JzuI`).
    var straightUnderlineRange: NSRange?
    /// Character range rendered with the Pencil inline-rename selection pill (`GXwdU`/`AWNMv`) behind text.
    var renameHighlightRange: NSRange?
    /// Zero-based line indices painted with subtle Patch/Diff washes (`vscDiffAddBg` / `vscDiffDelBg`).
    private(set) var diffLineHighlights: [Int: CodeLine.LineHighlightKind] = [:]
    private var diffLineStarts: [Int] = []

    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        delegate = self
    }

    func setEditorScale(_ scale: CGFloat) {
        let clamped = max(0.5, min(3.0, scale))
        guard abs(clamped - editorScale) > 0.0001 else { return }
        editorScale = clamped
        if let length = textStorage?.length, length > 0 {
            invalidateLayout(
                forCharacterRange: NSRange(location: 0, length: length),
                actualCharacterRange: nil
            )
        }
    }

    func setLensSpacing(at starts: Set<Int>, height: CGFloat) {
        guard starts != lensStarts || height != lensHeight else { return }
        lensStarts = starts
        lensHeight = height
        delegate = self
        invalidateLayout(forCharacterRange: NSRange(location: 0, length: textStorage?.length ?? 0),
                         actualCharacterRange: nil)
        onLensSpacingChange?()
    }

    func setDiffLineHighlights(
        _ highlights: [Int: CodeLine.LineHighlightKind],
        lineStarts: [Int]
    ) {
        let filtered = highlights.filter { $0.value != .none }
        guard filtered != diffLineHighlights || lineStarts != diffLineStarts else { return }
        diffLineHighlights = filtered
        diffLineStarts = filtered.isEmpty ? [] : lineStarts
        if let length = textStorage?.length, length > 0 {
            invalidateDisplay(forCharacterRange: NSRange(location: 0, length: length))
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, paragraphSpacingBeforeGlyphAt glyphIndex: Int,
                       withProposedLineFragmentRect rect: NSRect) -> CGFloat {
        lensStarts.contains(characterIndexForGlyph(at: glyphIndex)) ? lensHeight : 0
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        lineSpacingAfterGlyphAt glyphIndex: Int,
        withProposedLineFragmentRect rect: NSRect
    ) -> CGFloat {
        DiagnosticSquiggleGeometry.lineSpacing * editorScale
    }

    override func drawUnderline(forGlyphRange range: NSRange, underlineType style: NSUnderlineStyle,
                                baselineOffset: CGFloat, lineFragmentRect line: NSRect,
                                lineFragmentGlyphRange glyphs: NSRange, containerOrigin origin: NSPoint) {
        guard range.length > 0, let container = textContainers.first,
              let color = temporaryAttribute(.underlineColor, atCharacterIndex: characterIndexForGlyph(at: range.location),
                                             effectiveRange: nil) as? NSColor else {
            super.drawUnderline(forGlyphRange: range, underlineType: style, baselineOffset: baselineOffset,
                                lineFragmentRect: line, lineFragmentGlyphRange: glyphs, containerOrigin: origin)
            return
        }
        let rect = boundingRect(forGlyphRange: range, in: container).offsetBy(dx: origin.x, dy: origin.y)
        let glyphBaselineY = origin.y + line.minY + location(forGlyphAt: range.location).y
        if let straight = straightUnderlineRange, straight.length > 0 {
            let charRange = characterRange(forGlyphRange: range, actualGlyphRange: nil)
            if NSIntersectionRange(charRange, straight).length > 0 {
                let linkY = min(origin.y + line.maxY - 1, glyphBaselineY + 2 * editorScale)
                let linkLine = NSBezierPath()
                linkLine.lineWidth = max(1, editorScale)
                linkLine.move(to: NSPoint(x: rect.minX, y: linkY))
                linkLine.line(to: NSPoint(x: rect.maxX, y: linkY))
                color.setStroke()
                linkLine.stroke()
                return
            }
        }
        if style.contains(.patternDot) {
            let halfHeight = (DiagnosticSpellingUnderlineGeometry.strokeWidth * 0.5) * editorScale
            let preferredCenterY = glyphBaselineY + DiagnosticSpellingUnderlineGeometry.baselineDrop * editorScale
            let centerY = min(origin.y + line.maxY - halfHeight, preferredCenterY)
            let dots = DiagnosticSpellingUnderlineGeometry.path(
                minX: rect.minX,
                maxX: rect.maxX,
                centerY: centerY,
                scale: editorScale
            )
            color.setStroke()
            dots.stroke()
            return
        }
        let halfHeight = (DiagnosticSquiggleGeometry.amplitude + DiagnosticSquiggleGeometry.strokeWidth * 0.5) * editorScale
        let preferredCenterY = glyphBaselineY + DiagnosticSquiggleGeometry.baselineDrop * editorScale
        let centerY = min(origin.y + line.maxY - halfHeight, preferredCenterY)
        let wave = DiagnosticSquiggleGeometry.path(
            minX: rect.minX,
            maxX: rect.maxX,
            centerY: centerY,
            phaseOriginX: origin.x,
            scale: editorScale
        )
        color.setStroke()
        wave.stroke()
    }

    /// Pure display flag: when false, `drawBackground` paints nothing extra.
    var showsWhitespaceMarkers = false

    /// Computes the whitespace markers for the laid-out glyphs in `glyphRange`.
    /// This never changes the text storage; callers use it for drawing and
    /// tests can inspect the marker geometry directly.
    func whitespaceMarkers(inGlyphRange glyphRange: NSRange) -> [DocumentWhitespaceMarker] {
        guard let textStorage,
              let container = textContainers.first,
              numberOfGlyphs > 0 else {
            return []
        }
        let string = textStorage.string as NSString
        let clampedLocation = min(max(0, glyphRange.location), numberOfGlyphs)
        let clampedEnd = min(max(clampedLocation, NSMaxRange(glyphRange)), numberOfGlyphs)
        guard clampedLocation < clampedEnd else { return [] }

        var actualGlyphRange = NSRange(location: 0, length: 0)
        let characterRange = characterRange(
            forGlyphRange: NSRange(location: clampedLocation, length: clampedEnd - clampedLocation),
            actualGlyphRange: &actualGlyphRange
        )
        let start = min(max(0, characterRange.location), string.length)
        let end = min(max(start, NSMaxRange(characterRange)), string.length)
        guard start < end else { return [] }

        var markers: [DocumentWhitespaceMarker] = []
        var location = start
        while location < end {
            if let kind = DocumentWhitespaceKind.kind(for: string.character(at: location)) {
                let glyphIndex = glyphIndexForCharacter(at: location)
                if glyphIndex != NSNotFound, glyphIndex < numberOfGlyphs {
                    let glyphRange = NSRange(location: glyphIndex, length: 1)
                    let rect = markerRect(
                        forGlyphAt: glyphIndex,
                        kind: kind,
                        container: container
                    )
                    markers.append(
                        DocumentWhitespaceMarker(
                            kind: kind,
                            characterRange: NSRange(location: location, length: 1),
                            glyphRange: glyphRange,
                            rect: rect
                        )
                    )
                }
            }
            location += 1
        }
        return markers
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if !diffLineHighlights.isEmpty,
           !diffLineStarts.isEmpty,
           glyphsToShow.length > 0 {
            let clipMaxX = NSGraphicsContext.current?.cgContext.boundingBoxOfClipPath.maxX ?? 0
            enumerateLineFragments(forGlyphRange: glyphsToShow) { rect, _, _, glyphRange, _ in
                let charIndex = self.characterIndexForGlyph(at: glyphRange.location)
                let lineIndex = DocumentEditorText.lineIndex(
                    forUTF16Location: charIndex,
                    lineStarts: self.diffLineStarts
                )
                guard let kind = self.diffLineHighlights[lineIndex], kind != .none else { return }
                let wash: NSColor = kind == .diffAdded
                    ? MinkPalette.vscDiffAddBg.dynamicNSColor
                    : MinkPalette.vscDiffDelBg.dynamicNSColor
                wash.setFill()
                let band = NSRect(
                    x: 0,
                    y: origin.y + rect.minY,
                    width: max(clipMaxX, origin.x + rect.maxX),
                    height: rect.height
                )
                band.fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        if let renameRange = renameHighlightRange,
           renameRange.length > 0,
           let container = textContainers.first,
           let storage = textStorage,
           storage.length > 0 {
            let clamped = NSIntersectionRange(renameRange, NSRange(location: 0, length: storage.length))
            if clamped.length > 0 {
                let glyphRange = glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)
                if NSIntersectionRange(glyphRange, glyphsToShow).length > 0 {
                    let glyphBounds = boundingRect(forGlyphRange: glyphRange, in: container)
                    let lineRect = lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
                    let highlightRect = NSRect(
                        x: origin.x + glyphBounds.minX - 1,
                        y: origin.y + lineRect.minY,
                        width: max(2, glyphBounds.width + 2),
                        height: lineRect.height
                    )
                    let pill = NSBezierPath(roundedRect: highlightRect, xRadius: 2, yRadius: 2)
                    MinkPalette.selection.dynamicNSColor.setFill()
                    pill.fill()
                    let strokePath = NSBezierPath(
                        roundedRect: highlightRect.insetBy(dx: 0.5, dy: 0.5),
                        xRadius: 2,
                        yRadius: 2
                    )
                    strokePath.lineWidth = 1
                    MinkPalette.link.dynamicNSColor.setStroke()
                    strokePath.stroke()
                }
            }
        }
        guard showsWhitespaceMarkers,
              let textStorage,
              textStorage.length > 0 else {
            return
        }
        let color = MinkPalette.gutter.dynamicNSColor
        for marker in whitespaceMarkers(inGlyphRange: glyphsToShow) {
            draw(marker, at: origin, color: color)
        }
    }

    private func markerRect(
        forGlyphAt glyphIndex: Int,
        kind: DocumentWhitespaceKind,
        container: NSTextContainer
    ) -> NSRect {
        var rect = boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: container
        )
        let glyphOrigin = location(forGlyphAt: glyphIndex)
        // Ensure tab rects span the full tab stop so the arrow width reflects
        // the tab advance even when boundingRect reports only the glyph cell.
        if kind == .tab {
            var advance: CGFloat = rect.width
            if glyphIndex + 1 < numberOfGlyphs {
                let nextOrigin = location(forGlyphAt: glyphIndex + 1)
                if abs(nextOrigin.y - glyphOrigin.y) < 0.5, nextOrigin.x > glyphOrigin.x {
                    advance = nextOrigin.x - glyphOrigin.x
                }
            } else {
                let lineRect = lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let trailing = lineRect.maxX - glyphOrigin.x
                if trailing > advance { advance = trailing }
            }
            if advance > 0 {
                rect.origin.x = glyphOrigin.x
                rect.size.width = max(rect.width, advance)
            }
        } else if rect.width < 0.5 {
            // Some layout configurations report a zero-width bounding rect for
            // blank space glyphs; derive its advance from the next glyph.
            if glyphIndex + 1 < numberOfGlyphs {
                let nextOrigin = location(forGlyphAt: glyphIndex + 1)
                if abs(nextOrigin.y - glyphOrigin.y) < 0.5, nextOrigin.x > glyphOrigin.x {
                    rect.origin.x = glyphOrigin.x
                    rect.size.width = nextOrigin.x - glyphOrigin.x
                }
            } else {
                let lineRect = lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
                let trailing = lineRect.maxX - glyphOrigin.x
                if trailing > 0 {
                    rect.origin.x = glyphOrigin.x
                    rect.size.width = trailing
                }
            }
        }
        return rect
    }

    private func draw(_ marker: DocumentWhitespaceMarker, at origin: NSPoint, color: NSColor) {
        let rect = marker.rect.offsetBy(dx: origin.x, dy: origin.y)
        guard rect.width > 0, rect.height > 0 else { return }
        color.setFill()
        color.setStroke()

        switch marker.kind {
        case .space:
            // Middot-like dot centered in the space advance.
            let diameter = max(1.5, min(rect.height * 0.15, 3.2))
            let dotRect = NSRect(
                x: rect.midX - diameter / 2,
                y: rect.midY - diameter / 2,
                width: diameter,
                height: diameter
            )
            NSBezierPath(ovalIn: dotRect).fill()

        case .tab:
            // Small arrow spanning the tab stop, clearly distinct from a dot.
            let lineWidth = max(1, rect.height * 0.065)
            let inset = min(max(1, rect.width * 0.12), max(1, rect.width * 0.25))
            let startX = rect.minX + inset
            let endX = rect.maxX - inset
            let midY = rect.midY
            guard endX > startX else { return }
            let headLength = min(rect.height * 0.22, (endX - startX) * 0.45)
            let headHalfHeight = min(rect.height * 0.16, headLength * 0.75)
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: NSPoint(x: startX, y: midY))
            path.line(to: NSPoint(x: endX, y: midY))
            path.move(to: NSPoint(x: endX - headLength, y: midY + headHalfHeight))
            path.line(to: NSPoint(x: endX, y: midY))
            path.line(to: NSPoint(x: endX - headLength, y: midY - headHalfHeight))
            path.stroke()
        }
    }
}

extension DocumentEditorText {
    /// Returns the logical line number for a visual line fragment only when the
    /// fragment begins at the logical line's first character. Continuation
    /// fragments produced by soft wrapping return `nil`, so the gutter keeps
    /// one number per source line (`#53`).
    static func rulerLineNumber(
        forVisualFragmentAtUTF16Location location: Int,
        lineStarts: [Int]
    ) -> Int? {
        guard !lineStarts.isEmpty else { return nil }
        let clamped = max(0, location)
        let index = lineIndex(forUTF16Location: clamped, lineStarts: lineStarts)
        guard lineStarts.indices.contains(index), lineStarts[index] == clamped else {
            return nil
        }
        return index + 1
    }
}
