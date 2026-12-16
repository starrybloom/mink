import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Visual snapshot harness")
    @MainActor
    struct VisualHarnessTests {
    private let harness = VisualSnapshotHarness()

    // MARK: 1. Self comparison

    @Test("Comparing an image against itself yields perfect metrics")
    func selfComparisonIsPerfect() throws {
        let referenceImage = try harness.loadReferenceImage(named: "toolbar-ready-light")
        let report = try harness.compare(
            actual: referenceImage,
            referenceName: "toolbar-ready-light"
        )

        #expect(report.ssim >= 0.9999)
        #expect(report.ssim == 1.0)
        #expect(report.mismatchPercent == 0.0)
        #expect(report.rawMismatchPercent == 0.0)
        #expect(report.meanAbsoluteError == 0.0)
        #expect(report.unmaskedPixelCount == referenceImage.width * referenceImage.height)
    }

    // MARK: 2. Diff detection, region metrics, artifacts

    @Test("Recolored rectangle is detected, region metrics are accurate, and artifacts are written")
    func detectsChangedRectangleAndWritesArtifacts() throws {
        let referenceName = "toolbar-ready-light"
        let referenceImage = try harness.loadReferenceImage(named: referenceName)
        let referencePixels = try RGBAImage(image: referenceImage)

        // Point rect at @1x -> pixel rect at @2x.
        let changedPointRect = CGRect(x: 100, y: 10, width: 120, height: 30)
        let unchangedPointRect = CGRect(x: 0, y: 0, width: 80, height: 20)

        var actualPixels = referencePixels
        let minX = Int(changedPointRect.minX * 2)
        let maxX = Int(changedPointRect.maxX * 2)
        let minY = Int(changedPointRect.minY * 2)
        let maxY = Int(changedPointRect.maxY * 2)

        for y in minY..<maxY {
            for x in minX..<maxX {
                let base = (y * actualPixels.width + x) * 4
                let r = Int(actualPixels.pixels[base])
                let g = Int(actualPixels.pixels[base + 1])
                let b = Int(actualPixels.pixels[base + 2])
                let luma = 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
                let replacement: UInt8 = luma > 127.0 ? 0 : 255
                actualPixels.pixels[base] = replacement
                actualPixels.pixels[base + 1] = replacement
                actualPixels.pixels[base + 2] = replacement
                actualPixels.pixels[base + 3] = 255
            }
        }
        let actualImage = try actualPixels.makeCGImage()

        let report = try harness.compare(
            actual: actualImage,
            referenceName: referenceName,
            namedPointRegions: [
                "changed": changedPointRect,
                "unchanged": unchangedPointRect,
            ],
            channelTolerance: 14
        )

        #expect(report.ssim < 0.99)
        #expect(report.mismatchPercent > 0.3)
        #expect(report.rawMismatchPercent > 0.3)
        #expect(report.rawMismatchPercent >= report.mismatchPercent)
        #expect(report.meanAbsoluteError > 0.0)

        let changedMetric = try #require(report.regionMetrics["changed"])
        #expect(changedMetric.mismatchPercent > 95.0)
        #expect(changedMetric.rawMismatchPercent > 99.0)
        #expect(changedMetric.ssim < 0.98)
        #expect(changedMetric.meanAbsoluteError > 20.0)

        let unchangedMetric = try #require(report.regionMetrics["unchanged"])
        #expect(unchangedMetric.mismatchPercent == 0.0)
        #expect(unchangedMetric.rawMismatchPercent == 0.0)
        #expect(unchangedMetric.meanAbsoluteError == 0.0)
        #expect(unchangedMetric.ssim == 1.0)

        let artifactName = "harness-diff-detection"
        let sideBySideURL = try harness.writeArtifacts(
            name: artifactName,
            actual: actualImage,
            reference: referenceImage,
            maskedPointRects: []
        )

        let directory = VisualSnapshotHarness.artifactsDirectory.appendingPathComponent(artifactName, isDirectory: true)
        let actualURL = directory.appendingPathComponent("actual.png")
        let diffURL = directory.appendingPathComponent("diff.png")
        let expectedSideBySideURL = directory.appendingPathComponent("side-by-side.png")

        #expect(sideBySideURL.standardizedFileURL == expectedSideBySideURL.standardizedFileURL)
        for url in [actualURL, diffURL, expectedSideBySideURL] {
            #expect(FileManager.default.fileExists(atPath: url.path))
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let fileSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
            #expect(fileSize > 0)
        }

        // Validate side-by-side geometry: 3 panels of reference width + two 2px dividers.
        let sideBySideSource = try #require(CGImageSourceCreateWithURL(expectedSideBySideURL as CFURL, nil))
        let sideBySideImage = try #require(CGImageSourceCreateImageAtIndex(sideBySideSource, 0, nil))
        #expect(sideBySideImage.width == referenceImage.width * 3 + 4)
        #expect(sideBySideImage.height == referenceImage.height)

        // Diff image preserves reference dimensions.
        let diffSource = try #require(CGImageSourceCreateWithURL(diffURL as CFURL, nil))
        let diffImage = try #require(CGImageSourceCreateImageAtIndex(diffSource, 0, nil))
        #expect(diffImage.width == referenceImage.width)
        #expect(diffImage.height == referenceImage.height)
    }

    // MARK: 3. Masking

    @Test("Masking changed rectangle restores perfect metrics")
    func maskingChangedRectangleRestoresPerfectMetrics() throws {
        let referenceName = "toolbar-ready-light"
        let referenceImage = try harness.loadReferenceImage(named: referenceName)
        let referencePixels = try RGBAImage(image: referenceImage)

        let changedPointRect = CGRect(x: 100, y: 10, width: 120, height: 30)
        var actualPixels = referencePixels
        let minX = Int(changedPointRect.minX * 2)
        let maxX = Int(changedPointRect.maxX * 2)
        let minY = Int(changedPointRect.minY * 2)
        let maxY = Int(changedPointRect.maxY * 2)
        for y in minY..<maxY {
            for x in minX..<maxX {
                let base = (y * actualPixels.width + x) * 4
                actualPixels.pixels[base] = 255
                actualPixels.pixels[base + 1] = 0
                actualPixels.pixels[base + 2] = 255
                actualPixels.pixels[base + 3] = 255
            }
        }
        let actualImage = try actualPixels.makeCGImage()

        let report = try harness.compare(
            actual: actualImage,
            referenceName: referenceName,
            maskedPointRects: [changedPointRect],
            namedPointRegions: ["changed": changedPointRect],
            channelTolerance: 14
        )

        #expect(report.ssim == 1.0)
        #expect(report.mismatchPercent == 0.0)
        #expect(report.rawMismatchPercent == 0.0)
        #expect(report.meanAbsoluteError == 0.0)

        let changedMetric = try #require(report.regionMetrics["changed"])
        #expect(changedMetric.ssim == 1.0)
        #expect(changedMetric.mismatchPercent == 0.0)
        #expect(changedMetric.rawMismatchPercent == 0.0)
        #expect(changedMetric.meanAbsoluteError == 0.0)

        let totalPixels = referenceImage.width * referenceImage.height
        let maskedPixels = (maxX - minX) * (maxY - minY)
        #expect(report.unmaskedPixelCount == totalPixels - maskedPixels)
    }

    // MARK: 4. Adaptive SwiftUI rendering

    @Test("SwiftUI adaptive colors render distinct @2x Light and Dark images")
    func rendersDistinctLightAndDarkAdaptiveImages() throws {
        let size = CGSize(width: 200, height: 100)
        let lightImage = try harness.renderView(AdaptiveSurfaceView(), size: size, appearance: .aqua)
        let darkImage = try harness.renderView(AdaptiveSurfaceView(), size: size, appearance: .darkAqua)

        #expect(lightImage.width == 400)
        #expect(lightImage.height == 200)
        #expect(darkImage.width == 400)
        #expect(darkImage.height == 200)

        let lightPixels = try RGBAImage(image: lightImage)
        let darkPixels = try RGBAImage(image: darkImage)

        let lightBackground = rgb(at: (4, 4), in: lightPixels)
        let darkBackground = rgb(at: (4, 4), in: darkPixels)
        let lightBackgroundLuma = luminance(lightBackground)
        let darkBackgroundLuma = luminance(darkBackground)

        // Adaptive NSColor background flips from near-white to near-black.
        #expect(lightBackgroundLuma > 200.0)
        #expect(darkBackgroundLuma < 60.0)
        #expect(abs(lightBackgroundLuma - darkBackgroundLuma) > 150.0)

        // @Environment(\.colorScheme) flips the centered square's fill.
        let lightCenter = rgb(at: (200, 100), in: lightPixels)
        let darkCenter = rgb(at: (200, 100), in: darkPixels)
        #expect(luminance(lightCenter) < 40.0)
        #expect(luminance(darkCenter) > 215.0)

        // The rendered buffers are not merely different metadata: pixels differ.
        #expect(lightPixels.pixels != darkPixels.pixels)
    }

    // MARK: 5. Accessibility audit

    @Test("AccessibilityAuditHelper discovers SwiftUI button label and identifier")
    func accessibilityAuditDiscoversButtonLabelAndIdentifier() throws {
        let view = VStack(spacing: 12) {
            Text("Welcome to Mink")
            Button("Open Project") {}
                .accessibilityIdentifier("home.openProject")
            Button(action: {}) {
                Text("Settings")
            }
            .accessibilityIdentifier("home.settings")
        }

        let elements = AccessibilityAuditHelper.audit(
            view,
            size: CGSize(width: 360, height: 240)
        )

        #expect(!elements.isEmpty)

        let openButton = try #require(elements.first { $0.identifier == "home.openProject" })
        #expect(openButton.role == "AXButton")
        #expect(openButton.label == "Open Project" || openButton.title == "Open Project")
        #expect(openButton.isEnabled)

        let settingsButton = try #require(elements.first { $0.identifier == "home.settings" })
        #expect(settingsButton.role == "AXButton")
        #expect(settingsButton.label == "Settings" || settingsButton.title == "Settings")
    }

    // MARK: 6. AA-aware shift regression guard & MSAA tolerance

    @Test("Shifting a high-contrast text and chrome crop by 1px and 2px exceeds 0.3% AA-aware mismatch")
    func pixelShiftRegressionExceedsThreshold() throws {
        let referenceImage = try harness.loadReferenceImage(named: "toolbar-ready-light")
        let referencePixels = try RGBAImage(image: referenceImage)

        // Crop a 600x104 px slice covering text labels, icons, and toolbar pills.
        let crop = cropImage(referencePixels, x: 120, y: 0, width: 600, height: referencePixels.height)
        let shifted1px = shiftImageHorizontally(crop, by: 1)
        let shifted2px = shiftImageHorizontally(crop, by: 2)

        let cropCG = try crop.makeCGImage()
        let report1px = try harness.compare(
            actual: try shifted1px.makeCGImage(),
            reference: cropCG,
            referenceName: "toolbar-shift-1px"
        )
        let report2px = try harness.compare(
            actual: try shifted2px.makeCGImage(),
            reference: cropCG,
            referenceName: "toolbar-shift-2px"
        )

        #expect(report1px.mismatchPercent > 0.3)
        #expect(report2px.mismatchPercent > 0.3)
        #expect(report2px.mismatchPercent > report1px.mismatchPercent)
        #expect(report1px.rawMismatchPercent >= report1px.mismatchPercent)
        #expect(report2px.rawMismatchPercent >= report2px.mismatchPercent)
    }

    @Test("Aligned 4x-MSAA quantized edge vs smooth 256-level AA edge stays within 0.3% AA-aware mismatch")
    func alignedQuantizedMSAAEdgeStaysWithinAAThreshold() throws {
        let width = 160
        let height = 160

        // Render parallel slanted high-contrast bars:
        // - reference uses 4x MSAA quantized coverage (5 discrete levels: 0, 0.25, 0.5, 0.75, 1)
        // - actual uses continuous 256-level AA coverage along the exact same aligned edges.
        let reference = makeSlantedBarsImage(width: width, height: height, quantize4xMSAA: true)
        let actual = makeSlantedBarsImage(width: width, height: height, quantize4xMSAA: false)

        let report = try harness.compare(
            actual: try actual.makeCGImage(),
            reference: try reference.makeCGImage(),
            referenceName: "aligned-msaa-vs-smooth-aa"
        )

        #expect(report.rawMismatchPercent > 0.3)
        #expect(report.mismatchPercent <= 0.3)
        #expect(report.mismatchPercent < report.rawMismatchPercent)
    }

    // MARK: Helpers

    private func cropImage(_ source: RGBAImage, x: Int, y: Int, width: Int, height: Int) -> RGBAImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            let srcStart = ((y + row) * source.width + x) * 4
            let dstStart = row * width * 4
            pixels.replaceSubrange(
                dstStart..<(dstStart + width * 4),
                with: source.pixels[srcStart..<(srcStart + width * 4)]
            )
        }
        return RGBAImage(width: width, height: height, pixels: pixels)
    }

    private func shiftImageHorizontally(_ source: RGBAImage, by dx: Int) -> RGBAImage {
        var pixels = [UInt8](repeating: 0, count: source.width * source.height * 4)
        for y in 0..<source.height {
            for x in 0..<source.width {
                let srcX = max(0, min(source.width - 1, x - dx))
                let srcBase = (y * source.width + srcX) * 4
                let dstBase = (y * source.width + x) * 4
                pixels[dstBase] = source.pixels[srcBase]
                pixels[dstBase + 1] = source.pixels[srcBase + 1]
                pixels[dstBase + 2] = source.pixels[srcBase + 2]
                pixels[dstBase + 3] = source.pixels[srcBase + 3]
            }
        }
        return RGBAImage(width: source.width, height: source.height, pixels: pixels)
    }

    private func makeSlantedBarsImage(width: Int, height: Int, quantize4xMSAA: Bool) -> RGBAImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let bg: (Double, Double, Double) = (250.0, 251.0, 252.0)
        let fg: (Double, Double, Double) = (32.0, 40.0, 50.0)
        // Normal vector for a gentle 1:3 slanted edge.
        let nx = 3.0 / sqrt(10.0)
        let ny = -1.0 / sqrt(10.0)
        let barCenters: [Double] = [30.0, 70.0, 110.0]
        let halfWidth = 10.0

        for y in 0..<height {
            for x in 0..<width {
                var coverage = 0.0
                for center in barCenters {
                    let signedDist = (Double(x) - center) * nx + Double(y) * ny
                    let edgeDist = halfWidth - abs(signedDist)
                    // 1-pixel transition band centered on the mathematical edge.
                    let smoothAlpha = min(1.0, max(0.0, edgeDist + 0.5))
                    let alpha: Double
                    if quantize4xMSAA {
                        // 4x MSAA produces 5 discrete coverage levels (0, 0.25, 0.5, 0.75, 1.0).
                        alpha = (smoothAlpha * 4.0).rounded() / 4.0
                    } else {
                        alpha = smoothAlpha
                    }
                    coverage = max(coverage, alpha)
                }
                let base = (y * width + x) * 4
                pixels[base] = UInt8((bg.0 * (1.0 - coverage) + fg.0 * coverage).rounded())
                pixels[base + 1] = UInt8((bg.1 * (1.0 - coverage) + fg.1 * coverage).rounded())
                pixels[base + 2] = UInt8((bg.2 * (1.0 - coverage) + fg.2 * coverage).rounded())
                pixels[base + 3] = 255
            }
        }
        return RGBAImage(width: width, height: height, pixels: pixels)
    }

    private func rgb(at point: (x: Int, y: Int), in image: RGBAImage) -> (r: Int, g: Int, b: Int) {
        let base = (point.y * image.width + point.x) * 4
        return (
            r: Int(image.pixels[base]),
            g: Int(image.pixels[base + 1]),
            b: Int(image.pixels[base + 2])
        )
    }

    private func luminance(_ color: (r: Int, g: Int, b: Int)) -> Double {
        0.299 * Double(color.r) + 0.587 * Double(color.g) + 0.114 * Double(color.b)
    }
    }
}

private struct AdaptiveSurfaceView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color(nsColor: adaptiveBackground)
            RoundedRectangle(cornerRadius: 8)
                .fill(colorScheme == .dark ? Color.white : Color.black)
                .frame(width: 40, height: 40)
        }
    }

    private var adaptiveBackground: NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark
                ? NSColor(srgbRed: 0.05, green: 0.06, blue: 0.10, alpha: 1.0)
                : NSColor(srgbRed: 0.98, green: 0.96, blue: 0.92, alpha: 1.0)
        }
    }
}
