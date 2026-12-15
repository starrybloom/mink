import Foundation

/// The two navigator modes shown in the Workbench sidebar.
public enum WorkspaceExplorerMode: String, CaseIterable, Sendable, Hashable, Identifiable {
    case solutionView
    case fileView

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .solutionView:
            return "Solution View"
        case .fileView:
            return "File View"
        }
    }

    public var headerTitle: String {
        switch self {
        case .solutionView:
            return "Solution Explorer"
        case .fileView:
            return "File Explorer"
        }
    }
}
