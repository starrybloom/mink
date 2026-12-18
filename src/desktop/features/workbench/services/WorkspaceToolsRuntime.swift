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
}

private final class LiveWorkspaceToolsInstance: WorkspaceToolsInstance, @unchecked Sendable {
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
