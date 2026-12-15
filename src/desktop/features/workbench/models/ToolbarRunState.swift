import Foundation

/// The run/debug status shown in the unified toolbar.
public enum ToolbarRunState: String, Sendable, Hashable, CaseIterable {
    case ready
    case running
    case paused

    public var statusTitle: String {
        switch self {
        case .ready:
            return "Ready"
        case .running:
            return "Running"
        case .paused:
            return "Paused"
        }
    }
}

/// The build configuration selected in the toolbar segmented control.
public enum BuildConfiguration: String, Sendable, Hashable, CaseIterable, Identifiable {
    case debug
    case release

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .debug:
            return "Debug"
        case .release:
            return "Release"
        }
    }
}
