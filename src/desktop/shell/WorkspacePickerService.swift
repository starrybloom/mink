import AppKit
import Foundation
import MinkFeatures
import UniformTypeIdentifiers

/// The kind of location requested from the native open panel.
public enum WorkspacePickerKind: Equatable, Hashable, Sendable {
    case projectOrSolution
    case folder
    case file
    case locate(expectedKind: RecentWorkspace.Kind)
}

/// Pure validation for workspace picker selections.
public enum WorkspacePickerValidator {
    public static let solutionExtensions: Set<String> = ["sln", "slnx"]
    public static let projectExtensions: Set<String> = ["csproj", "fsproj", "vbproj"]
    public static let projectOrSolutionExtensions: Set<String> =
        solutionExtensions.union(projectExtensions)

    public static func isAllowed(url: URL, for kind: WorkspacePickerKind) -> Bool {
        switch kind {
        case .projectOrSolution:
            return isProjectOrSolutionFile(url)
        case .folder:
            return isDirectory(url)
        case .file:
            return !isDirectory(url)
        case let .locate(expectedKind):
            return isAllowed(url: url, for: expectedKind)
        }
    }

    public static func isAllowed(url: URL, for kind: RecentWorkspace.Kind) -> Bool {
        switch kind {
        case .solution:
            return !isDirectory(url) && solutionExtensions.contains(url.pathExtension.lowercased())
        case .project:
            return !isDirectory(url) && projectExtensions.contains(url.pathExtension.lowercased())
        case .folder:
            return isDirectory(url)
        }
    }

    public static func isDirectory(_ url: URL) -> Bool {
        if url.hasDirectoryPath {
            return true
        }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    /// Resolves the workspace kind represented by an arbitrary picked URL.
    public static func resolvedKind(for url: URL) -> RecentWorkspace.Kind? {
        if isDirectory(url) {
            return .folder
        }
        return RecentWorkspace.Kind(fileExtension: url.pathExtension)
    }

    private static func isProjectOrSolutionFile(_ url: URL) -> Bool {
        guard !isDirectory(url) else { return false }
        return projectOrSolutionExtensions.contains(url.pathExtension.lowercased())
    }
}

/// Abstraction over the window-owned native open panel so shell behavior can be
/// exercised without presenting UI.
public protocol WorkspacePickerService: Sendable {
    @MainActor func pickLocation(
        for kind: WorkspacePickerKind,
        hostWindow: NSWindow?
    ) async -> URL?
}

/// Native `NSOpenPanel` picker attached as a sheet to the host window when one
/// is available, falling back to a modal panel otherwise.
@MainActor
public final class LiveWorkspacePickerService: WorkspacePickerService {
    nonisolated public init() {}

    public func pickLocation(
        for kind: WorkspacePickerKind,
        hostWindow: NSWindow?
    ) async -> URL? {
        let panel = NSOpenPanel()
        configure(panel, for: kind)

        if let hostWindow, hostWindow.isVisible || hostWindow.styleMask.contains(.titled) {
            return await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: hostWindow) { response in
                    let url = response == .OK ? panel.url : nil
                    continuation.resume(returning: url)
                }
            }
        }

        let response = panel.runModal()
        return response == .OK ? panel.url : nil
    }

    public static func revealInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func configure(_ panel: NSOpenPanel, for kind: WorkspacePickerKind) {
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = true

        switch kind {
        case .projectOrSolution:
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = Self.contentTypes(for: [.solution, .project])
            panel.message = "Choose a project or solution"
            panel.prompt = "Open"
        case .folder:
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowedContentTypes = [.folder]
            panel.message = "Choose a folder to open"
            panel.prompt = "Open"
        case .file:
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.item]
            panel.message = "Choose a file to open"
            panel.prompt = "Open"
        case let .locate(expectedKind):
            switch expectedKind {
            case .solution, .project:
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowedContentTypes = Self.contentTypes(for: [expectedKind])
                panel.message = "Locate \(expectedKind.displayName.lowercased())"
            case .folder:
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowedContentTypes = [.folder]
                panel.message = "Locate folder"
            }
            panel.prompt = "Locate"
        }
    }

    private static func contentTypes(for kinds: [RecentWorkspace.Kind]) -> [UTType] {
        var types: [UTType] = []
        for kind in kinds {
            for fileExtension in kind.fileExtensions {
                let type = UTType(filenameExtension: fileExtension) ?? .data
                if !types.contains(type) {
                    types.append(type)
                }
            }
        }
        return types.isEmpty ? [.data] : types
    }
}
