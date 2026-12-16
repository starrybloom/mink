import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

// MARK: - Errors

enum VisualSnapshotError: Error, CustomStringConvertible {
    case invalidImageDimensions(width: Int, height: Int)
    case bitmapContextCreationFailed
    case colorSpaceUnavailable
    case cgImageCreationFailed
    case referenceNotFound(String)
    case referenceLoadFailed(String)
    case imageDimensionMismatch(referenceName: String, actual: CGSize, reference: CGSize)
    case pngEncodingFailed(URL)

    var description: String {
        switch self {
        case let .invalidImageDimensions(width, height):
            return "Invalid image dimensions: \(width)x\(height)"
        case .bitmapContextCreationFailed:
            return "Failed to create a bitmap graphics context"
        case .colorSpaceUnavailable:
            return "Failed to create the sRGB color space"
        case .cgImageCreationFailed:
            return "Failed to create a CGImage from normalized pixel data"
        case let .referenceNotFound(name):
            return "Reference PNG not found for '\(name)' in \(VisualSnapshotHarness.referencesDirectory.path)"
        case let .referenceLoadFailed(name):
            return "Failed to decode reference PNG for '\(name)'"
        case let .imageDimensionMismatch(referenceName, actual, reference):
            return "Image dimensions differ for '\(referenceName)': actual \(Int(actual.width))x\(Int(actual.height)) px, reference \(Int(reference.width))x\(Int(reference.height)) px"
        case let .pngEncodingFailed(url):
            return "Failed to encode PNG at \(url.path)"
        }
    }
}

// MARK: - Metrics

struct RegionDiffMetric: Sendable, Equatable {
    let ssim: Double
    let meanAbsoluteError: Double
    let mismatchPercent: Double
    let rawMismatchPercent: Double
}

struct PixelDiffReport: Sendable, Equatable {
    let ssim: Double
    let meanAbsoluteError: Double
    let mismatchPercent: Double
    let rawMismatchPercent: Double
    let unmaskedPixelCount: Int
    let regionMetrics: [String: RegionDiffMetric]
}

// MARK: - Normalized RGBA image

/// Normalized 8-bit sRGB RGBA (premultiplied alpha, byte order R,G,B,A) pixel buffer.
/// Row 0 corresponds to the top of the image, matching CGImage and top-left origin point coordinates.
struct RGBAImage: Sendable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    init(image: CGImage) throws {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw VisualSnapshotError.invalidImageDimensions(width: width, height: height)
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw VisualSnapshotError.colorSpaceUnavailable
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        let drawn = bytes.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            context.interpolationQuality = .none
            context.setShouldAntialias(false)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw VisualSnapshotError.bitmapContextCreationFailed
        }
        self.width = width
        self.height = height
        self.pixels = bytes
    }

    func makeCGImage() throws -> CGImage {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw VisualSnapshotError.colorSpaceUnavailable
        }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw VisualSnapshotError.cgImageCreationFailed
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else {
            throw VisualSnapshotError.cgImageCreationFailed
        }
        return image
    }
}

// MARK: - Harness

@MainActor
struct VisualSnapshotHarness {
    let scaleFactor: CGFloat

    init(scaleFactor: CGFloat = 2.0) {
        self.scaleFactor = scaleFactor
    }

    nonisolated static var testDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    }

    nonisolated static var referencesDirectory: URL {
        testDirectory.appendingPathComponent("references", isDirectory: true)
    }

    nonisolated static var artifactsDirectory: URL {
        testDirectory.appendingPathComponent("artifacts", isDirectory: true)
    }

    // MARK: Rendering

    func renderView<V: View>(
        _ view: V,
        size: CGSize,
        appearance: NSAppearance.Name,
        isActiveWindow: Bool = true
    ) throws -> CGImage {
        AccessibilityAuditHelper.drainMainRunLoopStop()
        _ = NSApplication.shared

        let colorScheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let wrapped = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, colorScheme)
            .environment(\.controlActiveState, isActiveWindow ? .key : .inactive)

        let hostingView = NSHostingView(rootView: wrapped)
        let contentRect = NSRect(origin: .zero, size: size)

        let window = OffscreenHostingWindow(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            allowsKey: isActiveWindow
        )
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        hostingView.frame = contentRect
        hostingView.wantsLayer = true
        hostingView.layer?.contentsScale = scaleFactor

        forcedLayout(window: window, hostingView: hostingView)

        let pixelWidth = Int(round(size.width * scaleFactor))
        let pixelHeight = Int(round(size.height * scaleFactor))
        guard pixelWidth > 0, pixelHeight > 0 else {
            throw VisualSnapshotError.invalidImageDimensions(width: pixelWidth, height: pixelHeight)
        }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: [],
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw VisualSnapshotError.bitmapContextCreationFailed
        }
        rep.size = size

        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

        guard let image = rep.cgImage else {
            throw VisualSnapshotError.cgImageCreationFailed
        }
        window.orderOut(nil)
        window.close()
        AccessibilityAuditHelper.drainMainRunLoopStop()
        return image
    }

    private func forcedLayout(window: NSWindow, hostingView: NSHostingView<some View>) {
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        hostingView.displayIfNeeded()

        // Let SwiftUI/AppKit flush any scheduled layout or display work between passes.
        for _ in 0..<3 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
    }

    // MARK: Reference loading

    func loadReferenceImage(named referenceName: String) throws -> CGImage {
        let url = Self.referencesDirectory.appendingPathComponent("\(referenceName).png")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw VisualSnapshotError.referenceNotFound(referenceName)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw VisualSnapshotError.referenceLoadFailed(referenceName)
        }
        return image
    }

    // MARK: Diffing

    func compare(
        actual: CGImage,
        referenceName: String,
        maskedPointRects: [CGRect] = [],
        namedPointRegions: [String: CGRect] = [:],
        channelTolerance: Int = 14
    ) throws -> PixelDiffReport {
        let reference = try loadReferenceImage(named: referenceName)
        return try compare(
            actual: actual,
            reference: reference,
            referenceName: referenceName,
            maskedPointRects: maskedPointRects,
            namedPointRegions: namedPointRegions,
            channelTolerance: channelTolerance
        )
    }

    func compare(
        actual: CGImage,
        reference: CGImage,
        referenceName: String,
        maskedPointRects: [CGRect] = [],
        namedPointRegions: [String: CGRect] = [:],
        channelTolerance: Int = 14
    ) throws -> PixelDiffReport {
        let actualPixels = try RGBAImage(image: actual)
        let referencePixels = try RGBAImage(image: reference)

        guard actualPixels.width == referencePixels.width,
              actualPixels.height == referencePixels.height else {
            throw VisualSnapshotError.imageDimensionMismatch(
                referenceName: referenceName,
                actual: CGSize(width: actualPixels.width, height: actualPixels.height),
                reference: CGSize(width: referencePixels.width, height: referencePixels.height)
            )
        }

        let width = actualPixels.width
        let height = actualPixels.height
        let maskedPixelRects = Self.pixelRects(
            fromPointRects: maskedPointRects,
            width: width,
            height: height
        )
        let mask = Self.makeMask(pixelRects: maskedPixelRects, width: width, height: height)

        let fullRect = PixelRect(minX: 0, minY: 0, maxX: width, maxY: height)
        let overallPixels = Self.pixelStatistics(
            actual: actualPixels,
            reference: referencePixels,
            mask: mask,
            region: fullRect,
            channelTolerance: channelTolerance
        )
        let overallSSIM = Self.ssim(
            actual: actualPixels,
            reference: referencePixels,
            mask: mask,
            region: fullRect
        )

        var regionMetrics: [String: RegionDiffMetric] = [:]
        for (regionName, pointRect) in namedPointRegions {
            guard let pixelRect = Self.pixelRect(
                fromPointRect: pointRect,
                width: width,
                height: height
            ) else {
                regionMetrics[regionName] = RegionDiffMetric(
                    ssim: 1.0,
                    meanAbsoluteError: 0.0,
                    mismatchPercent: 0.0,
                    rawMismatchPercent: 0.0
                )
                continue
            }
            let stats = Self.pixelStatistics(
                actual: actualPixels,
                reference: referencePixels,
                mask: mask,
                region: pixelRect,
                channelTolerance: channelTolerance
            )
            let regionSSIM = Self.ssim(
                actual: actualPixels,
                reference: referencePixels,
                mask: mask,
                region: pixelRect
            )
            regionMetrics[regionName] = RegionDiffMetric(
                ssim: regionSSIM,
                meanAbsoluteError: stats.meanAbsoluteError,
                mismatchPercent: stats.mismatchPercent,
                rawMismatchPercent: stats.rawMismatchPercent
            )
        }

        return PixelDiffReport(
            ssim: overallSSIM,
            meanAbsoluteError: overallPixels.meanAbsoluteError,
            mismatchPercent: overallPixels.mismatchPercent,
            rawMismatchPercent: overallPixels.rawMismatchPercent,
            unmaskedPixelCount: overallPixels.unmaskedPixelCount,
            regionMetrics: regionMetrics
        )
    }

    // MARK: Artifacts

    @discardableResult
    func writeArtifacts(
        name: String,
        actual: CGImage,
        reference: CGImage,
        maskedPointRects: [CGRect] = []
    ) throws -> URL {
        let actualPixels = try RGBAImage(image: actual)
        let referencePixels = try RGBAImage(image: reference)

        guard actualPixels.width == referencePixels.width,
              actualPixels.height == referencePixels.height else {
            throw VisualSnapshotError.imageDimensionMismatch(
                referenceName: name,
                actual: CGSize(width: actualPixels.width, height: actualPixels.height),
                reference: CGSize(width: referencePixels.width, height: referencePixels.height)
            )
        }

        let width = actualPixels.width
        let height = actualPixels.height
        let maskedPixelRects = Self.pixelRects(
            fromPointRects: maskedPointRects,
            width: width,
            height: height
        )
        let mask = Self.makeMask(pixelRects: maskedPixelRects, width: width, height: height)

        let diffPixels = Self.makeDiffImage(
            actual: actualPixels,
            reference: referencePixels,
            mask: mask
        )
        let sideBySidePixels = Self.makeSideBySideComposite(
            reference: referencePixels,
            actual: actualPixels,
            diff: diffPixels
        )

        let directory = Self.artifactsDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let actualURL = directory.appendingPathComponent("actual.png")
        let diffURL = directory.appendingPathComponent("diff.png")
        let sideBySideURL = directory.appendingPathComponent("side-by-side.png")

        try Self.writePNG(actualPixels.makeCGImage(), to: actualURL)
        try Self.writePNG(diffPixels.makeCGImage(), to: diffURL)
        try Self.writePNG(sideBySidePixels.makeCGImage(), to: sideBySideURL)

        return sideBySideURL
    }

    // MARK: Assertion helper

    @discardableResult
    func assertMatchesReference<V: View>(
        _ view: V,
        referenceName: String,
        size: CGSize,
        appearance: NSAppearance.Name,
        maskedPointRects: [CGRect] = [],
        namedPointRegions: [String: CGRect] = [:],
        channelTolerance: Int = 14,
        minSSIM: Double = 0.94,
        maxMismatchPercent: Double = 0.3,
        maxRawMismatchPercent: Double? = nil,
        isActiveWindow: Bool = true,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> PixelDiffReport {
        let actual = try renderView(
            view,
            size: size,
            appearance: appearance,
            isActiveWindow: isActiveWindow
        )
        let reference = try loadReferenceImage(named: referenceName)
        let report = try compare(
            actual: actual,
            reference: reference,
            referenceName: referenceName,
            maskedPointRects: maskedPointRects,
            namedPointRegions: namedPointRegions,
            channelTolerance: channelTolerance
        )

        let rawFailed = maxRawMismatchPercent.map { report.rawMismatchPercent > $0 } ?? false
        let failed = report.ssim < minSSIM || report.mismatchPercent > maxMismatchPercent || rawFailed
        let forceSave = ProcessInfo.processInfo.environment["MINK_SAVE_VISUAL_DIFFS"] == "1"
        var artifactURL: URL?
        if failed || forceSave {
            artifactURL = try writeArtifacts(
                name: referenceName,
                actual: actual,
                reference: reference,
                maskedPointRects: maskedPointRects
            )
        }

        let regionDiagnostics: String
        if report.regionMetrics.isEmpty {
            regionDiagnostics = "regions: none"
        } else {
            let entries = report.regionMetrics.keys.sorted().map { key -> String in
                let metric = report.regionMetrics[key]!
                return "\(key){ssim=\(Self.format(metric.ssim)), mae=\(Self.format(metric.meanAbsoluteError)), mismatch=\(Self.format(metric.mismatchPercent))%, raw=\(Self.format(metric.rawMismatchPercent))%}"
            }
            regionDiagnostics = "regions: " + entries.joined(separator: ", ")
        }

        let artifactDiagnostics: String
        if let artifactURL {
            artifactDiagnostics = "side-by-side: \(artifactURL.path)"
        } else {
            artifactDiagnostics = "side-by-side: not written (thresholds passed; set MINK_SAVE_VISUAL_DIFFS=1 to save into \(Self.artifactsDirectory.appendingPathComponent(referenceName).path))"
        }

        let appearanceName = appearance.rawValue
        let rawThresholdText = maxRawMismatchPercent.map { " (max \(Self.format($0))%)" } ?? ""
        let summary = "reference=\(referenceName) appearance=\(appearanceName) size=\(Self.format(Double(size.width)))x\(Self.format(Double(size.height)))pt "
            + "ssim=\(Self.format(report.ssim)) (min \(Self.format(minSSIM))) "
            + "mae=\(Self.format(report.meanAbsoluteError)) "
            + "mismatch=\(Self.format(report.mismatchPercent))% (max \(Self.format(maxMismatchPercent))%) "
            + "raw=\(Self.format(report.rawMismatchPercent))%\(rawThresholdText) "
            + "unmaskedPixels=\(report.unmaskedPixelCount) "
            + "\(regionDiagnostics) | \(artifactDiagnostics)"

        #expect(
            report.ssim >= minSSIM,
            Comment(rawValue: "SSIM below threshold. " + summary),
            sourceLocation: sourceLocation
        )
        #expect(
            report.mismatchPercent <= maxMismatchPercent,
            Comment(rawValue: "Mismatch percent above threshold. " + summary),
            sourceLocation: sourceLocation
        )
        if let maxRawMismatchPercent {
            #expect(
                report.rawMismatchPercent <= maxRawMismatchPercent,
                Comment(rawValue: "Raw mismatch percent above threshold. " + summary),
                sourceLocation: sourceLocation
            )
        }

        AccessibilityAuditHelper.drainMainRunLoopStop()
        return report
    }

    // MARK: - Internals

    private static func format(_ value: Double) -> String {
        String(format: "%.4f", value)
    }

    private struct PixelRect {
        let minX: Int
        let minY: Int
        let maxX: Int
        let maxY: Int

        var isEmpty: Bool { minX >= maxX || minY >= maxY }
    }

    private struct PixelStatistics {
        let unmaskedPixelCount: Int
        let mismatchCount: Int
        let rawMismatchCount: Int
        let meanAbsoluteError: Double
        let mismatchPercent: Double
        let rawMismatchPercent: Double
    }

    private static func pixelRect(fromPointRect rect: CGRect, width: Int, height: Int) -> PixelRect? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let minX = max(0, Int(floor(rect.minX * 2.0)))
        let minY = max(0, Int(floor(rect.minY * 2.0)))
        let maxX = min(width, Int(ceil(rect.maxX * 2.0)))
        let maxY = min(height, Int(ceil(rect.maxY * 2.0)))
        guard minX < maxX, minY < maxY else { return nil }
        return PixelRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }

    private static func pixelRects(fromPointRects rects: [CGRect], width: Int, height: Int) -> [PixelRect] {
        rects.compactMap { pixelRect(fromPointRect: $0, width: width, height: height) }
    }

    private static func makeMask(pixelRects: [PixelRect], width: Int, height: Int) -> [Bool] {
        guard !pixelRects.isEmpty else { return [] }
        var mask = [Bool](repeating: false, count: width * height)
        for rect in pixelRects {
            for y in rect.minY..<rect.maxY {
                let rowStart = y * width
                for x in rect.minX..<rect.maxX {
                    mask[rowStart + x] = true
                }
            }
        }
        return mask
    }

    @inline(__always)
    private static func isMasked(_ mask: [Bool], index: Int) -> Bool {
        !mask.isEmpty && mask[index]
    }

    // MARK: - Vysniauskas (2009) / Mapbox pixelmatch AA detection

    @inline(__always)
    private static func yiqDeltaY(dR: Double, dG: Double, dB: Double) -> Double {
        0.29889531 * dR + 0.58662247 * dG + 0.11448223 * dB
    }

    private static func hasManySiblings(
        _ img: [UInt8],
        width: Int,
        height: Int,
        x1: Int,
        y1: Int
    ) -> Bool {
        let x0 = max(x1 - 1, 0)
        let y0 = max(y1 - 1, 0)
        let x2 = min(x1 + 1, width - 1)
        let y2 = min(y1 + 1, height - 1)
        let pos = (y1 * width + x1) * 4
        let r0 = img[pos]
        let g0 = img[pos + 1]
        let b0 = img[pos + 2]
        var zeroes = (x1 == x0 || x1 == x2 || y1 == y0 || y1 == y2) ? 1 : 0

        for x in x0...x2 {
            for y in y0...y2 {
                if x == x1 && y == y1 { continue }
                let pos2 = (y * width + x) * 4
                if r0 == img[pos2] && g0 == img[pos2 + 1] && b0 == img[pos2 + 2] {
                    zeroes += 1
                    if zeroes > 2 { return true }
                }
            }
        }
        return false
    }

    private static func isAntialiased(
        _ img: [UInt8],
        _ img2: [UInt8],
        width: Int,
        height: Int,
        x1: Int,
        y1: Int
    ) -> Bool {
        let x0 = max(x1 - 1, 0)
        let y0 = max(y1 - 1, 0)
        let x2 = min(x1 + 1, width - 1)
        let y2 = min(y1 + 1, height - 1)
        let pos = (y1 * width + x1) * 4
        let r1 = Double(img[pos])
        let g1 = Double(img[pos + 1])
        let b1 = Double(img[pos + 2])
        var zeroes = (x1 == x0 || x1 == x2 || y1 == y0 || y1 == y2) ? 1 : 0

        var minD = 0.0
        var maxD = 0.0
        var minX = x1
        var minY = y1
        var maxX = x1
        var maxY = y1

        for x in x0...x2 {
            for y in y0...y2 {
                if x == x1 && y == y1 { continue }
                let pos2 = (y * width + x) * 4
                let delta = yiqDeltaY(
                    dR: r1 - Double(img[pos2]),
                    dG: g1 - Double(img[pos2 + 1]),
                    dB: b1 - Double(img[pos2 + 2])
                )
                if delta == 0.0 {
                    zeroes += 1
                    if zeroes > 2 { return false }
                } else if delta < minD {
                    minD = delta
                    minX = x
                    minY = y
                } else if delta > maxD {
                    maxD = delta
                    maxX = x
                    maxY = y
                }
            }
        }

        if minD == 0.0 || maxD == 0.0 { return false }

        return (hasManySiblings(img, width: width, height: height, x1: minX, y1: minY)
            && hasManySiblings(img2, width: width, height: height, x1: minX, y1: minY))
            || (hasManySiblings(img, width: width, height: height, x1: maxX, y1: maxY)
                && hasManySiblings(img2, width: width, height: height, x1: maxX, y1: maxY))
    }

    private static func pixelStatistics(
        actual: RGBAImage,
        reference: RGBAImage,
        mask: [Bool],
        region: PixelRect,
        channelTolerance: Int
    ) -> PixelStatistics {
        let width = actual.width
        let height = actual.height
        let actualPixels = actual.pixels
        let referencePixels = reference.pixels
        let tolerance = max(0, channelTolerance)

        var unmaskedPixelCount = 0
        var rawMismatchCount = 0
        var mismatchCount = 0
        var absoluteErrorSum = 0

        for y in region.minY..<region.maxY {
            let rowStart = y * width
            for x in region.minX..<region.maxX {
                let pixelIndex = rowStart + x
                if isMasked(mask, index: pixelIndex) { continue }
                unmaskedPixelCount += 1
                let base = pixelIndex * 4
                let dR = abs(Int(actualPixels[base]) - Int(referencePixels[base]))
                let dG = abs(Int(actualPixels[base + 1]) - Int(referencePixels[base + 1]))
                let dB = abs(Int(actualPixels[base + 2]) - Int(referencePixels[base + 2]))
                let dA = abs(Int(actualPixels[base + 3]) - Int(referencePixels[base + 3]))
                absoluteErrorSum += dR + dG + dB + dA
                if max(max(dR, dG), max(dB, dA)) > tolerance {
                    rawMismatchCount += 1
                    let antialiased = isAntialiased(
                        actualPixels,
                        referencePixels,
                        width: width,
                        height: height,
                        x1: x,
                        y1: y
                    ) || isAntialiased(
                        referencePixels,
                        actualPixels,
                        width: width,
                        height: height,
                        x1: x,
                        y1: y
                    )
                    if !antialiased {
                        mismatchCount += 1
                    }
                }
            }
        }

        guard unmaskedPixelCount > 0 else {
            return PixelStatistics(
                unmaskedPixelCount: 0,
                mismatchCount: 0,
                rawMismatchCount: 0,
                meanAbsoluteError: 0.0,
                mismatchPercent: 0.0,
                rawMismatchPercent: 0.0
            )
        }

        let meanAbsoluteError = Double(absoluteErrorSum) / Double(unmaskedPixelCount * 4)
        let mismatchPercent = Double(mismatchCount) / Double(unmaskedPixelCount) * 100.0
        let rawMismatchPercent = Double(rawMismatchCount) / Double(unmaskedPixelCount) * 100.0
        return PixelStatistics(
            unmaskedPixelCount: unmaskedPixelCount,
            mismatchCount: mismatchCount,
            rawMismatchCount: rawMismatchCount,
            meanAbsoluteError: meanAbsoluteError,
            mismatchPercent: mismatchPercent,
            rawMismatchPercent: rawMismatchPercent
        )
    }

    private static func ssim(
        actual: RGBAImage,
        reference: RGBAImage,
        mask: [Bool],
        region: PixelRect
    ) -> Double {
        guard !region.isEmpty else { return 1.0 }
        let width = actual.width
        let actualPixels = actual.pixels
        let referencePixels = reference.pixels
        let c1 = (0.01 * 255.0) * (0.01 * 255.0)
        let c2 = (0.03 * 255.0) * (0.03 * 255.0)
        let blockSize = 8

        var ssimSum = 0.0
        var blockCount = 0

        var blockMinY = region.minY
        while blockMinY < region.maxY {
            let blockMaxY = min(blockMinY + blockSize, region.maxY)
            var blockMinX = region.minX
            while blockMinX < region.maxX {
                let blockMaxX = min(blockMinX + blockSize, region.maxX)

                var count = 0
                var sumX = 0.0
                var sumY = 0.0
                var sumXX = 0.0
                var sumYY = 0.0
                var sumXY = 0.0
                var allIdenticalLuma = true

                for y in blockMinY..<blockMaxY {
                    let rowStart = y * width
                    for x in blockMinX..<blockMaxX {
                        let pixelIndex = rowStart + x
                        if isMasked(mask, index: pixelIndex) { continue }
                        let base = pixelIndex * 4
                        let xLuma = 0.299 * Double(actualPixels[base])
                            + 0.587 * Double(actualPixels[base + 1])
                            + 0.114 * Double(actualPixels[base + 2])
                        let yLuma = 0.299 * Double(referencePixels[base])
                            + 0.587 * Double(referencePixels[base + 1])
                            + 0.114 * Double(referencePixels[base + 2])
                        if xLuma != yLuma { allIdenticalLuma = false }
                        count += 1
                        sumX += xLuma
                        sumY += yLuma
                        sumXX += xLuma * xLuma
                        sumYY += yLuma * yLuma
                        sumXY += xLuma * yLuma
                    }
                }

                if count > 0 {
                    let blockSSIM: Double
                    if allIdenticalLuma {
                        blockSSIM = 1.0
                    } else {
                        let n = Double(count)
                        let meanX = sumX / n
                        let meanY = sumY / n
                        let varX = max(0.0, sumXX / n - meanX * meanX)
                        let varY = max(0.0, sumYY / n - meanY * meanY)
                        let covariance = sumXY / n - meanX * meanY
                        let numerator = (2.0 * meanX * meanY + c1) * (2.0 * covariance + c2)
                        let denominator = (meanX * meanX + meanY * meanY + c1) * (varX + varY + c2)
                        let rawSSIM = denominator == 0 ? 1.0 : numerator / denominator
                        blockSSIM = min(1.0, max(-1.0, rawSSIM))
                    }
                    ssimSum += blockSSIM
                    blockCount += 1
                }

                blockMinX = blockMaxX
            }
            blockMinY = blockMaxY
        }

        guard blockCount > 0 else { return 1.0 }
        return ssimSum / Double(blockCount)
    }

    private static func makeDiffImage(
        actual: RGBAImage,
        reference: RGBAImage,
        mask: [Bool]
    ) -> RGBAImage {
        let width = actual.width
        let height = actual.height
        let pixelCount = width * height
        var output = [UInt8](repeating: 0, count: pixelCount * 4)
        let actualPixels = actual.pixels
        let referencePixels = reference.pixels

        let dimFactor = 0.32
        let highlightThreshold = 64.0
        // Subtle blue tint for masked regions: RGB(40, 100, 210) at 35% blend.
        let maskTintR = 40.0, maskTintG = 100.0, maskTintB = 210.0
        let maskBlend = 0.35
        let maskRetain = 1.0 - maskBlend

        for pixelIndex in 0..<pixelCount {
            let base = pixelIndex * 4
            let refR = Double(referencePixels[base])
            let refG = Double(referencePixels[base + 1])
            let refB = Double(referencePixels[base + 2])
            let dimR = refR * dimFactor
            let dimG = refG * dimFactor
            let dimB = refB * dimFactor

            var outR: Double
            var outG: Double
            var outB: Double

            if isMasked(mask, index: pixelIndex) {
                outR = dimR * maskRetain + maskTintR * maskBlend
                outG = dimG * maskRetain + maskTintG * maskBlend
                outB = dimB * maskRetain + maskTintB * maskBlend
            } else {
                let dR = abs(Double(actualPixels[base]) - refR)
                let dG = abs(Double(actualPixels[base + 1]) - refG)
                let dB = abs(Double(actualPixels[base + 2]) - refB)
                let dA = abs(Double(actualPixels[base + 3]) - Double(referencePixels[base + 3]))
                let delta = max(max(dR, dG), max(dB, dA))
                let weight = min(1.0, delta / highlightThreshold)
                outR = dimR * (1.0 - weight) + 255.0 * weight
                outG = dimG * (1.0 - weight)
                outB = dimB * (1.0 - weight) + 255.0 * weight
            }

            output[base] = UInt8(min(255.0, max(0.0, outR.rounded())))
            output[base + 1] = UInt8(min(255.0, max(0.0, outG.rounded())))
            output[base + 2] = UInt8(min(255.0, max(0.0, outB.rounded())))
            output[base + 3] = 255
        }

        return RGBAImage(width: width, height: height, pixels: output)
    }

    private static func makeSideBySideComposite(
        reference: RGBAImage,
        actual: RGBAImage,
        diff: RGBAImage
    ) -> RGBAImage {
        let width = reference.width
        let height = reference.height
        let dividerWidth = 2
        let compositeWidth = width * 3 + dividerWidth * 2
        let rowBytes = width * 4
        let compositeRowBytes = compositeWidth * 4

        var output = [UInt8](repeating: 0, count: compositeWidth * height * 4)

        // Fill canvas with dark divider/background color RGB(24, 26, 30).
        for index in stride(from: 0, to: output.count, by: 4) {
            output[index] = 24
            output[index + 1] = 26
            output[index + 2] = 30
            output[index + 3] = 255
        }

        let actualOffsetX = width + dividerWidth
        let diffOffsetX = width * 2 + dividerWidth * 2
        let actualOffsetBytes = actualOffsetX * 4
        let diffOffsetBytes = diffOffsetX * 4

        for y in 0..<height {
            let dstRow = y * compositeRowBytes
            let srcRow = y * rowBytes
            output.replaceSubrange(
                dstRow..<(dstRow + rowBytes),
                with: reference.pixels[srcRow..<(srcRow + rowBytes)]
            )
            output.replaceSubrange(
                (dstRow + actualOffsetBytes)..<(dstRow + actualOffsetBytes + rowBytes),
                with: actual.pixels[srcRow..<(srcRow + rowBytes)]
            )
            output.replaceSubrange(
                (dstRow + diffOffsetBytes)..<(dstRow + diffOffsetBytes + rowBytes),
                with: diff.pixels[srcRow..<(srcRow + rowBytes)]
            )
        }

        return RGBAImage(width: compositeWidth, height: height, pixels: output)
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw VisualSnapshotError.pngEncodingFailed(url)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw VisualSnapshotError.pngEncodingFailed(url)
        }
    }
}

// MARK: - Offscreen window

private final class OffscreenHostingWindow: NSWindow {
    private let allowsKey: Bool

    init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool,
        allowsKey: Bool
    ) {
        self.allowsKey = allowsKey
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { allowsKey }
}
