import CoreGraphics
import SwiftUI

/// Shared interaction states for Mink controls and rows.
public enum MinkInteractionState: String, CaseIterable, Sendable, Hashable {
    case ordinary
    case hovered
    case pressed
    case selected
    case selectedUnfocused
    case focused
    case selectedAndFocused
    case inactiveWindow
    case disabled

    public var isEnabled: Bool {
        self != .disabled
    }

    public var isSelected: Bool {
        switch self {
        case .selected, .selectedUnfocused, .selectedAndFocused:
            return true
        default:
            return false
        }
    }

    public var isFocused: Bool {
        switch self {
        case .focused, .selectedAndFocused:
            return true
        default:
            return false
        }
    }

    public var isHovered: Bool {
        switch self {
        case .hovered, .pressed:
            return true
        default:
            return false
        }
    }

    public var isPressed: Bool {
        self == .pressed
    }

    public var isInactiveWindow: Bool {
        self == .inactiveWindow
    }

    public var showsFocusRing: Bool {
        isFocused && isEnabled
    }

    public var allowsHover: Bool {
        switch self {
        case .disabled, .inactiveWindow:
            return false
        default:
            return true
        }
    }

    public var allowsActivation: Bool {
        self != .disabled
    }

    public var appearance: MinkControlAppearance {
        switch self {
        case .ordinary:
            return MinkControlAppearance(
                fill: nil,
                border: nil,
                controlSurfaceFill: MinkPalette.controlFace,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: nil,
                textColor: MinkPalette.ink,
                fillOpacity: 1,
                contentOpacity: 1,
                showsFocusRing: false,
                allowsHover: true,
                allowsActivation: true,
                isEnabled: true
            )
        case .hovered:
            return MinkControlAppearance(
                fill: MinkPalette.hoverHighlightFill,
                border: nil,
                controlSurfaceFill: MinkPalette.controlHoverFill,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: nil,
                textColor: MinkPalette.ink,
                fillOpacity: 1,
                contentOpacity: 1,
                showsFocusRing: false,
                allowsHover: true,
                allowsActivation: true,
                isEnabled: true
            )
        case .pressed:
            return MinkControlAppearance(
                fill: MinkPalette.hoverHighlightFill,
                border: nil,
                controlSurfaceFill: MinkPalette.controlPressedFill,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: nil,
                textColor: MinkPalette.ink,
                fillOpacity: 1,
                contentOpacity: 0.82,
                showsFocusRing: false,
                allowsHover: true,
                allowsActivation: true,
                isEnabled: true
            )
        case .selected:
            return MinkControlAppearance(
                fill: MinkPalette.selection,
                border: nil,
                controlSurfaceFill: MinkPalette.selection,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: nil,
                textColor: MinkPalette.ink,
                fillOpacity: 1,
                contentOpacity: 1,
                showsFocusRing: false,
                allowsHover: true,
                allowsActivation: true,
                isEnabled: true
            )
        case .selectedUnfocused:
            return MinkControlAppearance(
                fill: MinkPalette.selection,
                border: nil,
                controlSurfaceFill: MinkPalette.controlInactiveFill,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: nil,
                textColor: MinkPalette.sub,
                fillOpacity: 0.65,
                contentOpacity: 1,
                showsFocusRing: false,
                allowsHover: true,
                allowsActivation: true,
                isEnabled: true
            )
        case .focused:
            return MinkControlAppearance(
                fill: nil,
                border: MinkPalette.focusRing,
                controlSurfaceFill: MinkPalette.controlFace,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: MinkPalette.controlFocusRing,
                textColor: MinkPalette.ink,
                fillOpacity: 1,
                contentOpacity: 1,
                showsFocusRing: true,
                allowsHover: true,
                allowsActivation: true,
                isEnabled: true
            )
        case .selectedAndFocused:
            return MinkControlAppearance(
                fill: MinkPalette.selection,
                border: MinkPalette.focusRing,
                controlSurfaceFill: MinkPalette.selection,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: MinkPalette.controlFocusRing,
                textColor: MinkPalette.ink,
                fillOpacity: 1,
                contentOpacity: 1,
                showsFocusRing: true,
                allowsHover: true,
                allowsActivation: true,
                isEnabled: true
            )
        case .inactiveWindow:
            return MinkControlAppearance(
                fill: nil,
                border: nil,
                controlSurfaceFill: MinkPalette.controlInactiveFill,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: nil,
                textColor: MinkPalette.sub,
                fillOpacity: 1,
                contentOpacity: 0.72,
                showsFocusRing: false,
                allowsHover: false,
                allowsActivation: true,
                isEnabled: true
            )
        case .disabled:
            return MinkControlAppearance(
                fill: nil,
                border: nil,
                controlSurfaceFill: MinkPalette.rail,
                controlBorder: MinkPalette.controlBorder,
                focusRingColor: nil,
                textColor: MinkPalette.ink,
                fillOpacity: 1,
                contentOpacity: 0.46,
                showsFocusRing: false,
                allowsHover: false,
                allowsActivation: false,
                isEnabled: false
            )
        }
    }
}
