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

/// Workspace activity is independent of whether the current target can run.
enum WorkspaceActivity: String, Sendable {
    case ready = "Ready", running = "Running", paused = "Paused"
    case building = "Building", restoring = "Restoring", analyzing = "Analyzing"
    case refactoring = "Refactoring", indexing = "Indexing", loading = "Loading"
    case restarting = "Restarting", failed = "Failed", local = "Local"
    case cancelling = "Cancelling", checking = "Checking"

    init(runState: ToolbarRunState) {
        switch runState {
        case .ready: self = .ready
        case .running: self = .running
        case .paused: self = .paused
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
