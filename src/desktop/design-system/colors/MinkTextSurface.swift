import Foundation

/// Surfaces that carry text. Selected surfaces resolve to the dedicated
/// on-selected text tokens so every role keeps WCAG AA contrast.
public enum MinkTextSurface: String, CaseIterable, Sendable {
    case window
    case sidebar
    case editor
    case tabBar
    case console
    case homeSelectedRow
    case sidebarSelectedDocument

    public var background: MinkColorToken {
        switch self {
        case .window:
            return MinkPalette.homeWindowBackground
        case .sidebar:
            return MinkPalette.homeSidebarBackground
        case .editor:
            return MinkPalette.canvas
        case .tabBar:
            return MinkPalette.bar
        case .console:
            return MinkPalette.console
        case .homeSelectedRow:
            return MinkPalette.homeSelectedRow
        case .sidebarSelectedDocument:
            return MinkPalette.sidebarSelectedDocument
        }
    }

    public var isSelected: Bool {
        switch self {
        case .homeSelectedRow, .sidebarSelectedDocument:
            return true
        default:
            return false
        }
    }
}
