import MinkDesignSystem
import Foundation

/// Tabs rendered on the left navigator rail and right inspector rail.
public enum ToolRailTab: String, Sendable, Hashable, CaseIterable, Identifiable {
    // Left rail
    case explorer
    case git
    case pullRequests
    case nuGetManager
    case debug
    // Right rail
    case properties
    case outline
    case syntaxTree
    case bookmarks
    case tests
    case extensions

    public var id: String { rawValue }

    public static let leftTabs: [ToolRailTab] = [
        .explorer,
        .git,
        .pullRequests,
        .nuGetManager,
        .debug,
    ]

    public static let rightTabs: [ToolRailTab] = [
        .properties,
        .outline,
        .syntaxTree,
        .bookmarks,
        .tests,
        .extensions,
    ]

    public var isLeftRail: Bool {
        Self.leftTabs.contains(self)
    }

    public var title: String {
        switch self {
        case .explorer:
            return "Explorer"
        case .git:
            return "Git"
        case .pullRequests:
            return "Pull Requests"
        case .nuGetManager:
            return "NuGet Manager"
        case .debug:
            return "Debug"
        case .properties:
            return "Properties"
        case .outline:
            return "Outline"
        case .syntaxTree:
            return "Syntax Tree Visualizer"
        case .bookmarks:
            return "Bookmarks"
        case .tests:
            return "Tests"
        case .extensions:
            return "Extensions"
        }
    }

    public var icon: MinkIconName {
        switch self {
        case .explorer:
            return .files
        case .git:
            return .gitBranch
        case .pullRequests:
            return .gitPullRequest
        case .nuGetManager:
            return .package
        case .debug:
            return .bugReport
        case .properties:
            return .tune
        case .outline:
            return .formatListBulleted
        case .syntaxTree:
            return .network
        case .bookmarks:
            return .bookmark
        case .tests:
            return .science
        case .extensions:
            return .extensionIcon
        }
    }

    /// Icons with Pencil's rotation baked into their exported SVG coordinates.
    public var usesBakedSVGRotation: Bool {
        switch self {
        case .explorer, .pullRequests, .nuGetManager, .debug,
             .properties, .outline, .syntaxTree, .bookmarks, .tests, .extensions:
            return true
        case .git:
            return false
        }
    }
}
