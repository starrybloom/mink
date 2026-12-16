import CoreGraphics
import SwiftUI

/// Visual description of a control in a given interaction state.
public struct MinkControlAppearance: Hashable, Sendable {
    public let fill: MinkColorToken?
    public let border: MinkColorToken?
    public let controlSurfaceFill: MinkColorToken
    public let controlBorder: MinkColorToken
    public let focusRingColor: MinkColorToken?
    public let textColor: MinkColorToken
    public let fillOpacity: Double
    public let contentOpacity: Double
    public let showsFocusRing: Bool
    public let allowsHover: Bool
    public let allowsActivation: Bool
    public let isEnabled: Bool

    public init(
        fill: MinkColorToken?,
        border: MinkColorToken?,
        controlSurfaceFill: MinkColorToken = MinkPalette.controlFace,
        controlBorder: MinkColorToken = MinkPalette.controlBorder,
        focusRingColor: MinkColorToken? = nil,
        textColor: MinkColorToken = MinkPalette.ink,
        fillOpacity: Double,
        contentOpacity: Double,
        showsFocusRing: Bool,
        allowsHover: Bool,
        allowsActivation: Bool,
        isEnabled: Bool
    ) {
        self.fill = fill
        self.border = border
        self.controlSurfaceFill = controlSurfaceFill
        self.controlBorder = controlBorder
        self.focusRingColor = focusRingColor
        self.textColor = textColor
        self.fillOpacity = fillOpacity
        self.contentOpacity = contentOpacity
        self.showsFocusRing = showsFocusRing
        self.allowsHover = allowsHover
        self.allowsActivation = allowsActivation
        self.isEnabled = isEnabled
    }
}

