import AppKit
import CoreGraphics
import CoreText
import Foundation
import MinkDesignSystem
import SwiftUI
import Testing

@Suite("MinkCrispText")
@MainActor
struct CrispTextTests {
    @Test("Intrinsic size matches CoreText typographic bounds across initializers")
    func intrinsicSizeMatchesCoreTextBounds() {
        let sample = "OrderService.cs"
        let font = MinkTypography.nsFont(for: .body)

        let direct = MinkCrispText(sample, font: font, color: MinkPalette.ink.color)
        let byStyle = MinkCrispText(sample, style: .body, color: MinkPalette.ink.color)
        let byComponents = MinkCrispText(
            sample,
            size: 13,
            weight: .regular,
            family: .ui,
            color: MinkPalette.ink.color
        )

        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: sample, attributes: [.font: font])
        )
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let expectedWidth = ceil(rawWidth)
        let expectedHeight = ceil(max(CTFontGetAscent(font), ascent) + max(CTFontGetDescent(font), descent))

        let directSize = direct.measuredSize()
        #expect(directSize.width == expectedWidth)
        #expect(directSize.height == expectedHeight)
        #expect(byStyle.measuredSize() == directSize)
        #expect(byComponents.measuredSize() == directSize)

        let empty = MinkCrispText("", style: .body, color: MinkPalette.ink.color)
        let emptySize = empty.measuredSize()
        #expect(emptySize.width == 0)
        #expect(emptySize.height == expectedHeight)

        // Verify NSHostingView hugs the intrinsic size when unconstrained.
        let hostingView = NSHostingView(rootView: byStyle)
        let fitting = hostingView.fittingSize
        #expect(abs(fitting.width - expectedWidth) <= 1)
        #expect(abs(fitting.height - expectedHeight) <= 1)
    }

    @Test("Single-line tail and middle truncation clamp width and render distinct glyphs")
    func singleLineTailAndMiddleTruncation() throws {
        let longPath = "/Users/developer/Projects/Harbor/src/Services/OrderProcessingService.cs"
        let tailText = MinkCrispText(
            longPath,
            style: .body,
            color: MinkPalette.ink.color,
            lineLimit: 1,
            truncationMode: .tail
        )
        let middleText = MinkCrispText(
            longPath,
            style: .body,
            color: MinkPalette.ink.color,
            lineLimit: 1,
            truncationMode: .middle
        )

        let fullSize = tailText.measuredSize()
        #expect(fullSize.width > 300)

        let constrainedWidth: CGFloat = 140
        let tailConstrained = tailText.measuredSize(maxWidth: constrainedWidth)
        let middleConstrained = middleText.measuredSize(maxWidth: constrainedWidth)

        #expect(tailConstrained.width > 0)
        #expect(tailConstrained.width <= constrainedWidth)
        #expect(tailConstrained.height == fullSize.height)
        #expect(middleConstrained.width > 0)
        #expect(middleConstrained.width <= constrainedWidth)
        #expect(middleConstrained.height == fullSize.height)

        let tailImage = try #require(renderImage(
            tailText.frame(width: constrainedWidth, height: 22, alignment: .leading),
            colorScheme: .light
        ))
        let middleImage = try #require(renderImage(
            middleText.frame(width: constrainedWidth, height: 22, alignment: .leading),
            colorScheme: .light
        ))

        let tailPixels = try rgbaBytes(from: tailImage)
        let middlePixels = try rgbaBytes(from: middleImage)
        #expect(nonTransparentPixelCount(tailPixels) > 100)
        #expect(nonTransparentPixelCount(middlePixels) > 100)
        #expect(tailPixels != middlePixels, "Middle truncation must render differently from tail truncation")
    }

    @Test("Multi-line layout splits explicit newlines and wraps words with line spacing")
    func multiLineNewlinesAndWrapping() throws {
        let singleLine = MinkCrispText(
            "Single line",
            style: .body,
            color: MinkPalette.ink.color,
            lineLimit: nil,
            lineSpacing: 3
        )
        let singleHeight = singleLine.measuredSize().height

        let explicitTwoLines = MinkCrispText(
            "Create a project or open a solution to get started.\nYour recent work will appear here.",
            style: .body,
            color: MinkPalette.homeTextDescription.color,
            horizontalAlignment: .center,
            verticalAlignment: .top,
            lineLimit: nil,
            lineSpacing: 3
        )
        let twoLineSize = explicitTwoLines.measuredSize()
        #expect(twoLineSize.height == singleHeight * 2 + 3)

        // Wrapping to a narrower width produces more lines and respects lineSpacing.
        let wrappedSize = explicitTwoLines.measuredSize(maxWidth: 160)
        #expect(wrappedSize.width <= 160)
        #expect(wrappedSize.height > twoLineSize.height)

        // Explicit lineLimit > 1 caps line count.
        let cappedTwoLines = MinkCrispText(
            "Create a project or open a solution to get started. Your recent work will appear here when you open projects.",
            style: .body,
            color: MinkPalette.ink.color,
            lineLimit: 2,
            truncationMode: .tail,
            lineSpacing: 4
        )
        let cappedSize = cappedTwoLines.measuredSize(maxWidth: 140)
        #expect(cappedSize.width <= 140)
        #expect(cappedSize.height == singleHeight * 2 + 4)

        let rendered = try #require(renderImage(
            explicitTwoLines.frame(width: 260, height: 60, alignment: .top),
            colorScheme: .light
        ))
        let pixels = try rgbaBytes(from: rendered)
        #expect(nonTransparentPixelCount(pixels) > 200)
    }

    @Test("ImageRenderer produces crisp distinct pixels in light and dark appearances")
    func rendersCrispOutputInLightAndDarkMode() throws {
        let view = MinkCrispText(
            "Harbor.sln",
            style: .homeTitle,
            color: MinkPalette.ink.color
        )

        let lightImage = try #require(renderImage(view, colorScheme: .light))
        let darkImage = try #require(renderImage(view, colorScheme: .dark))

        #expect(lightImage.width > 0)
        #expect(lightImage.height > 0)
        #expect(darkImage.width == lightImage.width)
        #expect(darkImage.height == lightImage.height)

        let lightPixels = try rgbaBytes(from: lightImage)
        let darkPixels = try rgbaBytes(from: darkImage)

        let lightOpaque = nonTransparentPixelCount(lightPixels)
        let darkOpaque = nonTransparentPixelCount(darkPixels)
        #expect(lightOpaque > 100)
        #expect(darkOpaque > 100)

        // Light ink (#262C34) is dark; dark ink (#DFE3EA) is light.
        let lightMeanLuma = averageOpaqueLuminance(lightPixels)
        let darkMeanLuma = averageOpaqueLuminance(darkPixels)
        #expect(lightMeanLuma < 0.35, "Expected dark ink in light mode, got luma \(lightMeanLuma)")
        #expect(darkMeanLuma > 0.70, "Expected light ink in dark mode, got luma \(darkMeanLuma)")
    }

    // MARK: - Helpers

    private func renderImage<V: View>(_ view: V, colorScheme: ColorScheme) -> CGImage? {
        let renderer = ImageRenderer(
            content: view.environment(\.colorScheme, colorScheme)
        )
        renderer.scale = 2
        return renderer.cgImage
    }

    private func rgbaBytes(from image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let context = try #require(CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    private func nonTransparentPixelCount(_ rgba: [UInt8]) -> Int {
        var count = 0
        for index in stride(from: 3, to: rgba.count, by: 4) where rgba[index] > 16 {
            count += 1
        }
        return count
    }

    private func averageOpaqueLuminance(_ rgba: [UInt8]) -> Double {
        var total = 0.0
        var count = 0
        for index in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = Double(rgba[index + 3]) / 255.0
            guard alpha > 0.5 else { continue }
            // Unpremultiply
            let r = min(1, Double(rgba[index]) / 255.0 / alpha)
            let g = min(1, Double(rgba[index + 1]) / 255.0 / alpha)
            let b = min(1, Double(rgba[index + 2]) / 255.0 / alpha)
            total += 0.2126 * r + 0.7152 * g + 0.0722 * b
            count += 1
        }
        return count > 0 ? total / Double(count) : 0
    }
}

extension DesktopAppKitTestSuite {
    @Suite("MinkCrispText accessibility")
    @MainActor
    struct CrispTextAccessibilityTests {
        @Test("MinkCrispText exposes static text label and supports accessibilityHidden")
        func exposesStaticTextAndHidesWhenRequested() throws {
            let container = VStack(spacing: 8) {
                MinkCrispText("Visible Status", style: .body, color: MinkPalette.ink.color)
                    .accessibilityIdentifier("crisp.visible")
                MinkCrispText(
                    "Decorative Copy",
                    style: .meta,
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                .accessibilityIdentifier("crisp.hidden")
            }

            let elements = AccessibilityAuditHelper.audit(
                container,
                size: CGSize(width: 240, height: 80)
            )

            let visible = try #require(elements.first { $0.identifier == "crisp.visible" })
            #expect(visible.role == "AXStaticText")
            #expect((visible.label ?? visible.value ?? visible.title) == "Visible Status")
            #expect(visible.frame.width > 0)
            #expect(visible.frame.height > 0)

            let hidden = elements.first {
                $0.identifier == "crisp.hidden"
                    || $0.label == "Decorative Copy"
                    || $0.value == "Decorative Copy"
            }
            #expect(hidden == nil)
        }
    }
}
