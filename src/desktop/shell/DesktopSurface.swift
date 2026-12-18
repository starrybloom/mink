import Foundation
import MinkFeatures

/// The top-level surface hosted by the desktop shell window.
public enum DesktopSurface: String, CaseIterable, Hashable, Sendable {
    case home
    case workbench
}

/// The initial launch intent parsed from process arguments.
public enum LaunchRequest: Equatable, Hashable, Sendable {
    case empty
    case standaloneFile(path: String)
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
            if isExistingStandaloneFile(atPath: workspacePath) {
                return .standaloneFile(path: workspacePath)
            }
            return .workspace(path: workspacePath)
        }
        return .empty
    }

    /// A positional argument opens directly as a standalone document only when
    /// it names an existing non-directory file that is not a solution/project.
    /// Solution/project paths, directories, and unknown or missing paths remain
    /// workspace launch requests.
    private static func isExistingStandaloneFile(atPath path: String) -> Bool {
        let expandedPath = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }
        let fileExtension = (expandedPath as NSString).pathExtension.lowercased()
        return RecentWorkspace.Kind(fileExtension: fileExtension) == nil
    }
}
