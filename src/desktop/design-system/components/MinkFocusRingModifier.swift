import SwiftUI

/// Draws the shared Mink keyboard focus ring around a control.
@MainActor
public struct MinkFocusRingModifier: ViewModifier {
    public let isFocused: Bool
    public let isEnabled: Bool
    public let cornerRadius: CGFloat
    public let color: MinkColorToken
    public let lineWidth: CGFloat
    public let offset: CGFloat

    public init(
        isFocused: Bool,
        isEnabled: Bool = true,
        cornerRadius: CGFloat = MinkMetrics.controlCornerRadius,
        color: MinkColorToken = MinkPalette.focusRing,
        lineWidth: CGFloat = MinkMetrics.focusRingWidth,
        offset: CGFloat = MinkMetrics.focusRingOffset
    ) {
        self.isFocused = isFocused
        self.isEnabled = isEnabled
        self.cornerRadius = cornerRadius
        self.color = color
        self.lineWidth = lineWidth
        self.offset = offset
    }

    public func body(content: Content) -> some View {
        content.overlay {
            if isFocused && isEnabled {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(color.color, lineWidth: lineWidth)
                    .padding(-offset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

public extension View {
    @MainActor
    func minkFocusRing(
        isFocused: Bool,
        isEnabled: Bool = true,
        cornerRadius: CGFloat = MinkMetrics.controlCornerRadius
    ) -> some View {
        modifier(
            MinkFocusRingModifier(
                isFocused: isFocused,
                isEnabled: isEnabled,
                cornerRadius: cornerRadius
            )
        )
    }
}
