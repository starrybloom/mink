import Foundation

/// Callback contract implemented by the app side for `WorkspaceTools.start`.
/// Events may arrive on any thread; the controller hops to the main actor.
public protocol WorkspaceToolEventListener: AnyObject, Sendable {
    func onToolEvent(id: UInt64, kind: String, message: String)
}

/// Thread-safe listener adapter that can be detached during workspace teardown.
public final class WorkspaceToolListenerBridge: WorkspaceToolEventListener, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (UInt64, String, String) -> Void)?

    public init(handler: (@Sendable (UInt64, String, String) -> Void)? = nil) {
        self.handler = handler
    }

    public func setHandler(_ handler: (@Sendable (UInt64, String, String) -> Void)?) {
        lock.withLock { self.handler = handler }
    }

    public func detach() {
        lock.withLock { handler = nil }
    }

    public func onToolEvent(id: UInt64, kind: String, message: String) {
        let handler = lock.withLock { self.handler }
        handler?(id, kind, message)
    }
}

/// One trust-scoped workspace tool instance, mirroring the `mink_runtime`
/// UniFFI `WorkspaceTools` contract without requiring bindings at the UI layer.
public protocol WorkspaceToolsInstance: AnyObject, Sendable {
    func isTrusted() -> Bool
    func grant() -> Bool
    func revoke() -> (interrupted: [String], persisted: Bool)
    func close()
    func cancel(id: UInt64)
    func start(action: String, listener: WorkspaceToolEventListener) -> UInt64
    func checkTool() -> WorkspaceToolStatusPayload
}

/// Creates a per-workspace `WorkspaceTools` instance rooted at the exact folder
/// and app support storage directory.
public protocol WorkspaceToolsProviding: Sendable {
    func makeWorkspaceTools(path: String, storageDir: String) -> any WorkspaceToolsInstance
    func makeBuildRunBackend(for instance: any WorkspaceToolsInstance) -> (any BuildRunBackend)?
    func makeNuGetBackend(for instance: any WorkspaceToolsInstance) -> (any NuGetBackend)?
    func makeTestExplorerBackend(for instance: any WorkspaceToolsInstance) -> (any TestExplorerBackend)?
    func makeDebugBackend(for instance: any WorkspaceToolsInstance) -> (any DebugBackend)?
}

public extension WorkspaceToolsProviding {
    func makeBuildRunBackend(for instance: any WorkspaceToolsInstance) -> (any BuildRunBackend)? {
        nil
    }

    func makeNuGetBackend(for instance: any WorkspaceToolsInstance) -> (any NuGetBackend)? {
        nil
    }

    func makeTestExplorerBackend(for instance: any WorkspaceToolsInstance) -> (any TestExplorerBackend)? {
        nil
    }

    func makeDebugBackend(for instance: any WorkspaceToolsInstance) -> (any DebugBackend)? {
        nil
    }
}

public enum WorkspaceToolsEnvironment {
    /// App support directory passed to `WorkspaceTools(path:storageDir:)`.
    public static var defaultStorageDirectory: String {
        let environment = ProcessInfo.processInfo.environment
        if environment["MINK_TEST_DEFAULTS_SUITE"] != nil || isTestProcess(environment: environment) {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "mink-test-workspace-tools-\(ProcessInfo.processInfo.processIdentifier)",
                    isDirectory: true
                )
                .path
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Mink", isDirectory: true)
            .path
    }

    private static func isTestProcess(environment: [String: String]) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["SWIFT_TESTING_RUNNER"] != nil {
            return true
        }
        let processName = ProcessInfo.processInfo.processName.lowercased()
        let executable = (ProcessInfo.processInfo.arguments.first ?? "").lowercased()
        let bundlePath = Bundle.main.bundlePath.lowercased()
        let markers = ["testing-helper", "xctest", "packagetests"]
        return markers.contains { marker in
            processName.contains(marker)
                || executable.contains(marker)
                || bundlePath.contains(marker)
        } || bundlePath.hasSuffix("/swift/pm")
    }
}
