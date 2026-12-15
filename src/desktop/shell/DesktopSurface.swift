import Foundation

/// The top-level surface hosted by the desktop shell window.
public enum DesktopSurface: String, CaseIterable, Hashable, Sendable {
    case home
    case workbench
}

/// The initial launch intent parsed from process arguments.
public enum LaunchRequest: Equatable, Hashable, Sendable {
    case empty
    case workspace(path: String)
    case demoHarbor

    /// Parses command-line arguments (including the executable path at index 0).
    /// Unknown flags (including Finder/AppKit process serial numbers) are ignored.
    public static func parse(arguments: [String]) -> LaunchRequest {
        let arguments = arguments.dropFirst()
        var workspacePath: String?

        for argument in arguments {
            guard !argument.isEmpty else { continue }
            if argument == "--demo-harbor" {
                return .demoHarbor
            }
            if argument.hasPrefix("-") {
                continue
            }
            if workspacePath == nil {
                workspacePath = argument
            }
        }

        if let workspacePath {
            return .workspace(path: workspacePath)
        }
        return .empty
    }
}
