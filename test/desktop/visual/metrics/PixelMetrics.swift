import Foundation

/// Normalized 8-bit sRGB RGBA (premultiplied alpha, byte order R,G,B,A) pixel buffer.
/// Row 0 corresponds to the top of the image, matching CGImage and top-left origin point coordinates.
package struct RGBAImage: Sendable {
    package let width: Int
    package let height: Int
    package var pixels: [UInt8]

    package init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

package enum PixelMetrics {
    package struct PixelRect {
        package let minX: Int
        package let minY: Int
        package let maxX: Int
        package let maxY: Int

        package init(minX: Int, minY: Int, maxX: Int, maxY: Int) {
            self.minX = minX
            self.minY = minY
            self.maxX = maxX
            self.maxY = maxY
        }

        var isEmpty: Bool { minX >= maxX || minY >= maxY }
    }

    package struct PixelStatistics {
        package let unmaskedPixelCount: Int
        package let mismatchCount: Int
        package let rawMismatchCount: Int
        package let meanAbsoluteError: Double
        package let mismatchPercent: Double
        package let rawMismatchPercent: Double
    }

    @inline(__always)
    package static func isMasked(_ mask: [Bool], index: Int) -> Bool {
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

    package static func pixelStatistics(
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

    package static func ssim(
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
}
