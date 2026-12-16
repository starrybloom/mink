import Foundation

/// Launch actions in the Home sidebar. Each intent maps to a single callback.
public enum HomeLaunchAction: String, CaseIterable, Identifiable, Hashable, Sendable {
    case openProjectOrSolution
    case openFolder
    case openFile
    case newFile
    case newProject
    case cloneRepository
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openProjectOrSolution:
            return "Open Solution or Project…"
        case .openFolder:
            return "Open Folder…"
        case .openFile:
            return "Open File…"
        case .newFile:
            return "New File"
        case .newProject:
            return "New Project…"
        case .cloneRepository:
            return "Clone Repository…"
        case .settings:
            return "Settings…"
        }
    }

    /// Compact Home keeps the #780 label for the primary open action while the
    /// standard 866x540 layout uses the shared Board 09 launch rail copy.
    public var compactTitle: String {
        if self == .openProjectOrSolution {
            return "Open Project or Solution…"
        }
        return title
    }

    public var shortcut: String? {
        switch self {
        case .openProjectOrSolution:
            return "⌘O"
        case .openFolder:
            return "⇧⌘O"
        case .newProject:
            return "⌘N"
        case .newFile, .openFile, .cloneRepository, .settings:
            return nil
        }
    }
}
