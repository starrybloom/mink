import Foundation
import MinkFeatures

/// Post-picker / launch revalidation result for a filesystem location
/// (`#799`, `#807`, `#811`).
public enum FileAccessStatus: Equatable, Hashable, Sendable {
    case accessible
    case missing
    case volumeOffline
    case permissionDenied

    public var isAccessible: Bool { self == .accessible }

    /// Distinct recovery title shown to the owner when revalidation fails.
    public func recoveryTitle(for url: URL) -> String {
        let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        switch self {
        case .accessible:
            return "Can’t open \(name)"
        case .missing:
            return "Can’t find \(name)"
        case .volumeOffline:
            return "\(name) is on an offline volume"
        case .permissionDenied:
            return "No permission to open \(name)"
        }
    }

    /// Distinct recovery message shown to the owner when revalidation fails.
    public func recoveryMessage(for url: URL) -> String {
        let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        switch self {
        case .accessible:
            return "\(name) is available."
        case .missing:
            return "“\(name)” may have moved or been renamed. Locate it again to continue."
        case .volumeOffline:
            return "The drive containing “\(name)” is offline. Reconnect it, then try again."
        case .permissionDenied:
            return "Mink doesn’t have permission to read “\(name)”. Check its permissions and try again."
        }
    }
}

/// Filesystem access checks used to revalidate picker selections and launch
/// requests. The default implementation uses `FileManager`; tests can inject
/// deterministic overrides.
public enum FileAccessChecker {
    public static func defaultStatus(for url: URL) -> FileAccessStatus {
        let fileManager = FileManager.default
        let expandedPath = (url.path as NSString).expandingTildeInPath
        let checkURL = URL(fileURLWithPath: expandedPath)
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: checkURL.path, isDirectory: &isDirectory) {
            return fileManager.isReadableFile(atPath: checkURL.path)
                ? .accessible
                : .permissionDenied
        }

        // Missing paths beneath an unmounted `/Volumes/<name>` are reported as
        // an offline volume rather than a generic missing item.
        let components = checkURL.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            let volumePath = "/Volumes/\(components[2])"
            var volumeIsDirectory: ObjCBool = false
            let volumeExists = fileManager.fileExists(
                atPath: volumePath,
                isDirectory: &volumeIsDirectory
            )
            if !volumeExists || !volumeIsDirectory.boolValue {
                return .volumeOffline
            }
        }

        // Walk existing ancestors: an unreadable ancestor means permission was
        // denied, otherwise the item itself is simply missing.
        var ancestor = checkURL.deletingLastPathComponent()
        while !ancestor.path.isEmpty, ancestor.path != "/" {
            var ancestorIsDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: ancestor.path, isDirectory: &ancestorIsDirectory) {
                return fileManager.isReadableFile(atPath: ancestor.path)
                    ? .missing
                    : .permissionDenied
            }
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { break }
            ancestor = parent
        }
        return .missing
    }
}

/// Recovery payload for a picker selection rejected after revalidation.
public struct FileAccessFailure: Equatable, Sendable {
    public let url: URL
    public let status: FileAccessStatus
    public let kind: WorkspacePickerKind
    public let workspaceID: RecentWorkspace.ID?

    public init(
        url: URL,
        status: FileAccessStatus,
        kind: WorkspacePickerKind,
        workspaceID: RecentWorkspace.ID? = nil
    ) {
        self.url = url
        self.status = status
        self.kind = kind
        self.workspaceID = workspaceID
    }

    public var title: String { status.recoveryTitle(for: url) }
    public var message: String { status.recoveryMessage(for: url) }
}

extension FileAccessStatus {
    var workspaceFailureReason: DesktopShellState.WorkspaceOpenFailure.FailureReason {
        switch self {
        case .accessible:
            return .missing
        case .missing:
            return .missing
        case .volumeOffline:
            return .volumeOffline
        case .permissionDenied:
            return .permissionDenied
        }
    }

    func workspaceAvailability(for url: URL) -> RecentWorkspace.Availability? {
        switch self {
        case .accessible:
            return .available
        case .missing:
            return .missing(reason: recoveryMessage(for: url))
        case .volumeOffline:
            return .volumeOffline(reason: recoveryMessage(for: url))
        case .permissionDenied:
            return .permissionDenied(reason: recoveryMessage(for: url))
        }
    }
}
