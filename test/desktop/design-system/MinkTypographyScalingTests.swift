import AppKit
import CoreText
import Foundation
import MinkDesignSystem
import SwiftUI
import Testing

@Suite("MinkTypography live source and text scaling (#765)")
@MainActor
struct MinkTypographyScalingTests {
    @Test("Fallback glyphs fit the measured line at each text size")
    func fallbackGlyphs() {
        for sample in ["Éléonore Ångström", "/مجلد/مشروع/مستند", "📂🧑🏽‍💻"] {
            for scale: CGFloat in [1, 1.5, 2] {
                let font = MinkTypography.nsFont(for: .control, scale: scale)
                let size = MinkCrispText(sample, font: font, color: .primary).measuredSize()
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: sample, attributes: [.font: font]))
                var ascent: CGFloat = 0, descent: CGFloat = 0
                _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                #expect(size.height >= ceil(ascent + descent))
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    var glyphs = Array(repeating: CGGlyph(0), count: CTRunGetGlyphCount(run))
                    CTRunGetGlyphs(run, CFRange(), &glyphs)
                    #expect(!glyphs.contains(0))
                }
            }
        }
    }

    @Test("Live source defaults to 14pt while the Pencil reference style stays at 15pt")
    func liveSourceStyleDefaults() {
        let source = MinkTypography.spec(for: .source)
        #expect(source.family == .monospaced)
        #expect(source.size == 14)
        #expect(source.weight == .regular)
        #expect(MinkTypography.liveSourcePointSize == 14)

        // Existing exported reference snapshots depend on `.code` remaining 15pt.
        let reference = MinkTypography.spec(for: .code)
        #expect(reference.family == .monospaced)
        #expect(reference.size == 15)
        #expect(reference.weight == .regular)

        let sourceFont = MinkTypography.nsFont(for: .source)
        #expect(sourceFont.pointSize == 14)
        #expect(!sourceFont.fontName.isEmpty)
        #expect(MinkTypography.nsFont(for: .code).pointSize == 15)
    }

    @Test("Scaled semantic fonts grow with the text scale and clamp invalid input")
    func scaledFontsGrowAndClamp() {
        let standard = MinkTypography.nsFont(for: .source, scale: 1)
        let large = MinkTypography.nsFont(for: .source, scale: 1.5)
        let huge = MinkTypography.nsFont(for: .source, scale: 10)
        #expect(standard.pointSize == 14)
        #expect(large.pointSize == 21)
        #expect(huge.pointSize == 14 * MinkTypography.maximumTextScale)

        let tiny = MinkTypography.nsFont(size: 13, weight: .regular, family: .ui, scale: 0.01)
        #expect(tiny.pointSize >= 13 * MinkTypography.minimumTextScale)

        let invalid = MinkTypography.nsFont(for: .body, scale: .nan)
        #expect(invalid.pointSize == 13)
        #expect(MinkTypography.clampedTextScale(.infinity) == 1)
    }

    @Test("Dynamic type and environment scales resolve into one clamped multiplier")
    func effectiveTextScaleResolution() {
        #expect(MinkTypography.scaleFactor(for: .large) == 1)
        #expect(MinkTypography.scaleFactor(for: .accessibility1) > 1)
        #expect(MinkTypography.scaleFactor(for: .xSmall) < 1)

        #expect(EnvironmentValues().minkTextScale == 1)
        #expect(
            MinkTypography.effectiveTextScale(
                explicit: nil,
                environment: 1,
                dynamicTypeSize: .large
            ) == 1
        )
        #expect(
            MinkTypography.effectiveTextScale(
                explicit: nil,
                environment: 1.25,
                dynamicTypeSize: .large
            ) == 1.25
        )
        #expect(
            abs(
                MinkTypography.effectiveTextScale(
                    explicit: 1.2,
                    environment: 1.5,
                    dynamicTypeSize: .accessibility1
                ) - 1.8
            ) < 0.0001
        )
        #expect(
            MinkTypography.effectiveTextScale(
                explicit: 99,
                environment: 1,
                dynamicTypeSize: .large
            ) == MinkTypography.maximumTextScale
        )
    }

    @Test("Tool headers use 28pt at default scale and grow with text")
    func toolHeaderHeightGrowsWithText() {
        #expect(MinkTypography.toolHeaderHeight == 28)
        #expect(MinkTypography.toolHeaderHeight(forTextScale: 1) == 28)

        var previous = MinkTypography.toolHeaderHeight(forTextScale: 1)
        for scale: CGFloat in [1.1, 1.25, 1.5, 2.0] {
            let height = MinkTypography.toolHeaderHeight(forTextScale: scale)
            #expect(height > previous)
            #expect(height >= 28)
            previous = height
        }
    }

    @Test("Line height grows with font size and clears ascenders and descenders")
    func lineHeightClearsGlyphBounds() {
        let baseFont = MinkTypography.nsFont(for: .source)
        let scaledFont = MinkTypography.nsFont(for: .source, scale: 1.5)
        let baseHeight = MinkTypography.lineHeight(for: baseFont)
        let scaledHeight = MinkTypography.lineHeight(for: scaledFont)

        #expect(scaledHeight > baseHeight)
        #expect(baseHeight >= CTFontGetAscent(baseFont) + CTFontGetDescent(baseFont))
        #expect(scaledHeight >= CTFontGetAscent(scaledFont) + CTFontGetDescent(scaledFont))

        // Whole-point layout keeps rows crisp and prevents overlap.
        #expect(baseHeight == baseHeight.rounded())
        #expect(scaledHeight == scaledHeight.rounded())

        let baseWidth = MinkTypography.measuredTextWidth("OrderService.cs", font: baseFont)
        let scaledWidth = MinkTypography.measuredTextWidth("OrderService.cs", font: scaledFont)
        #expect(baseWidth > 0)
        #expect(scaledWidth > baseWidth)
        #expect(MinkTypography.measuredTextWidth("", font: baseFont) == 0)
    }
}
