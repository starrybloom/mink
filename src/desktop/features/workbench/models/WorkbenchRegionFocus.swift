import Foundation

/// Keyboard focus regions traversed by the Workbench focus cycle.
public enum WorkbenchRegionFocus: String, Sendable, Hashable, CaseIterable {
    case toolbar
    case sidebar
    case editor
    case inspector
    case bottomPanel

    public var isVisibleWhenCollapsed: Bool {
        switch self {
        case .toolbar, .editor:
            return true
        case .sidebar, .inspector, .bottomPanel:
            return false
        }
    }
}
