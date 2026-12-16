import AppKit
import MinkDesignSystem
import SwiftUI

/// Single-line full-value / explanation popover matching Pencil `Full value`
/// (`XN2M0`, `V9KxHs`) and `Run unavailable explanation` (`QgRZx`): popover
/// surface, 1pt outline, 12pt horizontal padding, and 13pt primary text.
@MainActor
public struct WorkbenchTooltipPopoverView: View {
    public let text: String
    public let width: CGFloat
    public let height: CGFloat
    public let cornerRadius: CGFloat
    public let font: NSFont
    public let textVerticalOffset: CGFloat

    public init(
        text: String,
        width: CGFloat,
        height: CGFloat = 30,
        cornerRadius: CGFloat = 6,
        font: NSFont? = nil,
        textVerticalOffset: CGFloat = 0
    ) {
        self.text = text
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.font = font ?? WorkbenchNSFonts.ui13Regular
        self.textVerticalOffset = textVerticalOffset
    }

    /// Natural width of a single-line tooltip: measured 13pt text plus 12pt
    /// leading and trailing padding, clamped to a canonical minimum.
    public static func measuredWidth(
        for text: String,
        minimum: CGFloat,
        horizontalPadding: CGFloat = 12,
        font: NSFont? = nil
    ) -> CGFloat {
        let resolvedFont = font ?? MinkTypography.nsFont(size: 13, weight: .regular, family: .ui)
        let measured = ceil((text as NSString).size(withAttributes: [.font: resolvedFont]).width)
        return max(minimum, measured + horizontalPadding * 2)
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
                .frame(width: width, height: height)

            MinkCrispText(
                text,
                font: font,
                color: MinkPalette.popoverTextPrimary.color,
                horizontalAlignment: .leading,
                verticalAlignment: .center,
                lineLimit: 1
            )
            .fixedSize()
            .frame(width: max(0, width - 24), height: height, alignment: .leading)
            .offset(x: 12, y: textVerticalOffset)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier("workbench.tooltip")
    }
}

/// `lucide:circle-alert` glyph rendered manually for the run-unavailable
/// compact toolbar state (not part of the shared design-system catalog).
@MainActor
struct WorkbenchCircleAlertIcon: View {
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let height: CGFloat
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let scaleX = size.width / 24.0
            let scaleY = size.height / 24.0
            let scale = min(scaleX, scaleY)
            let originX = (size.width - 24.0 * scale) / 2.0
            let originY = (size.height - 24.0 * scale) / 2.0
            let transform = CGAffineTransform(translationX: originX, y: originY).scaledBy(x: scale, y: scale)

            var circle = Path()
            circle.addEllipse(in: CGRect(x: 2, y: 2, width: 20, height: 20))
            context.stroke(
                circle.applying(transform),
                with: .color(tint),
                style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round, lineJoin: .round)
            )

            var line = Path()
            line.move(to: CGPoint(x: 12, y: 8))
            line.addLine(to: CGPoint(x: 12, y: 12))
            context.stroke(
                line.applying(transform),
                with: .color(tint),
                style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round, lineJoin: .round)
            )

            var dot = Path()
            dot.move(to: CGPoint(x: 12, y: 16))
            dot.addLine(to: CGPoint(x: 12.01, y: 16))
            context.stroke(
                dot.applying(transform),
                with: .color(tint),
                style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(width: width, height: height)
        .offset(x: x, y: y)
        .accessibilityHidden(true)
    }
}
