import AppKit
import CoreText
import MinkDesignSystem
import SwiftUI

/// Exact Home colors that are not represented verbatim in `MinkPalette`.
enum HomeColors {
    static let actionIcon = MinkColorToken(lightHex: "#2466A3", darkHex: "#89BEFA")
    static let rowSolutionIcon = MinkColorToken(lightHex: "#7051A5", darkHex: "#C2AEF8")
    static let rowProjectIcon = MinkColorToken(lightHex: "#2466A3", darkHex: "#89BEFA")
    static let missingWarnIcon = MinkColorToken(lightHex: "#945408", darkHex: "#FFCC81")
    static let emptyFolderIcon = MinkColorToken(lightHex: "#7594B6", darkHex: "#829BB8")
    static let popoverHighlight = MinkColorToken(lightHex: "#266BCB", darkHex: "#266BCB")
    static let popoverShadow = MinkColorToken(lightHex: "#00000035", darkHex: "#00000035")
    static let windowShadow = MinkColorToken(lightHex: "#00000028", darkHex: "#00000028")
    static let focusRing = MinkColorToken(lightHex: "#1455C8", darkHex: "#66A3FF")
    static let primaryHoverOverlay = MinkColorToken(lightHex: "#FFFFFF18", darkHex: "#FFFFFF18")
    static let primaryPressedOverlay = MinkColorToken(lightHex: "#0000001C", darkHex: "#00000024")
    static let secondaryHoverOverlay = MinkColorToken(lightHex: "#162A430D", darkHex: "#FFFFFF10")
    static let secondaryPressedOverlay = MinkColorToken(lightHex: "#162A4318", darkHex: "#FFFFFF1A")
    static let missingPinnedIcon = MinkColorToken(lightHex: "#964D04", darkHex: "#F5BA4E")
    static let inactiveTrafficLight = MinkColorToken(lightHex: "#CFD3DC", darkHex: "#3B404C")
    static let locationMenuShadow = MinkColorToken(lightHex: "#00000024", darkHex: "#00000024")
    static let clearHistoryShadow = MinkColorToken(lightHex: "#00000030", darkHex: "#00000030")
}

/// Outer-aligned 2pt focus ring matching Pencil `strokeAlignment: outer`.
/// Frame the view at the target size plus 4pt and place it centered on the
/// target so the ring occupies exactly 2pt outside the target bounds.
struct HomeOuterFocusRing: View {
    let cornerRadius: CGFloat
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius + 2, style: .circular)
            .strokeBorder(color, lineWidth: 2)
    }
}

/// Measures the typographic advance of a string with the same font used by
/// `MinkCrispText`.
enum HomeTextMetrics {
    static func advanceWidth(of text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
}

/// Button style that adds subtle hover and pressed overlays on top of an
/// unchanged idle appearance.
@MainActor
struct HomeInteractiveButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    let isPrimary: Bool
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(
                            isPrimary
                                ? HomeColors.primaryPressedOverlay.color
                                : HomeColors.secondaryPressedOverlay.color
                        )
                        .allowsHitTesting(false)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(
                            isPrimary
                                ? HomeColors.primaryHoverOverlay.color
                                : HomeColors.secondaryHoverOverlay.color
                        )
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Renders a blurred rounded-rectangle drop shadow behind a window or popover
/// using a `Canvas` filter. This matches the Pencil `effect` specs without
/// using SwiftUI's `.shadow` modifier, which interacts poorly with offscreen
/// `NSApplication` launches in the headless visual test harness.
struct HomeSoftShadow: View {
    let shapeSize: CGSize
    let cornerRadius: CGFloat
    let color: Color
    let blurRadius: CGFloat
    let offsetY: CGFloat
    let padding: CGFloat

    var body: some View {
        Canvas { context, _ in
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: blurRadius))
            let rect = CGRect(
                x: padding,
                y: padding + offsetY,
                width: shapeSize.width,
                height: shapeSize.height
            )
            shadowContext.fill(
                Path(roundedRect: rect, cornerRadius: cornerRadius),
                with: .color(color)
            )
        }
        .frame(
            width: shapeSize.width + padding * 2,
            height: shapeSize.height + padding * 2
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Places a fixed-size view with its top-left corner at the given point
    /// inside an absolutely positioned container.
    @MainActor
    func homePlaced(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        alignment: Alignment = .topLeading
    ) -> some View {
        frame(width: width, height: height, alignment: alignment)
            .position(x: x + width / 2, y: y + height / 2)
    }
}
