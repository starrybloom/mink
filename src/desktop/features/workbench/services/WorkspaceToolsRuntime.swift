import Foundation
import MinkRuntime

/// Bridges the Swift workspace-tools controller to the generated `mink_runtime`
/// UniFFI `WorkspaceTools` / `ToolListener` / `ToolStatus` contract.
public enum WorkspaceToolsRuntime {
    public static var defaultProvider: (any WorkspaceToolsProviding)? {
        LiveWorkspaceToolsProvider()
    }
}

public struct LiveWorkspaceToolsProvider: WorkspaceToolsProviding {
    public init() {}

    public func makeWorkspaceTools(
        path: String,
        storageDir: String
    ) -> any WorkspaceToolsInstance {
        LiveWorkspaceToolsInstance(path: path, storageDir: storageDir)
    }

    public func makeBuildRunBackend(
        for instance: any WorkspaceToolsInstance
    ) -> (any BuildRunBackend)? {
        guard let live = instance as? LiveWorkspaceToolsInstance else { return nil }
        return LiveBuildRunBackend(
            tools: live.sharedTools(),
            workspaceRoot: live.workspaceRoot
        )
    }

    public func makeNuGetBackend(
        for instance: any WorkspaceToolsInstance
    ) -> (any NuGetBackend)? {
        guard let live = instance as? LiveWorkspaceToolsInstance else { return nil }
        return LiveNuGetBackend(
            tools: live.sharedTools(),
            workspaceRoot: live.workspaceRoot
        )
    }

    public func makeTestExplorerBackend(
        for instance: any WorkspaceToolsInstance
    ) -> (any TestExplorerBackend)? {
        guard let live = instance as? LiveWorkspaceToolsInstance else { return nil }
        return LiveTestExplorerBackend(
            tools: live.sharedTools(),
            workspaceRoot: live.workspaceRoot
        )
    }

    public func makeDebugBackend(
        for instance: any WorkspaceToolsInstance
    ) -> (any DebugBackend)? {
        guard let live = instance as? LiveWorkspaceToolsInstance else { return nil }
        return LiveDebugBackend(
            tools: live.sharedTools(),
            workspaceRoot: live.workspaceRoot
        )
    }
}

final class LiveWorkspaceToolsInstance: WorkspaceToolsInstance, @unchecked Sendable {
    private let path: String
    private let storageDir: String
    private let lock = NSLock()
    private var runtime: MinkRuntime.WorkspaceTools?

    init(path: String, storageDir: String) {
        self.path = path
        self.storageDir = storageDir
    }

    // The Rust constructor resolves the folder and reads trust from disk.
    private var tools: MinkRuntime.WorkspaceTools {
        lock.withLock {
            if let runtime { return runtime }
            let created = MinkRuntime.WorkspaceTools(path: path, storageDir: storageDir)
            runtime = created
            return created
        }
    }

    func sharedTools() -> MinkRuntime.WorkspaceTools {
        tools
    }

    var workspaceRoot: String {
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
            return url.deletingLastPathComponent()
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
        }
        return url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func isTrusted() -> Bool {
        tools.isTrusted()
    }

    func grant() -> Bool {
        tools.grant()
    }

    func revoke() -> (interrupted: [String], persisted: Bool) {
        let result = tools.revoke()
        return (result.interrupted, result.persisted)
    }

    func close() {
        tools.close()
    }

    func cancel(id: UInt64) {
        tools.cancel(id: id)
    }

    func start(action: String, listener: WorkspaceToolEventListener) -> UInt64 {
        tools.start(action: action, listener: LiveToolListener(inner: listener))
    }

    func checkTool() -> WorkspaceToolStatusPayload {
        let status = tools.checkTool()
        return WorkspaceToolStatusPayload(state: status.state, message: status.message)
    }

}

private final class LiveToolListener: MinkRuntime.ToolListener {
    private let inner: WorkspaceToolEventListener

    init(inner: WorkspaceToolEventListener) {
        self.inner = inner
    }

    func onToolEvent(id: UInt64, kind: String, message: String) {
        inner.onToolEvent(id: id, kind: kind, message: message)
    }
}
