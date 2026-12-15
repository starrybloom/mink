import CoreGraphics
import SwiftUI

/// Vector definition for a single icon, embedded from the Pencil specs.
public struct MinkIconDefinition: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case fill
        case stroke(lineWidth: CGFloat)
        case glyph(String)
    }

    public let paths: [String]
    public let viewBox: CGRect
    public let width: CGFloat
    public let height: CGFloat
    public let kind: Kind
    /// Pencil baked a rotation (90° / -90°) onto ten tool-rail icons.
    public let bakedPencilRotation: Int?
    public let accessibilityLabel: String

    public init(
        paths: [String],
        viewBox: CGRect,
        width: CGFloat,
        height: CGFloat,
        kind: Kind,
        bakedPencilRotation: Int? = nil,
        accessibilityLabel: String
    ) {
        self.paths = paths
        self.viewBox = viewBox
        self.width = width
        self.height = height
        self.kind = kind
        self.bakedPencilRotation = bakedPencilRotation
        self.accessibilityLabel = accessibilityLabel
    }

    /// Parses and scales the definition's paths into `rect`, preserving aspect
    /// ratio and centering the viewBox.
    public func path(in rect: CGRect) -> Path? {
        guard !paths.isEmpty, viewBox.width > 0, viewBox.height > 0 else {
            return nil
        }
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        guard scale > 0 else { return nil }
        let scaledWidth = viewBox.width * scale
        let scaledHeight = viewBox.height * scale
        let originX = rect.minX + (rect.width - scaledWidth) / 2
        let originY = rect.minY + (rect.height - scaledHeight) / 2
        let transform = CGAffineTransform(
            a: scale,
            b: 0,
            c: 0,
            d: scale,
            tx: originX - viewBox.minX * scale,
            ty: originY - viewBox.minY * scale
        )

        var combined = Path()
        for source in paths {
            let parsed = MinkSVGPathParser.path(from: source)
            var mutableTransform = transform
            if let transformed = parsed.cgPath.copy(using: &mutableTransform) {
                combined.addPath(Path(transformed))
            } else {
                combined.addPath(parsed.applying(transform))
            }
        }
        return combined
    }
}
