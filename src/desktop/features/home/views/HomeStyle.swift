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
    static let focusRing = MinkColorToken(lightHex: "#266BCB", darkHex: "#85BEFF")
    static let primaryHoverOverlay = MinkColorToken(lightHex: "#FFFFFF18", darkHex: "#FFFFFF18")
    static let primaryPressedOverlay = MinkColorToken(lightHex: "#0000001C", darkHex: "#00000024")
    static let secondaryHoverOverlay = MinkColorToken(lightHex: "#162A430D", darkHex: "#FFFFFF10")
    static let secondaryPressedOverlay = MinkColorToken(lightHex: "#162A4318", darkHex: "#FFFFFF1A")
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

    /// Places a static `Text` view inside a bounded Metal layer so font
    /// smoothing matches Pencil rendering without expanding the layer to the
    /// parent container.
    @MainActor
    func homeTextPlaced(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        alignment: Alignment = .topLeading
    ) -> some View {
        frame(width: width, height: height, alignment: alignment)
            .drawingGroup()
            .position(x: x + width / 2, y: y + height / 2)
    }
}
