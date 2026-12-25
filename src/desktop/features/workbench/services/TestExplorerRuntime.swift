import Foundation
import MinkRuntime

/// Typed backend events delivered by the Test Explorer runtime bridge.
public enum TestExplorerBackendEvent: Sendable, Equatable {
    case discoveryUpdated(TestDiscoverySnapshot)
    case runUpdated(TestRunSnapshot)
    case caseUpdated(TestCaseResult)
}

/// Backend contract for Test Explorer discovery, execution, live outcomes,
/// rerun selection, and declaration resolution (#107–#115).
public protocol TestExplorerBackend: Sendable {
    func loadCached() -> TestDiscoverySnapshot
    func getDiscoverySnapshot() -> TestDiscoverySnapshot
    func getLatestResults() -> [TestCaseResult]
    func startDiscovery(request: TestDiscoveryRequest) -> TestDiscoveryStartResult
    func cancelDiscovery(discoveryID: UInt64)
    func startSingleRun(
        testID: String,
        configuration: BuildConfiguration,
        allowBroadenedParameterizedRun: Bool
    ) -> TestRunStartResult
    func startGroupRun(request: TestRunGroupRequest) -> TestRunStartResult
    func rerunFailed(request: TestRerunFailedRequest) -> TestRunStartResult
    func cancelRun(runID: UInt64)
    func getRunSnapshot(runID: UInt64) -> TestRunSnapshot?
    func resolveDeclaration(testID: String) -> TestDeclarationResolution
    func subscribe(_ handler: @escaping @Sendable (TestExplorerBackendEvent) -> Void) -> AnyObject
}

/// Live bridge from the shared `MinkRuntime.WorkspaceTools` handle and the
/// Rust event bus into the app-facing `TestExplorerBackend` contract.
public final class LiveTestExplorerBackend: TestExplorerBackend, @unchecked Sendable {
    private final class SubscriptionToken: @unchecked Sendable {
        let id: UInt64

        init(id: UInt64) {
            self.id = id
        }
    }

    private let tools: MinkRuntime.WorkspaceTools
    private let workspaceRoot: String
    private let eventService: EventService
    private let lock = NSLock()
    private var handlers: [UInt64: @Sendable (TestExplorerBackendEvent) -> Void] = [:]
    private var nextHandlerID: UInt64 = 1
    private var subscription: EventService.Subscription?

    public init(
        tools: MinkRuntime.WorkspaceTools,
        workspaceRoot: String,
        eventService: EventService = EventService()
    ) {
        self.tools = tools
        self.workspaceRoot = workspaceRoot
        self.eventService = eventService
        self.subscription = eventService.subscribe { [weak self] event in
            self?.receive(event)
        }
    }

    deinit {
        if let subscription {
            eventService.unsubscribe(subscription)
        }
    }

    // MARK: - Discovery

    public func loadCached() -> TestDiscoverySnapshot {
        Self.convert(snapshot: tools.testLoadCached())
    }

    public func getDiscoverySnapshot() -> TestDiscoverySnapshot {
        Self.convert(snapshot: tools.testGetDiscoverySnapshot())
    }

    public func getLatestResults() -> [TestCaseResult] {
        tools.testGetLatestResults().map(Self.convert(result:))
    }

    public func startDiscovery(request: TestDiscoveryRequest) -> TestDiscoveryStartResult {
        let raw = tools.testStartDiscovery(request: MinkRuntime.TestDiscoveryRequest(
            targets: request.targets.map { target in
                MinkRuntime.TestDiscoveryTarget(
                    targetId: target.targetID,
                    projectPath: target.projectPath,
                    projectName: target.projectName,
                    framework: target.framework
                )
            },
            configuration: Self.convert(configuration: request.configuration),
            isAutomatic: request.isAutomatic
        ))
        return Self.convert(discoveryStartResult: raw)
    }

    public func cancelDiscovery(discoveryID: UInt64) {
        tools.testCancelDiscovery(discoveryId: discoveryID)
    }

    // MARK: - Runs

    public func startSingleRun(
        testID: String,
        configuration: BuildConfiguration,
        allowBroadenedParameterizedRun: Bool
    ) -> TestRunStartResult {
        let raw = tools.testStartSingleRun(request: MinkRuntime.TestRunSingleRequest(
            testId: testID,
            configuration: Self.convert(configuration: configuration),
            allowBroadenedParameterizedRun: allowBroadenedParameterizedRun
        ))
        return Self.convert(runStartResult: raw)
    }

    public func startGroupRun(request: TestRunGroupRequest) -> TestRunStartResult {
        let raw = tools.testStartGroupRun(request: MinkRuntime.TestRunGroupRequest(
            kind: Self.convert(groupKind: request.kind),
            projectPath: request.projectPath,
            framework: request.framework,
            className: request.className,
            methodName: request.methodName,
            testIds: request.testIDs,
            configuration: Self.convert(configuration: request.configuration)
        ))
        return Self.convert(runStartResult: raw)
    }

    public func rerunFailed(request: TestRerunFailedRequest) -> TestRunStartResult {
        let raw = tools.testRerunFailed(request: MinkRuntime.TestRerunFailedRequest(
            projectPath: request.projectPath,
            framework: request.framework,
            className: request.className,
            visibleTestIds: request.visibleTestIDs,
            configuration: Self.convert(configuration: request.configuration)
        ))
        return Self.convert(runStartResult: raw)
    }

    public func cancelRun(runID: UInt64) {
        tools.testCancelRun(runId: runID)
    }

    public func getRunSnapshot(runID: UInt64) -> TestRunSnapshot? {
        tools.testGetRunSnapshot(runId: runID).map(Self.convert(snapshot:))
    }

    // MARK: - Source resolution

    public func resolveDeclaration(testID: String) -> TestDeclarationResolution {
        Self.convert(resolution: tools.testResolveDeclaration(testId: testID))
    }

    // MARK: - Events

    public func subscribe(
        _ handler: @escaping @Sendable (TestExplorerBackendEvent) -> Void
    ) -> AnyObject {
        lock.withLock {
            let id = nextHandlerID
            nextHandlerID += 1
            handlers[id] = handler
            return SubscriptionToken(id: id)
        }
    }

    /// Optional teardown hook used by workspace controllers when available.
    public func unsubscribe(_ token: AnyObject) {
        guard let token = token as? SubscriptionToken else { return }
        _ = lock.withLock { handlers.removeValue(forKey: token.id) }
    }

    private func receive(_ event: BackendEvent) {
        switch event {
        case let .testDiscoveryUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.discoveryUpdated(Self.convert(snapshot: payload)))
        case let .testRunUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.runUpdated(Self.convert(snapshot: payload)))
        case let .testCaseUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.caseUpdated(Self.convert(result: payload)))
        default:
            break
        }
    }

    private func deliver(_ event: TestExplorerBackendEvent) {
        let current = lock.withLock { Array(handlers.values) }
        for handler in current {
            handler(event)
        }
    }

    private func workspaceMatches(_ candidate: String) -> Bool {
        if candidate == workspaceRoot { return true }
        return DiagnosticTargetIdentity.canonicalPath(candidate)
            == DiagnosticTargetIdentity.canonicalPath(workspaceRoot)
    }

    // MARK: - Conversions

    private static func convert(configuration: BuildConfiguration) -> MinkRuntime.DotnetConfiguration {
        switch configuration {
        case .debug: return .debug
        case .release: return .release
        }
    }

    private static func convert(groupKind: TestRunGroupKind) -> MinkRuntime.TestRunGroupKind {
        switch groupKind {
        case .classGroup: return .classGroup
        case .projectGroup: return .projectGroup
        case .allTargets: return .allTargets
        case .explicitList: return .explicitList
        case .methodGroup: return .methodGroup
        }
    }

    private static func convert(groupKind: MinkRuntime.TestRunGroupKind) -> TestRunGroupKind {
        switch groupKind {
        case .classGroup: return .classGroup
        case .projectGroup: return .projectGroup
        case .allTargets: return .allTargets
        case .explicitList: return .explicitList
        case .methodGroup: return .methodGroup
        }
    }

    private static func convert(runner: MinkRuntime.TestRunnerKind) -> TestRunnerKind {
        switch runner {
        case .xUnit: return .xUnit
        case .nUnit: return .nUnit
        case .msTest: return .msTest
        case .unknown: return .unknown
        }
    }

    private static func convert(outcome: MinkRuntime.TestOutcomeKind) -> TestOutcomeKind {
        switch outcome {
        case .notRun: return .notRun
        case .queued: return .queued
        case .running: return .running
        case .passed: return .passed
        case .failed: return .failed
        case .skipped: return .skipped
        }
    }

    private static func convert(discoveryState: MinkRuntime.TestDiscoveryState) -> TestDiscoveryState {
        switch discoveryState {
        case .idle: return .idle
        case .discovering: return .discovering
        case .ready: return .ready
        case .noTests: return .noTests
        case .missingRuntime: return .missingRuntime
        case .failedStale: return .failedStale
        case .restrictedCached: return .restrictedCached
        case .cancelled: return .cancelled
        }
    }

    private static func convert(refreshState: MinkRuntime.TestTargetRefreshState) -> TestTargetRefreshState {
        switch refreshState {
        case .pending: return .pending
        case .refreshed: return .refreshed
        case .noTests: return .noTests
        case .notRefreshed: return .notRefreshed
        case .missingRuntime: return .missingRuntime
        case .failed: return .failed
        }
    }

    private static func convert(runState: MinkRuntime.TestRunState) -> TestRunState {
        switch runState {
        case .queued: return .queued
        case .running: return .running
        case .completed: return .completed
        case .failed: return .failed
        case .cancelled: return .cancelled
        }
    }

    private static func convert(identity: MinkRuntime.TestCaseIdentity) -> TestCaseIdentity {
        TestCaseIdentity(
            id: identity.id,
            projectPath: identity.projectPath,
            projectName: identity.projectName,
            framework: identity.framework,
            runner: convert(runner: identity.runner),
            fullyQualifiedName: identity.fullyQualifiedName,
            displayName: identity.displayName,
            isParameterized: identity.isParameterized,
            methodName: identity.methodName,
            className: identity.className,
            parameterGroupKey: identity.parameterGroupKey,
            sourceFile: identity.sourceFile,
            sourceLine: identity.sourceLine.map(Int.init)
        )
    }

    private static func convert(status: MinkRuntime.TestTargetStatus) -> TestTargetStatus {
        TestTargetStatus(
            projectPath: status.projectPath,
            projectName: status.projectName,
            framework: status.framework,
            state: convert(refreshState: status.state),
            testCount: Int(status.testCount),
            errorMessage: status.errorMessage
        )
    }

    private static func convert(frame: MinkRuntime.TestStackFrame) -> TestStackFrame {
        TestStackFrame(
            filePath: frame.filePath,
            fileName: frame.fileName,
            line: frame.line.map(Int.init),
            symbol: frame.symbol
        )
    }

    private static func convert(result: MinkRuntime.TestCaseResult) -> TestCaseResult {
        TestCaseResult(
            workspacePath: result.workspacePath,
            runID: result.runId,
            testID: result.testId,
            projectPath: result.projectPath,
            projectName: result.projectName,
            framework: result.framework,
            runner: convert(runner: result.runner),
            fullyQualifiedName: result.fullyQualifiedName,
            displayName: result.displayName,
            className: result.className,
            methodName: result.methodName,
            outcome: convert(outcome: result.outcome),
            durationMs: result.durationMs,
            errorMessage: result.errorMessage,
            expected: result.expected,
            actual: result.actual,
            stdout: result.stdout,
            stderr: result.stderr,
            skipReason: result.skipReason,
            stackFrames: result.stackFrames.map(convert(frame:)),
            timestampMs: result.timestampMs
        )
    }

    private static func convert(snapshot: MinkRuntime.TestDiscoverySnapshot) -> TestDiscoverySnapshot {
        TestDiscoverySnapshot(
            workspacePath: snapshot.workspacePath,
            discoveryID: snapshot.discoveryId,
            state: convert(discoveryState: snapshot.state),
            isStale: snapshot.isStale,
            isUnverifiedCache: snapshot.isUnverifiedCache,
            isAutomatic: snapshot.isAutomatic,
            completedTargets: Int(snapshot.completedTargets),
            totalTargets: Int(snapshot.totalTargets),
            executedCount: Int(snapshot.executedCount),
            currentProject: snapshot.currentProject,
            tests: snapshot.tests.map(convert(identity:)),
            lastSucceededTimestampMs: snapshot.lastSucceededTimestampMs,
            cachedTimestampMs: snapshot.cachedTimestampMs,
            errorMessage: snapshot.errorMessage,
            requiredRuntime: snapshot.requiredRuntime,
            detectedRuntime: snapshot.detectedRuntime,
            targetStatuses: snapshot.targetStatuses.map(convert(status:)),
            cachedResults: snapshot.cachedResults.map(convert(result:))
        )
    }

    private static func convert(discoveryStartResult: MinkRuntime.TestDiscoveryStartResult) -> TestDiscoveryStartResult {
        TestDiscoveryStartResult(
            started: discoveryStartResult.started,
            discoveryID: discoveryStartResult.discoveryId,
            snapshot: discoveryStartResult.snapshot.map(convert(snapshot:)),
            rejectionReason: discoveryStartResult.rejectionReason
        )
    }

    private static func convert(snapshot: MinkRuntime.TestRunSnapshot) -> TestRunSnapshot {
        TestRunSnapshot(
            workspacePath: snapshot.workspacePath,
            runID: snapshot.runId,
            state: convert(runState: snapshot.state),
            groupKind: convert(groupKind: snapshot.groupKind),
            scopeLabel: snapshot.scopeLabel,
            results: snapshot.results.map(convert(result:)),
            passedCount: Int(snapshot.passedCount),
            failedCount: Int(snapshot.failedCount),
            skippedCount: Int(snapshot.skippedCount),
            runningCount: Int(snapshot.runningCount),
            queuedCount: Int(snapshot.queuedCount),
            notRunCount: Int(snapshot.notRunCount),
            startedAtMs: snapshot.startedAtMs,
            finishedAtMs: snapshot.finishedAtMs,
            durationMs: snapshot.durationMs,
            message: snapshot.message
        )
    }

    private static func convert(ambiguity: MinkRuntime.TestRunAmbiguity) -> TestRunAmbiguity {
        TestRunAmbiguity(
            selectedTestID: ambiguity.selectedTestId,
            selectedDisplayName: ambiguity.selectedDisplayName,
            methodName: ambiguity.methodName,
            runner: convert(runner: ambiguity.runner),
            matchingTestIDs: ambiguity.matchingTestIds,
            matchingDisplayNames: ambiguity.matchingDisplayNames,
            explanation: ambiguity.explanation
        )
    }

    private static func convert(runStartResult: MinkRuntime.TestRunStartResult) -> TestRunStartResult {
        TestRunStartResult(
            started: runStartResult.started,
            runID: runStartResult.runId,
            snapshot: runStartResult.snapshot.map(convert(snapshot:)),
            rejectionReason: runStartResult.rejectionReason,
            ambiguity: runStartResult.ambiguity.map(convert(ambiguity:)),
            unavailableTestIDs: runStartResult.unavailableTestIds,
            unavailableDisplayNames: runStartResult.unavailableDisplayNames
        )
    }

    private static func convert(candidate: MinkRuntime.TestDeclarationCandidate) -> TestDeclarationCandidate {
        TestDeclarationCandidate(
            filePath: candidate.filePath,
            displayLocation: candidate.displayLocation,
            line: Int(candidate.line),
            column: Int(candidate.column),
            signature: candidate.signature,
            previewLines: candidate.previewLines
        )
    }

    private static func convert(resolution: MinkRuntime.TestDeclarationResolution) -> TestDeclarationResolution {
        let state: TestDeclarationResolutionState
        switch resolution.state {
        case .resolved: state = .resolved
        case .ambiguous: state = .ambiguous
        case .missing: state = .missing
        }
        return TestDeclarationResolution(
            testID: resolution.testId,
            state: state,
            candidates: resolution.candidates.map(convert(candidate:)),
            reason: resolution.reason
        )
    }
}
