import Foundation
import MinkFeatures

/// Shared, thread-safe trust state used by fake workspace tool instances so a
/// test can model one location being trusted while a sibling stays restricted.
final class FakeWorkspaceTrustStore: @unchecked Sendable {
    private let lock = NSLock()
    private var trustedPaths: Set<String>

    init(trustedPaths: Set<String> = []) {
        self.trustedPaths = trustedPaths
    }

    func isTrusted(_ path: String) -> Bool {
        lock.withLock { trustedPaths.contains(path) }
    }

    func setTrusted(_ path: String, _ trusted: Bool) {
        lock.withLock {
            if trusted {
                trustedPaths.insert(path)
            } else {
                trustedPaths.remove(path)
            }
        }
    }
}

/// Controllable in-memory implementation of `WorkspaceToolsInstance`.
final class FakeWorkspaceToolsInstance: WorkspaceToolsInstance, @unchecked Sendable {
    let path: String
    let storageDir: String

    private let lock = NSLock()
    private let trustStore: FakeWorkspaceTrustStore
    private var trustHandler: (@Sendable () -> Void)?
    func setTrustHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { trustHandler = handler }
    }
    private var grantResult: Bool = true
    private var revokeResult: [String] = []
    private var configuredStartId: UInt64?
    private var nextStartId: UInt64 = 1
    private var statusHandler: (@Sendable (Int) -> WorkspaceToolStatusPayload)?
    private var statusCallsInternal = 0

    private(set) var grantCalls = 0
    private(set) var revokeCalls = 0
    private(set) var closeCalls = 0
    private(set) var isTrustedCalls = 0
    private(set) var checkToolCalls = 0
    private(set) var checkToolOnMainThread: [Bool] = []
    private(set) var startCalls: [String] = []
    private(set) var startedActions: [String] = []
    private(set) var startOnMainThread: [Bool] = []
    private(set) var cancelledIds: [UInt64] = []
    private(set) var grantOnMainThread: [Bool] = []
    private(set) var revokeOnMainThread: [Bool] = []
    private(set) var closeOnMainThread: [Bool] = []
    private var listeners: [UInt64: WorkspaceToolEventListener] = [:]
    private var lastCheckStarted: DispatchSemaphore?

    init(
        path: String,
        storageDir: String,
        trusted: Bool = false,
        trustStore: FakeWorkspaceTrustStore? = nil,
        initialStatus: WorkspaceToolStatusPayload = .init(
            state: "available",
            message: ".NET SDK 10.0.402 is available."
        )
    ) {
        self.path = path
        self.storageDir = storageDir
        self.trustStore = trustStore ?? FakeWorkspaceTrustStore(trustedPaths: trusted ? [path] : [])
        self.statusHandler = { _ in initialStatus }
    }

    // MARK: Configuration helpers

    func setGrantResult(_ result: Bool) {
        lock.withLock { grantResult = result }
    }

    func setRevokeResult(_ names: [String]) {
        lock.withLock { revokeResult = names }
    }

    func setStartId(_ id: UInt64?) {
        lock.withLock { configuredStartId = id }
    }

    func setNextStartId(_ id: UInt64) {
        lock.withLock { nextStartId = id }
    }

    func setStatusHandler(_ handler: @escaping @Sendable (Int) -> WorkspaceToolStatusPayload) {
        lock.withLock { statusHandler = handler }
    }

    func setNextStatus(_ status: WorkspaceToolStatusPayload) {
        setStatusHandler { _ in status }
    }

    func setTrusted(_ value: Bool) {
        trustStore.setTrusted(path, value)
    }

    func signalOnCheckStart(_ semaphore: DispatchSemaphore?) {
        lock.withLock { lastCheckStarted = semaphore }
    }

    // MARK: Event helpers

    func emit(id: UInt64, kind: String, message: String) {
        let listener = lock.withLock { listeners[id] }
        listener?.onToolEvent(id: id, kind: kind, message: message)
    }

    var currentStatusCalls: Int {
        lock.withLock { statusCallsInternal }
    }

    // MARK: WorkspaceToolsInstance

    func isTrusted() -> Bool {
        lock.withLock { trustHandler }?()
        return lock.withLock {
            isTrustedCalls += 1
            return trustStore.isTrusted(path)
        }
    }

    func grant() -> Bool {
        let grantedValue = lock.withLock {
            grantCalls += 1
            let onMain = Thread.isMainThread
            grantOnMainThread.append(onMain)
            return grantResult
        }
        if grantedValue {
            trustStore.setTrusted(path, true)
        }
        return grantedValue
    }

    func revoke() -> (interrupted: [String], persisted: Bool) {
        let names = lock.withLock {
            revokeCalls += 1
            let onMain = Thread.isMainThread
            revokeOnMainThread.append(onMain)
            return revokeResult
        }
        trustStore.setTrusted(path, false)
        return (names, true)
    }

    func close() {
        lock.withLock {
            closeCalls += 1
            closeOnMainThread.append(Thread.isMainThread)
            listeners.removeAll()
        }
    }

    func cancel(id: UInt64) {
        lock.withLock {
            cancelledIds.append(id)
        }
    }

    func start(action: String, listener: WorkspaceToolEventListener) -> UInt64 {
        let id = lock.withLock {
            startCalls.append(action)
            startOnMainThread.append(Thread.isMainThread)
            let id: UInt64
            if let configuredStartId {
                id = configuredStartId
            } else {
                id = nextStartId
                nextStartId += 1
            }
            if id != 0 {
                listeners[id] = listener
                startedActions.append(action)
            }
            return id
        }
        return id
    }

    func checkTool() -> WorkspaceToolStatusPayload {
        let (handler, callIndex, semaphore) = lock.withLock {
            statusCallsInternal += 1
            checkToolCalls += 1
            checkToolOnMainThread.append(Thread.isMainThread)
            let index = statusCallsInternal
            return (statusHandler, index, lastCheckStarted)
        }
        semaphore?.signal()
        return handler?(callIndex) ?? WorkspaceToolStatusPayload(
            state: "available",
            message: ".NET SDK is available."
        )
    }
}

/// Provider that records construction arguments and returns one fake instance
/// per workspace path.
final class FakeWorkspaceToolsProvider: WorkspaceToolsProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var instancesByPath: [String: FakeWorkspaceToolsInstance] = [:]
    private let trustStore: FakeWorkspaceTrustStore
    private let configuredInstances: [String: FakeWorkspaceToolsInstance]
    private(set) var makeCalls: [(path: String, storageDir: String)] = []

    init(
        trustStore: FakeWorkspaceTrustStore = FakeWorkspaceTrustStore(),
        instances: [String: FakeWorkspaceToolsInstance] = [:]
    ) {
        self.trustStore = trustStore
        self.configuredInstances = instances
    }

    func makeWorkspaceTools(path: String, storageDir: String) -> any WorkspaceToolsInstance {
        lock.withLock {
            makeCalls.append((path: path, storageDir: storageDir))
            if let existing = configuredInstances[path] {
                return existing
            }
            if let existing = instancesByPath[path] {
                return existing
            }
            let instance = FakeWorkspaceToolsInstance(
                path: path,
                storageDir: storageDir,
                trustStore: trustStore
            )
            instancesByPath[path] = instance
            return instance
        }
    }

    func instance(for path: String) -> FakeWorkspaceToolsInstance? {
        lock.withLock {
            configuredInstances[path] ?? instancesByPath[path]
        }
    }

    func registeredInstances() -> [FakeWorkspaceToolsInstance] {
        lock.withLock {
            Array(instancesByPath.values) + Array(configuredInstances.values)
        }
    }

    var makeCallPaths: [String] {
        lock.withLock { makeCalls.map(\.path) }
    }

    var makeCallStorageDirs: [String] {
        lock.withLock { makeCalls.map(\.storageDir) }
    }
}

extension WorkspaceToolStatusPayload {
    static let available = WorkspaceToolStatusPayload(
        state: "available",
        message: ".NET SDK 10.0.402 is available."
    )
    static let missing = WorkspaceToolStatusPayload(
        state: "missing",
        message: "dotnet was not found on PATH. Install the .NET SDK from https://dotnet.microsoft.com/download, then retry."
    )
    static let incompatible = WorkspaceToolStatusPayload(
        state: "incompatible",
        message: "Install .NET SDK 10.0.402 or update global.json, then retry."
    )
    static let failed = WorkspaceToolStatusPayload(
        state: "failed",
        message: ".NET SDK failed to report its version. Verify your .NET installation, then retry."
    )
    static let blocked = WorkspaceToolStatusPayload(
        state: "blocked",
        message: "Workspace policy blocks running .NET SDK here. Review workspace policy, then retry."
    )
}

/// The least any wait for an expected result lasts. In a full parallel run the
/// main actor is busy for long stretches, so a few seconds of wall-clock time
/// say nothing about the code under test (#1039). A met condition returns at once.
let loadedRunTimeout: Duration = .seconds(180)

/// Polls the main actor until a condition holds.
@MainActor
func waitForWorkspaceToolsCondition(
    timeout: Duration = .seconds(15),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + max(timeout, loadedRunTimeout)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return condition()
}
