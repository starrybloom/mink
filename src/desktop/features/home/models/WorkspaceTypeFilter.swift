import Foundation

/// Type filters offered by the Home project type selector popover.
public enum WorkspaceTypeFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case solutions
    case projects

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all:
            return "All Types"
        case .solutions:
            return "Solutions (.sln)"
        case .projects:
            return "Projects (.csproj)"
        }
    }

    public func includes(_ kind: RecentWorkspace.Kind) -> Bool {
        switch self {
        case .all:
            return true
        case .solutions:
            return kind == .solution
        case .projects:
            return kind == .project
        }
    }
}
