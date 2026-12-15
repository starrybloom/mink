import SwiftUI

/// A 1pt hairline divider using the shared Mink hairline token.
@MainActor
public struct MinkHairlineDivider: View {
    public enum Axis: Sendable {
        case horizontal
        case vertical
    }

    public let axis: Axis
    public let color: MinkColorToken

    public init(
        axis: Axis = .horizontal,
        color: MinkColorToken = MinkPalette.hairline
    ) {
        self.axis = axis
        self.color = color
    }

    public var body: some View {
        Rectangle()
            .fill(color.color)
            .frame(
                width: axis == .vertical ? MinkMetrics.hairlineThickness : nil,
                height: axis == .horizontal ? MinkMetrics.hairlineThickness : nil
            )
            .accessibilityHidden(true)
    }
}
