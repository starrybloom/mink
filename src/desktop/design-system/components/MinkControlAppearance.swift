import CoreGraphics
import SwiftUI

/// Visual description of a control in a given interaction state.
public struct MinkControlAppearance: Hashable, Sendable {
    public let fill: MinkColorToken?
    public let border: MinkColorToken?
    public let fillOpacity: Double
    public let contentOpacity: Double
    public let showsFocusRing: Bool
    public let allowsHover: Bool
    public let allowsActivation: Bool
    public let isEnabled: Bool

    public init(
        fill: MinkColorToken?,
        border: MinkColorToken?,
        fillOpacity: Double,
        contentOpacity: Double,
        showsFocusRing: Bool,
        allowsHover: Bool,
        allowsActivation: Bool,
        isEnabled: Bool
    ) {
        self.fill = fill
        self.border = border
        self.fillOpacity = fillOpacity
        self.contentOpacity = contentOpacity
        self.showsFocusRing = showsFocusRing
        self.allowsHover = allowsHover
        self.allowsActivation = allowsActivation
        self.isEnabled = isEnabled
    }
}

