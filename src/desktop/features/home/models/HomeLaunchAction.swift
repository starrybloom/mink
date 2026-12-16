import Foundation

/// Launch actions in the Home sidebar. Each intent maps to a single callback.
public enum HomeLaunchAction: String, CaseIterable, Identifiable, Hashable, Sendable {
    case newProject
    case newFile
    case openProjectOrSolution
    case openFile
    case openFolder
    case cloneRepository
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .newProject:
            return "New Project…"
        case .newFile:
            return "New File"
        case .openProjectOrSolution:
            return "Open Project or Solution…"
        case .openFile:
            return "Open File…"
        case .openFolder:
            return "Open Folder…"
        case .cloneRepository:
            return "Clone Repository…"
        case .settings:
            return "Settings…"
        }
    }

    public var shortcut: String? {
        switch self {
        case .newProject:
            return "⌘N"
        case .openProjectOrSolution:
            return "⌘O"
        case .openFolder:
            return "⇧⌘O"
        case .newFile, .openFile, .cloneRepository, .settings:
            return nil
        }
    }
}
