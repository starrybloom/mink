import Foundation
@testable import MinkFeatures
import Testing

// MARK: - Shared fakes & fixtures

final class FakeTestExplorerBackend: TestExplorerBackend, @unchecked Sendable {
    private final class SubscriptionToken: @unchecked Sendable {
        let id: UInt64

        init(id: UInt64) {
            self.id = id
        }
    }

    struct SingleRunCall: Equatable {
        let testID: String
        let configuration: BuildConfiguration
        let allowBroadenedParameterizedRun: Bool
    }

    private let lock = NSLock()
    private var handlers: [UInt64: @Sendable (TestExplorerBackendEvent) -> Void] = [:]
    private var nextHandlerID: UInt64 = 1
    private var nextGeneratedID: UInt64 = 100

    private var cachedSnapshotStorage = TestDiscoverySnapshot()
    private var latestResultsStorage: [TestCaseResult] = []
    private var discoveryHandlerStorage: ((TestDiscoveryRequest) -> TestDiscoveryStartResult)?
    private var singleRunHandlerStorage: ((String, BuildConfiguration, Bool) -> TestRunStartResult)?
    private var groupRunHandlerStorage: ((TestRunGroupRequest) -> TestRunStartResult)?
    private var rerunHandlerStorage: ((TestRerunFailedRequest) -> TestRunStartResult)?
    private var resolutionHandlerStorage: ((String) -> TestDeclarationResolution)?
    private var cancelRunHandlerStorage: ((UInt64) -> Void)?

    private var loadCachedCallsStorage = 0
    private var getDiscoverySnapshotCallsStorage = 0
    private var getLatestResultsCallsStorage = 0
    private var discoveryRequestsStorage: [TestDiscoveryRequest] = []
    private var cancelledDiscoveryIDsStorage: [UInt64] = []
    private var singleRunCallsStorage: [SingleRunCall] = []
    private var groupRunRequestsStorage: [TestRunGroupRequest] = []
    private var rerunRequestsStorage: [TestRerunFailedRequest] = []
    private var cancelledRunIDsStorage: [UInt64] = []
    private var resolutionTestIDsStorage: [String] = []

    // MARK: Configuration

    func setCachedSnapshot(_ snapshot: TestDiscoverySnapshot) {
        lock.withLock { cachedSnapshotStorage = snapshot }
    }

    func setLatestResults(_ results: [TestCaseResult]) {
        lock.withLock { latestResultsStorage = results }
    }

    func setDiscoveryHandler(
        _ handler: @escaping (TestDiscoveryRequest) -> TestDiscoveryStartResult
    ) {
        lock.withLock { discoveryHandlerStorage = handler }
    }

    func setSingleRunHandler(
        _ handler: @escaping (String, BuildConfiguration, Bool) -> TestRunStartResult
    ) {
        lock.withLock { singleRunHandlerStorage = handler }
    }

    func setGroupRunHandler(
        _ handler: @escaping (TestRunGroupRequest) -> TestRunStartResult
    ) {
        lock.withLock { groupRunHandlerStorage = handler }
    }

    func setRerunHandler(
        _ handler: @escaping (TestRerunFailedRequest) -> TestRunStartResult
    ) {
        lock.withLock { rerunHandlerStorage = handler }
    }

    func setResolutionHandler(
        _ handler: @escaping (String) -> TestDeclarationResolution
    ) {
        lock.withLock { resolutionHandlerStorage = handler }
    }

    func setCancelRunHandler(_ handler: @escaping (UInt64) -> Void) {
        lock.withLock { cancelRunHandlerStorage = handler }
    }

    // MARK: Recorded calls

    var loadCachedCalls: Int { lock.withLock { loadCachedCallsStorage } }
    var getDiscoverySnapshotCalls: Int { lock.withLock { getDiscoverySnapshotCallsStorage } }
    var getLatestResultsCalls: Int { lock.withLock { getLatestResultsCallsStorage } }
    var discoveryRequests: [TestDiscoveryRequest] { lock.withLock { discoveryRequestsStorage } }
    var cancelledDiscoveryIDs: [UInt64] { lock.withLock { cancelledDiscoveryIDsStorage } }
    var singleRunCalls: [SingleRunCall] { lock.withLock { singleRunCallsStorage } }
    var groupRunRequests: [TestRunGroupRequest] { lock.withLock { groupRunRequestsStorage } }
    var rerunRequests: [TestRerunFailedRequest] { lock.withLock { rerunRequestsStorage } }
    var cancelledRunIDs: [UInt64] { lock.withLock { cancelledRunIDsStorage } }
    var resolutionTestIDs: [String] { lock.withLock { resolutionTestIDsStorage } }

    var startedRunCount: Int {
        lock.withLock { singleRunCallsStorage.count + groupRunRequestsStorage.count + rerunRequestsStorage.count }
    }

    private func allocateID() -> UInt64 {
        lock.withLock {
            let id = nextGeneratedID
            nextGeneratedID += 1
            return id
        }
    }

    // MARK: TestExplorerBackend

    func loadCached() -> TestDiscoverySnapshot {
        lock.withLock {
            loadCachedCallsStorage += 1
            return cachedSnapshotStorage
        }
    }

    func getDiscoverySnapshot() -> TestDiscoverySnapshot {
        lock.withLock {
            getDiscoverySnapshotCallsStorage += 1
            return cachedSnapshotStorage
        }
    }

    func getLatestResults() -> [TestCaseResult] {
        lock.withLock {
            getLatestResultsCallsStorage += 1
            return latestResultsStorage
        }
    }

    func startDiscovery(request: TestDiscoveryRequest) -> TestDiscoveryStartResult {
        let handler: ((TestDiscoveryRequest) -> TestDiscoveryStartResult)?
        let generatedID: UInt64
        (handler, generatedID) = lock.withLock {
            discoveryRequestsStorage.append(request)
            let id = nextGeneratedID
            nextGeneratedID += 1
            return (discoveryHandlerStorage, id)
        }
        if let handler {
            return handler(request)
        }
        return TestDiscoveryStartResult(
            started: true,
            discoveryID: generatedID,
            snapshot: TestDiscoverySnapshot(
                discoveryID: generatedID,
                state: .discovering,
                isAutomatic: request.isAutomatic
            )
        )
    }

    func cancelDiscovery(discoveryID: UInt64) {
        lock.withLock { cancelledDiscoveryIDsStorage.append(discoveryID) }
    }

    func startSingleRun(
        testID: String,
        configuration: BuildConfiguration,
        allowBroadenedParameterizedRun: Bool
    ) -> TestRunStartResult {
        let handler: ((String, BuildConfiguration, Bool) -> TestRunStartResult)?
        let generatedID: UInt64
        (handler, generatedID) = lock.withLock {
            singleRunCallsStorage.append(SingleRunCall(
                testID: testID,
                configuration: configuration,
                allowBroadenedParameterizedRun: allowBroadenedParameterizedRun
            ))
            let id = nextGeneratedID
            nextGeneratedID += 1
            return (singleRunHandlerStorage, id)
        }
        if let handler {
            return handler(testID, configuration, allowBroadenedParameterizedRun)
        }
        return TestRunStartResult(started: true, runID: generatedID)
    }

    func startGroupRun(request: TestRunGroupRequest) -> TestRunStartResult {
        let handler: ((TestRunGroupRequest) -> TestRunStartResult)?
        let generatedID: UInt64
        (handler, generatedID) = lock.withLock {
            groupRunRequestsStorage.append(request)
            let id = nextGeneratedID
            nextGeneratedID += 1
            return (groupRunHandlerStorage, id)
        }
        if let handler {
            return handler(request)
        }
        return TestRunStartResult(started: true, runID: generatedID)
    }

    func rerunFailed(request: TestRerunFailedRequest) -> TestRunStartResult {
        let handler: ((TestRerunFailedRequest) -> TestRunStartResult)?
        let generatedID: UInt64
        (handler, generatedID) = lock.withLock {
            rerunRequestsStorage.append(request)
            let id = nextGeneratedID
            nextGeneratedID += 1
            return (rerunHandlerStorage, id)
        }
        if let handler {
            return handler(request)
        }
        return TestRunStartResult(started: true, runID: generatedID)
    }

    func cancelRun(runID: UInt64) {
        let handler: ((UInt64) -> Void)? = lock.withLock {
            cancelledRunIDsStorage.append(runID)
            return cancelRunHandlerStorage
        }
        handler?(runID)
    }

    func getRunSnapshot(runID: UInt64) -> TestRunSnapshot? {
        nil
    }

    func resolveDeclaration(testID: String) -> TestDeclarationResolution {
        let handler: ((String) -> TestDeclarationResolution)? = lock.withLock {
            resolutionTestIDsStorage.append(testID)
            return resolutionHandlerStorage
        }
        if let handler { return handler(testID) }
        return TestDeclarationResolution(testID: testID, state: .missing)
    }

    func subscribe(
        _ handler: @escaping @Sendable (TestExplorerBackendEvent) -> Void
    ) -> AnyObject {
        lock.withLock {
            let id = nextHandlerID
            nextHandlerID += 1
            handlers[id] = handler
            return SubscriptionToken(id: id)
        }
    }

    // MARK: Event emission

    func emit(_ event: TestExplorerBackendEvent) {
        let current = lock.withLock { Array(handlers.values) }
        for handler in current {
            handler(event)
        }
    }

    func emitDiscovery(_ snapshot: TestDiscoverySnapshot) {
        emit(.discoveryUpdated(snapshot))
    }

    func emitRun(_ snapshot: TestRunSnapshot) {
        emit(.runUpdated(snapshot))
    }

    func emitCase(_ result: TestCaseResult) {
        emit(.caseUpdated(result))
    }
}

func makeTestIdentity(
    id: String,
    projectPath: String = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
    projectName: String = "Harbor.Api.Tests",
    framework: String = "net9.0",
    runner: TestRunnerKind = .xUnit,
    className: String = "Harbor.Api.Tests.CheckoutTests",
    methodName: String,
    displayName: String? = nil,
    fullyQualifiedName: String? = nil,
    isParameterized: Bool = false,
    sourceFile: String? = nil,
    sourceLine: Int? = nil
) -> TestCaseIdentity {
    TestCaseIdentity(
        id: id,
        projectPath: projectPath,
        projectName: projectName,
        framework: framework,
        runner: runner,
        fullyQualifiedName: fullyQualifiedName ?? "\(className).\(methodName)",
        displayName: displayName ?? methodName,
        isParameterized: isParameterized,
        methodName: methodName,
        className: className,
        sourceFile: sourceFile,
        sourceLine: sourceLine
    )
}

func makeTestResult(
    _ identity: TestCaseIdentity,
    outcome: TestOutcomeKind,
    runID: UInt64 = 1,
    durationMs: UInt64? = nil,
    errorMessage: String? = nil,
    expected: String? = nil,
    actual: String? = nil,
    stdout: String? = nil,
    stderr: String? = nil,
    skipReason: String? = nil,
    stackFrames: [TestStackFrame] = [],
    timestampMs: UInt64 = 10
) -> TestCaseResult {
    TestCaseResult(
        workspacePath: "/ws",
        runID: runID,
        testID: identity.id,
        projectPath: identity.projectPath,
        projectName: identity.projectName,
        framework: identity.framework,
        runner: identity.runner,
        fullyQualifiedName: identity.fullyQualifiedName,
        displayName: identity.displayName,
        className: identity.className,
        methodName: identity.methodName,
        outcome: outcome,
        durationMs: durationMs,
        errorMessage: errorMessage,
        expected: expected,
        actual: actual,
        stdout: stdout,
        stderr: stderr,
        skipReason: skipReason,
        stackFrames: stackFrames,
        timestampMs: timestampMs
    )
}

func makeTestDiscoverySnapshot(
    workspacePath: String = "/ws",
    state: TestDiscoveryState = .ready,
    tests: [TestCaseIdentity] = [],
    results: [TestCaseResult] = [],
    isStale: Bool = false,
    isUnverifiedCache: Bool = false,
    isAutomatic: Bool = false,
    discoveryID: UInt64 = 1,
    errorMessage: String? = nil,
    requiredRuntime: String? = nil,
    detectedRuntime: String? = nil,
    targetStatuses: [TestTargetStatus] = [],
    cachedTimestampMs: UInt64? = nil,
    cachedResults: [TestCaseResult] = []
) -> TestDiscoverySnapshot {
    TestDiscoverySnapshot(
        workspacePath: workspacePath,
        discoveryID: discoveryID,
        state: state,
        isStale: isStale,
        isUnverifiedCache: isUnverifiedCache,
        isAutomatic: isAutomatic,
        completedTargets: tests.isEmpty ? 0 : 1,
        totalTargets: tests.isEmpty ? 0 : 1,
        executedCount: 0,
        currentProject: nil,
        tests: tests,
        lastSucceededTimestampMs: nil,
        cachedTimestampMs: cachedTimestampMs,
        errorMessage: errorMessage,
        requiredRuntime: requiredRuntime,
        detectedRuntime: detectedRuntime,
        targetStatuses: targetStatuses,
        cachedResults: cachedResults.isEmpty ? results : cachedResults
    )
}

func makeTestRunSnapshot(
    runID: UInt64,
    state: TestRunState,
    results: [TestCaseResult],
    groupKind: TestRunGroupKind = .explicitList,
    scopeLabel: String = "",
    message: String? = nil,
    startedAtMs: UInt64 = 100,
    finishedAtMs: UInt64? = nil,
    durationMs: UInt64 = 0
) -> TestRunSnapshot {
    func count(_ outcome: TestOutcomeKind) -> Int {
        results.filter { $0.outcome == outcome }.count
    }
    return TestRunSnapshot(
        workspacePath: "/ws",
        runID: runID,
        state: state,
        groupKind: groupKind,
        scopeLabel: scopeLabel,
        results: results,
        passedCount: count(.passed),
        failedCount: count(.failed),
        skippedCount: count(.skipped),
        runningCount: count(.running),
        queuedCount: count(.queued),
        notRunCount: count(.notRun),
        startedAtMs: startedAtMs,
        finishedAtMs: finishedAtMs,
        durationMs: durationMs,
        message: message
    )
}

func makeTestStartResult(
    runID: UInt64,
    scope: String = "",
    tests: [TestCaseIdentity],
    configuration: BuildConfiguration = .debug,
    groupKind: TestRunGroupKind = .explicitList
) -> TestRunStartResult {
    let results = tests.map {
        makeTestResult($0, outcome: .queued, runID: runID, timestampMs: 1)
    }
    return TestRunStartResult(
        started: true,
        runID: runID,
        snapshot: makeTestRunSnapshot(
            runID: runID,
            state: .running,
            results: results,
            groupKind: groupKind,
            scopeLabel: scope
        )
    )
}

@MainActor
private func boundTestExplorer(
    backend: FakeTestExplorerBackend,
    workspacePath: String = "/ws",
    isTrusted: Bool = false
) -> TestExplorerController {
    let controller = TestExplorerController()
    controller.bind(
        workspacePath: workspacePath,
        backend: backend,
        isWorkspaceTrusted: isTrusted
    )
    return controller
}

@MainActor
private func waitForBackendEvent(_ condition: @MainActor () -> Bool) async {
    await waitUntil(condition)
}

// MARK: - #107 Discovery

@Suite("Test Explorer discovery (#107, #109)")
@MainActor
struct TestExplorerDiscoveryTests {
    @Test("#107 discovers distinct multi-framework entries without duplicates on repeat discovery")
    func multiFrameworkDistinctAndRepeatable() async {
        let net8Test = makeTestIdentity(
            id: "net8|CheckoutTests.AcceptsValidPayment",
            framework: "net8.0",
            methodName: "AcceptsValidPayment",
            displayName: "AcceptsValidPayment"
        )
        let net9Test = makeTestIdentity(
            id: "net9|CheckoutTests.AcceptsValidPayment",
            framework: "net9.0",
            methodName: "AcceptsValidPayment",
            displayName: "AcceptsValidPayment"
        )
        let ready = makeTestDiscoverySnapshot(tests: [net8Test, net9Test])
        let backend = FakeTestExplorerBackend()
        backend.setDiscoveryHandler { request in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 7,
                snapshot: makeTestDiscoverySnapshot(
                    state: .ready,
                    tests: [net8Test, net9Test],
                    isAutomatic: request.isAutomatic
                )
            )
        }
        let controller = boundTestExplorer(backend: backend)
        controller.buildConfiguration = .release
        controller.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: "harbor-tests",
                name: "Harbor.Api.Tests",
                path: "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
                frameworks: ["net8.0", "net9.0"]
            ),
        ])

        controller.discoverTests()
        #expect(backend.discoveryRequests.count == 1)
        let request = backend.discoveryRequests[0]
        #expect(request.configuration == .release)
        #expect(request.isAutomatic == false)
        #expect(request.targets.count == 1)
        #expect(request.targets[0].projectPath == "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj")
        #expect(controller.discoverySnapshot.tests.map(\.id) == [net8Test.id, net9Test.id])
        #expect(controller.discoverySnapshot.state == .ready)

        let frameworkNodes = controller.tree.roots
            .flatMap(\.children)
            .filter { $0.kind == .framework }
        #expect(frameworkNodes.map(\.title) == ["net8.0", "net9.0"])
        #expect(controller.tree.summary.visibleCount == 2)
        #expect(Set(controller.tree.visibleTests.map(\.id)).count == 2)

        // Repeat discovery with the same result replaces the list; no duplicates.
        controller.discoverTests()
        #expect(backend.discoveryRequests.count == 2)
        #expect(controller.discoverySnapshot.tests.count == 2)
        #expect(controller.tree.summary.visibleCount == 2)
        #expect(controller.tree.summary.totalDiscoveredCount == 2)
        #expect(ready.tests.count == 2)
    }

    @Test("#107 surfaces NoTests, MissingRuntime and FailedStale distinctly while preserving stale tests")
    func discoveryStatesPreserveStaleTests() {
        let first = makeTestIdentity(id: "a", methodName: "First")
        let second = makeTestIdentity(id: "b", methodName: "Second")
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend, isTrusted: true)

        backend.setDiscoveryHandler { _ in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 1,
                snapshot: makeTestDiscoverySnapshot(state: .ready, tests: [first, second])
            )
        }
        controller.discoverTests()
        #expect(controller.discoverySnapshot.tests.count == 2)

        // NoTests clears the discovered list.
        backend.setDiscoveryHandler { _ in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 2,
                snapshot: makeTestDiscoverySnapshot(state: .noTests, tests: [])
            )
        }
        controller.discoverTests()
        #expect(controller.discoverySnapshot.state == .noTests)
        #expect(controller.discoverySnapshot.tests.isEmpty)
        #expect(controller.tree.isEmpty)

        // MissingRuntime preserves the previous tests as stale.
        backend.setDiscoveryHandler { _ in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 3,
                snapshot: makeTestDiscoverySnapshot(state: .ready, tests: [first, second])
            )
        }
        controller.discoverTests()
        backend.setDiscoveryHandler { _ in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 4,
                snapshot: makeTestDiscoverySnapshot(
                    state: .missingRuntime,
                    tests: [],
                    errorMessage: "Required runtime .NET 9 was not found.",
                    requiredRuntime: "net9.0"
                )
            )
        }
        controller.discoverTests()
        #expect(controller.discoverySnapshot.state == .missingRuntime)
        #expect(controller.discoverySnapshot.tests.map(\.id) == [first.id, second.id])
        #expect(controller.discoverySnapshot.isStale)
        #expect(controller.discoverySnapshot.requiredRuntime == "net9.0")
        #expect(controller.tree.summary.visibleCount == 2)

        // FailedStale also preserves previous results as stale.
        backend.setDiscoveryHandler { _ in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 5,
                snapshot: makeTestDiscoverySnapshot(
                    state: .failedStale,
                    tests: [],
                    errorMessage: "Test adapter failed."
                )
            )
        }
        controller.discoverTests()
        #expect(controller.discoverySnapshot.state == .failedStale)
        #expect(controller.discoverySnapshot.tests.map(\.id) == [first.id, second.id])
        #expect(controller.discoverySnapshot.isStale)
        #expect(controller.discoverySnapshot.errorMessage == "Test adapter failed.")
    }

    @Test("#109 enabled and trusted schedules one automatic discovery and executes zero tests")
    func automaticDiscoveryGatingAndDeduplication() {
        let test = makeTestIdentity(id: "t1", methodName: "AcceptsValidPayment")
        let backend = FakeTestExplorerBackend()
        backend.setDiscoveryHandler { request in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 9,
                snapshot: makeTestDiscoverySnapshot(
                    state: .discovering,
                    tests: [],
                    isAutomatic: request.isAutomatic
                )
            )
        }
        let controller = boundTestExplorer(backend: backend, isTrusted: true)
        let target = DotnetTargetDescriptor(
            id: "harbor",
            name: "Harbor.Api.Tests",
            path: "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
            frameworks: ["net9.0"]
        )

        // Disabled (default): zero discoveries.
        controller.notifyWorkspaceTargetsReady([target])
        #expect(backend.discoveryRequests.isEmpty)
        #expect(backend.startedRunCount == 0)

        // Enabled and trusted: multiple ready notifications schedule one discovery.
        controller.autoDiscoverEnabled = true
        controller.notifyWorkspaceTargetsReady([target])
        controller.notifyWorkspaceTargetsReady([target])
        controller.notifyWorkspaceTargetsReady([target])
        #expect(backend.discoveryRequests.count == 1)
        #expect(backend.discoveryRequests[0].isAutomatic == true)
        #expect(backend.startedRunCount == 0)
        #expect(controller.discoverySnapshot.state == .discovering)

        // Restricted workspaces never schedule automatic discovery.
        let restrictedBackend = FakeTestExplorerBackend()
        let restricted = boundTestExplorer(backend: restrictedBackend, isTrusted: false)
        restricted.autoDiscoverEnabled = true
        restricted.notifyWorkspaceTargetsReady([target])
        #expect(restrictedBackend.discoveryRequests.isEmpty)
        restricted.updateWorkspaceTrust(isTrusted: true)
        #expect(restrictedBackend.discoveryRequests.count == 1)
        #expect(restrictedBackend.discoveryRequests[0].isAutomatic == true)
        // Same target signature stays deduplicated.
        restricted.updateWorkspaceTrust(isTrusted: true)
        #expect(restrictedBackend.discoveryRequests.count == 1)
        restricted.notifyWorkspaceTargetsReady([target])
        #expect(restrictedBackend.discoveryRequests.count == 1)
        #expect(restrictedBackend.startedRunCount == 0)
        #expect(restrictedBackend.singleRunCalls.isEmpty)
        #expect(restrictedBackend.groupRunRequests.isEmpty)
        #expect(restrictedBackend.rerunRequests.isEmpty)
        #expect(test.methodName == "AcceptsValidPayment")
    }

    @Test("#109 reopened cache loads silently as unverified without launching discovery")
    func cacheLoadOnBindIsUnverifiedAndOffline() {
        let test = makeTestIdentity(id: "cached-1", methodName: "CachedTest")
        let cachedResult = makeTestResult(test, outcome: .failed, runID: 3, errorMessage: "old failure")
        let cached = makeTestDiscoverySnapshot(
            state: .restrictedCached,
            tests: [test],
            isUnverifiedCache: true,
            cachedTimestampMs: 1234,
            cachedResults: [cachedResult]
        )
        let backend = FakeTestExplorerBackend()
        backend.setCachedSnapshot(cached)
        backend.setLatestResults([cachedResult])

        let controller = boundTestExplorer(backend: backend, isTrusted: true)
        #expect(backend.loadCachedCalls == 1)
        #expect(backend.discoveryRequests.isEmpty)
        #expect(backend.startedRunCount == 0)
        #expect(controller.discoverySnapshot.isUnverifiedCache)
        #expect(controller.discoverySnapshot.cachedTimestampMs == 1234)
        #expect(controller.discoverySnapshot.tests.map(\.id) == [test.id])
        #expect(controller.latestResultsByTestID[test.id]?.outcome == .failed)
        #expect(controller.tree.summary.failedCount == 1)

        // Opt-in automatic discovery still runs once targets arrive because the
        // cache is unverified.
        backend.setDiscoveryHandler { _ in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 1,
                snapshot: makeTestDiscoverySnapshot(state: .discovering, tests: [test])
            )
        }
        controller.autoDiscoverEnabled = true
        controller.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: "harbor",
                name: "Harbor.Api.Tests",
                path: "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
                frameworks: ["net9.0"]
            ),
        ])
        #expect(backend.discoveryRequests.count == 1)
        #expect(backend.discoveryRequests[0].isAutomatic == true)
        #expect(controller.discoverySnapshot.state == .discovering)
    }
}

// MARK: - #108 Grouping, filtering, pagination

@Suite("Test Explorer grouping and filtering (#108)")
@MainActor
struct TestExplorerGroupingTests {
    @Test("#108 groups Project → Framework → Class → Theory Method and computes exact visible counts")
    func groupingHierarchyAndCounts() {
        let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let classFull = "Harbor.Api.Tests.CheckoutTests"
        let net8 = makeTestIdentity(
            id: "n8-pass",
            projectPath: project,
            framework: "net8.0",
            className: classFull,
            methodName: "AcceptsValidPayment",
            displayName: "AcceptsValidPayment"
        )
        let net9Pass = makeTestIdentity(
            id: "n9-pass",
            projectPath: project,
            framework: "net9.0",
            className: classFull,
            methodName: "AcceptsValidPayment",
            displayName: "AcceptsValidPayment"
        )
        let net9Fail = makeTestIdentity(
            id: "n9-fail",
            projectPath: project,
            framework: "net9.0",
            className: classFull,
            methodName: "AppliesMemberDiscount",
            displayName: "AppliesMemberDiscount"
        )
        let theoryCaseOne = makeTestIdentity(
            id: "theory-1",
            projectPath: project,
            framework: "net9.0",
            className: classFull,
            methodName: "CalculatesSalesTax",
            displayName: "CalculatesSalesTax(100)",
            isParameterized: true
        )
        let theoryCaseTwo = makeTestIdentity(
            id: "theory-2",
            projectPath: project,
            framework: "net9.0",
            className: classFull,
            methodName: "CalculatesSalesTax",
            displayName: "CalculatesSalesTax(250)",
            isParameterized: true
        )
        let skipped = makeTestIdentity(
            id: "n9-skip",
            projectPath: project,
            framework: "net9.0",
            className: classFull,
            methodName: "DeclinesInvalidCard",
            displayName: "DeclinesInvalidCard"
        )
        let tests = [net8, net9Pass, net9Fail, theoryCaseOne, theoryCaseTwo, skipped]
        let results: [String: TestCaseResult] = [
            net8.id: makeTestResult(net8, outcome: .passed, durationMs: 11),
            net9Pass.id: makeTestResult(net9Pass, outcome: .passed, durationMs: 15),
            net9Fail.id: makeTestResult(net9Fail, outcome: .failed, durationMs: 18),
            theoryCaseOne.id: makeTestResult(theoryCaseOne, outcome: .notRun),
            theoryCaseTwo.id: makeTestResult(theoryCaseTwo, outcome: .skipped, skipReason: "Requires sandbox credentials"),
            skipped.id: makeTestResult(skipped, outcome: .skipped),
        ]
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: tests)
        controller.latestResultsByTestID = results

        let roots = controller.tree.roots
        #expect(roots.count == 1)
        let projectNode = try! #require(roots.first)
        #expect(projectNode.kind == .project)
        #expect(projectNode.title == "Harbor.Api.Tests")
        #expect(projectNode.visibleCount == 6)
        #expect(projectNode.passedCount == 2)
        #expect(projectNode.failedCount == 1)
        #expect(projectNode.skippedCount == 2)
        #expect(projectNode.notRunCount == 1)
        #expect(projectNode.failureCount == 1)

        let frameworkNodes = projectNode.children
        #expect(frameworkNodes.map(\.title) == ["net8.0", "net9.0"])
        let net8Node = frameworkNodes[0]
        #expect(net8Node.kind == .framework)
        #expect(net8Node.runner == .xUnit)
        #expect(net8Node.visibleCount == 1)
        let net9Node = frameworkNodes[1]
        #expect(net9Node.visibleCount == 5)
        #expect(net9Node.failedCount == 1)

        let classNode = try! #require(net9Node.children.first)
        #expect(classNode.kind == .classGroup)
        #expect(classNode.title == "CheckoutTests")
        #expect(classNode.visibleCount == 5)
        #expect(classNode.failedCount == 1)

        let theoryNode = try! #require(classNode.children.first { $0.kind == .theoryMethod })
        #expect(theoryNode.title == "CalculatesSalesTax")
        #expect(theoryNode.children.count == 2)
        #expect(theoryNode.children.allSatisfy { $0.kind == .test })
        #expect(theoryNode.visibleCount == 2)
        #expect(theoryNode.notRunCount == 1)
        #expect(theoryNode.skippedCount == 1)

        let summary = controller.visibleSummary
        #expect(summary.visibleCount == 6)
        #expect(summary.passedCount == 2)
        #expect(summary.failedCount == 1)
        #expect(summary.skippedCount == 2)
        #expect(summary.notRunCount == 1)
        #expect(summary.totalDiscoveredCount == 6)

        // Collapsed branches still report aggregate failure counts.
        controller.setExpanded(net9Node.id, isExpanded: false)
        let collapsedRows = controller.tree.rows
        #expect(!collapsedRows.contains(where: { $0.node.id == classNode.id }))
        let collapsedNet9 = try! #require(controller.tree.roots.first?.children.first { $0.id == net9Node.id })
        #expect(!collapsedNet9.isExpanded)
        #expect(collapsedNet9.failedCount == 1)
        #expect(collapsedNet9.visibleCount == 5)

        // Target filter narrows visible counts without losing total count.
        controller.setExpanded(net9Node.id, isExpanded: true)
        controller.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: "net8-target",
                name: "Harbor.Api.Tests (net8.0)",
                path: project,
                frameworks: ["net8.0"],
                framework: "net8.0"
            ),
        ])
        controller.selectedTargetID = "net8-target"
        #expect(controller.visibleSummary.visibleCount == 1)
        #expect(controller.visibleSummary.totalDiscoveredCount == 6)
        #expect(controller.tree.visibleTests.map(\.id) == [net8.id])
    }

    @Test("#108 search narrows tree, keeps ancestors and highlights, then clear restores expansion and selection")
    func searchFilterAndClearRestoresState() {
        let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let member = makeTestIdentity(
            id: "member",
            projectPath: project,
            methodName: "AppliesMemberDiscount",
            displayName: "AppliesMemberDiscount"
        )
        let memberTier = makeTestIdentity(
            id: "member-tier",
            projectPath: project,
            className: "Harbor.Api.Tests.OrderServiceTests",
            methodName: "AppliesMemberTierDiscount",
            displayName: "AppliesMemberTierDiscount"
        )
        let emptyCart = makeTestIdentity(
            id: "empty-cart",
            projectPath: project,
            className: "Harbor.Api.Tests.OrderServiceTests",
            methodName: "RejectsEmptyCart",
            displayName: "RejectsEmptyCart"
        )
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: [member, memberTier, emptyCart])
        controller.latestResultsByTestID = [
            member.id: makeTestResult(member, outcome: .failed, durationMs: 18),
            memberTier.id: makeTestResult(memberTier, outcome: .passed, durationMs: 17),
            emptyCart.id: makeTestResult(emptyCart, outcome: .passed, durationMs: 5),
        ]
        let originalExpanded = controller.expandedNodeIDs
        controller.selectedTestID = emptyCart.id
        let projectID = try! #require(controller.tree.roots.first?.id)
        let checkoutClassID = try! #require(controller.tree.roots.first?.children.first?.children.first?.id)
        controller.setExpanded(checkoutClassID, isExpanded: false)
        let preFilterExpanded = controller.expandedNodeIDs
        #expect(preFilterExpanded != originalExpanded)
        #expect(controller.selectedTestID == emptyCart.id)

        controller.searchQuery = "member"
        let filtered = controller.tree
        #expect(filtered.summary.visibleCount == 2)
        #expect(filtered.summary.failedCount == 1)
        #expect(filtered.summary.passedCount == 1)
        #expect(filtered.summary.totalDiscoveredCount == 3)
        #expect(filtered.summary.isFiltered)
        #expect(filtered.summary.query == "member")
        #expect(Set(filtered.visibleTests.map(\.id)) == Set([member.id, memberTier.id]))
        #expect(controller.selectedTestID == nil)

        // Ancestor project/framework/class rows are retained for every match.
        let filteredProject = try! #require(filtered.roots.first)
        #expect(filteredProject.kind == .project)
        let filteredFramework = try! #require(filteredProject.children.first)
        #expect(filteredFramework.kind == .framework)
        let filteredClass = try! #require(filteredFramework.children.first)
        #expect(filteredClass.kind == .classGroup)
        let memberRow = try! #require(filtered.rows.first { $0.node.testID == member.id })
        #expect(!memberRow.node.highlightRanges.isEmpty)
        let segments = memberRow.node.highlightSegments
        #expect(segments.contains { $0.isMatch && $0.text.lowercased() == "member" })
        #expect(segments.filter(\.isMatch).map(\.text).joined().lowercased() == "member")
        #expect(filteredProject.highlightRanges.isEmpty)
        #expect(projectID == filteredProject.id)

        // Clearing restores pre-filter expansion, selection and full tree.
        controller.clearSearch()
        #expect(controller.searchQuery.isEmpty)
        #expect(controller.selectedTestID == emptyCart.id)
        #expect(controller.expandedNodeIDs == preFilterExpanded)
        #expect(!controller.expandedNodeIDs.contains(checkoutClassID))
        #expect(controller.visibleSummary.visibleCount == 3)
        #expect(controller.tree.summary.isFiltered == false)
    }

    @Test("#108 paginates large suites with Show more rows and reveals batches")
    func paginationAndRefreshPruning() {
        let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        var tests: [TestCaseIdentity] = []
        for classIndex in 0..<3 {
            for methodIndex in 0..<(classIndex == 0 ? 4 : 1) {
                tests.append(
                    makeTestIdentity(
                        id: "c\(classIndex)-m\(methodIndex)",
                        projectPath: project,
                        className: "Harbor.Api.Tests.Class\(classIndex)Tests",
                        methodName: "Method\(methodIndex)",
                        displayName: "Method\(methodIndex)"
                    )
                )
            }
        }
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend)
        controller.treeBuilder = TestExplorerTreeBuilder(classBatchSize: 2, testBatchSize: 2)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: tests)

        #expect(TestExplorerTreeBuilder.defaultClassBatchSize == 50)
        #expect(TestExplorerTreeBuilder.defaultTestBatchSize == 50)

        let frameworkNode = try! #require(controller.tree.roots.first?.children.first)
        #expect(frameworkNode.children.count == 3) // 2 classes + show more row
        #expect(frameworkNode.visibleCount == 6) // counts still cover all visible tests
        let showMoreClasses = try! #require(frameworkNode.children.first { $0.kind == .showMoreClasses })
        #expect(showMoreClasses.title == "Show 1 more class")
        #expect(showMoreClasses.remainingCount == 1)

        let firstClass = try! #require(frameworkNode.children.first { $0.kind == .classGroup })
        #expect(firstClass.children.count == 3) // 2 tests + show more row
        #expect(firstClass.visibleCount == 4)
        let showMoreTests = try! #require(firstClass.children.first { $0.kind == .showMoreTests })
        #expect(showMoreTests.title == "Show 2 more tests")
        #expect(showMoreTests.remainingCount == 2)

        controller.revealMoreTests(in: showMoreTests.id)
        let revealedClass = try! #require(controller.tree.roots.first?.children.first?.children.first { $0.kind == .classGroup })
        #expect(revealedClass.children.count == 4)
        #expect(!revealedClass.children.contains { $0.kind == .showMoreTests })

        controller.revealMoreClasses(in: showMoreClasses.id)
        let revealedFramework = try! #require(controller.tree.roots.first?.children.first)
        #expect(revealedFramework.children.count == 3)
        #expect(revealedFramework.children.allSatisfy { $0.kind == .classGroup })

        // Refresh removes tests no longer reported by discovery.
        controller.selectedTestID = tests[0].id
        let reduced = Array(tests.dropFirst())
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: reduced)
        #expect(controller.visibleSummary.visibleCount == 5)
        #expect(controller.selectedTestID == nil)
        #expect(!controller.tree.visibleTests.contains { $0.id == tests[0].id })
    }
}

// MARK: - #110–#114 Execution and navigation

@Suite("Test Explorer runs, outcomes, reruns and navigation (#110–#114)")
@MainActor
struct TestExplorerRunTests {
    @Test("#110 single test run targets exact test and ambiguity requires explicit confirmation")
    func singleRunAndAmbiguityGuard() {
        let caseOne = makeTestIdentity(
            id: "theory-case-1",
            methodName: "CalculatesSalesTax",
            displayName: "CalculatesSalesTax(100, 8, 108)",
            isParameterized: true
        )
        let caseTwo = makeTestIdentity(
            id: "theory-case-2",
            methodName: "CalculatesSalesTax",
            displayName: "CalculatesSalesTax(250, 5, 262.50)",
            isParameterized: true
        )
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend)
        controller.buildConfiguration = .release
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: [caseOne, caseTwo])
        let ambiguity = TestRunAmbiguity(
            selectedTestID: caseOne.id,
            selectedDisplayName: caseOne.displayName,
            methodName: caseOne.methodName,
            runner: caseOne.runner,
            matchingTestIDs: [caseOne.id, caseTwo.id],
            matchingDisplayNames: [caseOne.displayName, caseTwo.displayName],
            explanation: "Running only this row would broaden execution to the whole method."
        )
        backend.setSingleRunHandler { testID, _, allow in
            if !allow {
                return TestRunStartResult(ambiguity: ambiguity)
            }
            return makeTestStartResult(
                runID: 55,
                scope: testID,
                tests: [caseOne, caseTwo],
                configuration: .release,
                groupKind: .methodGroup
            )
        }

        controller.selectTest(caseOne.id)
        controller.runSingleTest(caseOne.id)
        #expect(backend.singleRunCalls.count == 1)
        #expect(backend.singleRunCalls[0].testID == caseOne.id)
        #expect(backend.singleRunCalls[0].configuration == .release)
        #expect(backend.singleRunCalls[0].allowBroadenedParameterizedRun == false)
        #expect(controller.pendingAmbiguity == ambiguity)
        #expect(controller.activeRun == nil)
        #expect(backend.startedRunCount == 1) // no group/rerun call launched
        #expect(controller.selectedTestID == caseOne.id)

        controller.confirmBroadenedParameterizedRun()
        #expect(controller.pendingAmbiguity == nil)
        #expect(backend.singleRunCalls.count == 2)
        #expect(backend.singleRunCalls[1].testID == caseOne.id)
        #expect(backend.singleRunCalls[1].allowBroadenedParameterizedRun == true)
        #expect(controller.activeRun?.runID == 55)
        #expect(controller.activeRun?.results.map(\.testID) == [caseOne.id, caseTwo.id])
        #expect(controller.isRunning)

        // Dismissing an ambiguity launches nothing.
        controller.pendingAmbiguity = ambiguity
        controller.dismissAmbiguity()
        #expect(controller.pendingAmbiguity == nil)
        #expect(backend.singleRunCalls.count == 2)
    }

    @Test("#111 group runs scope eligible tests and cancellation clears queued while retaining completed outcomes")
    func groupRunScopingAndCancellation() async {
        let p1 = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let p2 = "/ws/Harbor.Core.Tests/Harbor.Core.Tests.csproj"
        let classA1 = makeTestIdentity(
            id: "a1",
            projectPath: p1,
            projectName: "Harbor.Api.Tests",
            className: "Harbor.Api.Tests.CheckoutTests",
            methodName: "AcceptsValidPayment"
        )
        let classA2 = makeTestIdentity(
            id: "a2",
            projectPath: p1,
            projectName: "Harbor.Api.Tests",
            className: "Harbor.Api.Tests.CheckoutTests",
            methodName: "AppliesMemberDiscount"
        )
        let classB = makeTestIdentity(
            id: "b1",
            projectPath: p1,
            projectName: "Harbor.Api.Tests",
            className: "Harbor.Api.Tests.OrderServiceTests",
            methodName: "RejectsEmptyCart"
        )
        let sibling = makeTestIdentity(
            id: "c1",
            projectPath: p2,
            projectName: "Harbor.Core.Tests",
            className: "Harbor.Core.Tests.CartTests",
            methodName: "AddsItem"
        )
        let allTests = [classA1, classA2, classB, sibling]
        var currentRunID: UInt64 = 10
        let backend = FakeTestExplorerBackend()
        backend.setGroupRunHandler { request in
            currentRunID += 1
            let selected: [TestCaseIdentity]
            switch request.kind {
            case .classGroup:
                selected = allTests.filter {
                    $0.projectPath == request.projectPath && $0.className == request.className
                }
            case .projectGroup:
                selected = allTests.filter {
                    $0.projectPath == request.projectPath
                        && (request.framework == nil || $0.framework == request.framework)
                }
            case .allTargets:
                selected = allTests
            case .explicitList, .methodGroup:
                selected = allTests.filter { request.testIDs.contains($0.id) }
            }
            return makeTestStartResult(
                runID: currentRunID,
                scope: request.kind.rawValue,
                tests: selected,
                configuration: request.configuration,
                groupKind: request.kind
            )
        }
        let controller = boundTestExplorer(backend: backend, isTrusted: true)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: allTests)

        controller.runClass(projectPath: p1, framework: nil, className: "Harbor.Api.Tests.CheckoutTests")
        let classRequest = try! #require(backend.groupRunRequests.last)
        #expect(classRequest.kind == .classGroup)
        #expect(classRequest.projectPath == p1)
        #expect(classRequest.className == "Harbor.Api.Tests.CheckoutTests")
        #expect(controller.activeRun?.results.map(\.testID) == [classA1.id, classA2.id])
        #expect(controller.activeRun?.queuedCount == 2)

        controller.runProject(p1)
        let projectRequest = try! #require(backend.groupRunRequests.last)
        #expect(projectRequest.kind == .projectGroup)
        #expect(projectRequest.projectPath == p1)
        #expect(controller.activeRun?.results.map(\.testID) == [classA1.id, classA2.id, classB.id])
        #expect(!controller.activeRun!.results.contains { $0.testID == sibling.id })

        controller.runFramework(projectPath: p1, framework: "net9.0")
        let frameworkRequest = try! #require(backend.groupRunRequests.last)
        #expect(frameworkRequest.kind == .projectGroup)
        #expect(frameworkRequest.projectPath == p1)
        #expect(frameworkRequest.framework == "net9.0")

        controller.runAllTests()
        let allRequest = try! #require(backend.groupRunRequests.last)
        #expect(allRequest.kind == .allTargets)
        #expect(controller.activeRun?.results.count == 4)

        // Start a three-test run, complete one test, then cancel while two are queued.
        let cancelRunID: UInt64 = 777
        backend.setGroupRunHandler { _ in
            makeTestStartResult(
                runID: cancelRunID,
                scope: "class",
                tests: [classA1, classA2, classB],
                configuration: .debug,
                groupKind: .classGroup
            )
        }
        backend.setCancelRunHandler { runID in
            let completed = makeTestResult(
                classA1,
                outcome: .passed,
                runID: runID,
                durationMs: 15,
                timestampMs: 20
            )
            let queuedA2 = makeTestResult(classA2, outcome: .queued, runID: runID, timestampMs: 21)
            let runningB = makeTestResult(classB, outcome: .running, runID: runID, timestampMs: 22)
            backend.emitRun(
                makeTestRunSnapshot(
                    runID: runID,
                    state: .cancelled,
                    results: [completed, queuedA2, runningB],
                    groupKind: .classGroup,
                    scopeLabel: "CheckoutTests",
                    message: "Test run was cancelled.",
                    finishedAtMs: 200
                )
            )
        }
        controller.runClass(projectPath: p1, framework: nil, className: "Harbor.Api.Tests.CheckoutTests")
        #expect(controller.activeRun?.runID == cancelRunID)
        #expect(controller.isRunning)

        controller.cancelActiveRun()
        #expect(backend.cancelledRunIDs == [cancelRunID])
        await waitForBackendEvent { controller.lastCompletedRun?.state == .cancelled }
        #expect(controller.activeRun == nil)
        #expect(controller.lastCompletedRun?.state == .cancelled)
        let completed = try! #require(controller.lastCompletedRun)
        #expect(completed.results.first { $0.testID == classA1.id }?.outcome == .passed)
        #expect(completed.results.first { $0.testID == classA1.id }?.durationMs == 15)
        #expect(completed.results.first { $0.testID == classA2.id }?.outcome == .notRun)
        #expect(completed.results.first { $0.testID == classB.id }?.outcome == .notRun)
        #expect(completed.notRunCount == 2)
        #expect(completed.passedCount == 1)
        #expect(controller.notRunCountFromLastCancelledRun == 2)
        #expect(controller.latestResultsByTestID[classA1.id]?.outcome == .passed)
        #expect(controller.latestResultsByTestID[classA2.id]?.outcome == .notRun)
        #expect(controller.latestResultsByTestID[classB.id]?.outcome == .notRun)

        // Rerun not-run queues only the two unrun cases, not the completed pass.
        controller.rerunNotRunTests()
        let notRunRequest = try! #require(backend.groupRunRequests.last)
        #expect(notRunRequest.kind == .explicitList)
        #expect(Set(notRunRequest.testIDs) == Set([classA2.id, classB.id]))
        #expect(!notRunRequest.testIDs.contains(classA1.id))
    }

    @Test("#112 live outcomes expose failure details and ignore stale older run updates")
    func liveOutcomesFailureDetailsAndMonotonicRunGuard() async {
        let pass = makeTestIdentity(id: "pass", methodName: "AcceptsValidPayment")
        let fail = makeTestIdentity(id: "fail", methodName: "AppliesMemberDiscount")
        let failTwo = makeTestIdentity(id: "fail-two", methodName: "RejectsEmptyCart")
        let skip = makeTestIdentity(id: "skip", methodName: "DeclinesInvalidCard")
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: [pass, fail, failTwo, skip])

        let stack = [
            TestStackFrame(filePath: "/ws/CheckoutTests.cs", fileName: "CheckoutTests.cs", line: 24, symbol: "CheckoutTests.AppliesMemberDiscount()"),
            TestStackFrame(filePath: "/ws/CheckoutService.cs", fileName: "CheckoutService.cs", line: 41, symbol: "CalculateTotal(Order, Customer)"),
        ]
        let failedResult = makeTestResult(
            fail,
            outcome: .failed,
            runID: 10,
            durationMs: 18,
            errorMessage: "Assert.Equal() Failure: Values differ",
            expected: "90.00",
            actual: "100.00",
            stderr: "failure output",
            stackFrames: stack,
            timestampMs: 101
        )
        backend.emitCase(makeTestResult(pass, outcome: .passed, runID: 10, durationMs: 15, timestampMs: 100))
        backend.emitCase(failedResult)
        backend.emitCase(makeTestResult(failTwo, outcome: .failed, runID: 10, durationMs: 21, timestampMs: 102))
        backend.emitCase(makeTestResult(skip, outcome: .skipped, runID: 10, skipReason: "Requires sandbox credentials", timestampMs: 103))
        await waitForBackendEvent { controller.latestResultsByTestID[skip.id] != nil }

        #expect(controller.visibleSummary.passedCount == 1)
        #expect(controller.visibleSummary.failedCount == 2)
        #expect(controller.visibleSummary.skippedCount == 1)
        #expect(controller.failedTestsInScope.map(\.id) == [fail.id, failTwo.id])
        #expect(controller.canRerunFailed)

        controller.selectTest(fail.id)
        let selected = try! #require(controller.selectedResult)
        #expect(selected.outcome == .failed)
        #expect(selected.durationMs == 18)
        #expect(selected.errorMessage == "Assert.Equal() Failure: Values differ")
        #expect(selected.expected == "90.00")
        #expect(selected.actual == "100.00")
        #expect(selected.stackFrames.count == 2)
        #expect(selected.stackFrames[0].displayLocation == "CheckoutTests.cs:24")
        #expect(selected.stderr == "failure output")
        #expect(controller.selectedTest?.id == fail.id)

        // Failure navigation cycles through failures in visible scope.
        controller.selectTest(nil)
        controller.selectNextFailure()
        #expect(controller.selectedTestID == fail.id)
        controller.selectNextFailure()
        #expect(controller.selectedTestID == failTwo.id)
        #expect(controller.failureNavigationLabel == "2 of 2 failures")
        controller.selectNextFailure()
        #expect(controller.selectedTestID == fail.id)
        #expect(controller.failureNavigationLabel == "1 of 2 failures")
        controller.selectPreviousFailure()
        #expect(controller.selectedTestID == failTwo.id)

        // Rerun (run 11) replaces only the rerun test's result.
        backend.emitRun(
            makeTestRunSnapshot(
                runID: 11,
                state: .running,
                results: [
                    makeTestResult(fail, outcome: .queued, runID: 11, timestampMs: 200),
                ]
            )
        )
        await waitForBackendEvent { controller.activeRun?.runID == 11 }
        #expect(controller.latestResultsByTestID[fail.id]?.outcome == .queued)
        #expect(controller.latestResultsByTestID[failTwo.id]?.outcome == .failed)
        #expect(controller.latestResultsByTestID[pass.id]?.outcome == .passed)
        #expect(controller.latestResultsByTestID[skip.id]?.outcome == .skipped)

        backend.emitCase(makeTestResult(fail, outcome: .passed, runID: 11, durationMs: 7, timestampMs: 201))
        backend.emitRun(
            makeTestRunSnapshot(
                runID: 11,
                state: .completed,
                results: [makeTestResult(fail, outcome: .passed, runID: 11, durationMs: 7, timestampMs: 201)]
            )
        )
        await waitForBackendEvent { controller.latestResultsByTestID[fail.id]?.outcome == .passed }
        #expect(controller.failedTestsInScope.map(\.id) == [failTwo.id])
        #expect(controller.lastCompletedRun?.runID == 11)
        #expect(controller.activeRun == nil)

        // A late update from older run 10 must never overwrite run 11's pass.
        backend.emitCase(
            makeTestResult(
                fail,
                outcome: .failed,
                runID: 10,
                durationMs: 99,
                errorMessage: "late stale failure",
                timestampMs: 999
            )
        )
        try? await Task.sleep(for: .milliseconds(30))
        #expect(controller.latestResultsByTestID[fail.id]?.outcome == .passed)
        #expect(controller.latestResultsByTestID[fail.id]?.runID == 11)
        #expect(controller.latestResultsByTestID[fail.id]?.durationMs == 7)
    }

    @Test("#113 rerun failed queues only failures, removes passes and surfaces unavailable tests exactly")
    func rerunFailedScopingAndUnavailable() async {
        let pass = makeTestIdentity(id: "passed-1", className: "Harbor.Api.Tests.CheckoutTests", methodName: "Passes")
        let failOne = makeTestIdentity(id: "failed-1", className: "Harbor.Api.Tests.CheckoutTests", methodName: "FailsOne")
        let failTwo = makeTestIdentity(id: "failed-2", className: "Harbor.Api.Tests.CheckoutTests", methodName: "FailsTwo")
        let skip = makeTestIdentity(id: "skipped-1", className: "Harbor.Api.Tests.CheckoutTests", methodName: "Skipped")
        let sameNameSimilar = makeTestIdentity(
            id: "similar-1",
            className: "Harbor.Api.Tests.CheckoutTests",
            methodName: "HandlesExpiredAuthorization",
            displayName: "HandlesExpiredAuthorization"
        )
        let gone = makeTestIdentity(
            id: "gone-id",
            className: "Harbor.Api.Tests.CheckoutTests",
            methodName: "HandlesExpiredAuthorization",
            displayName: "HandlesExpiredAuthorization"
        )
        let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let results: [TestCaseResult] = [
            makeTestResult(pass, outcome: .passed, runID: 1, durationMs: 5, timestampMs: 10),
            makeTestResult(failOne, outcome: .failed, runID: 1, durationMs: 6, timestampMs: 11),
            makeTestResult(failTwo, outcome: .failed, runID: 1, durationMs: 7, timestampMs: 12),
            makeTestResult(skip, outcome: .skipped, runID: 1, skipReason: "Requires sandbox credentials", timestampMs: 13),
            makeTestResult(sameNameSimilar, outcome: .passed, runID: 1, durationMs: 8, timestampMs: 14),
            makeTestResult(gone, outcome: .failed, runID: 1, durationMs: 9, timestampMs: 15),
        ]
        let discovered = [pass, failOne, failTwo, skip, sameNameSimilar]
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend, isTrusted: true)
        controller.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: "harbor",
                name: "Harbor.Api.Tests",
                path: project,
                frameworks: ["net9.0"]
            ),
        ])
        controller.selectedTargetID = "harbor"
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: discovered)
        controller.latestResultsByTestID = Dictionary(
            uniqueKeysWithValues: results.map { ($0.testID, $0) }
        )
        // A disappeared previously failed result is surfaced as Unavailable
        // with its exact original identity, never a similar discovered test.
        #expect(controller.failedTestsInScope.map(\.id) == [failOne.id, failTwo.id])
        #expect(controller.unavailableFailedTests.map(\.testID) == [gone.id])
        #expect(controller.unavailableFailedTests.first?.displayName == "HandlesExpiredAuthorization")
        #expect(!controller.unavailableFailedTests.contains { $0.testID == sameNameSimilar.id })
        #expect(controller.canRerunFailed)

        backend.setRerunHandler { request in
            #expect(request.projectPath == project)
            #expect(request.visibleTestIDs.contains(failOne.id))
            #expect(request.visibleTestIDs.contains(failTwo.id))
            #expect(request.visibleTestIDs.contains(gone.id))
            return makeTestStartResult(
                runID: 20,
                scope: "Rerun Failed (2 tests)",
                tests: [failOne, failTwo],
                configuration: .debug
            )
        }
        controller.rerunFailedTests()
        let rerunRequest = try! #require(backend.rerunRequests.last)
        #expect(rerunRequest.configuration == .debug)
        #expect(controller.activeRun?.results.map(\.testID) == [failOne.id, failTwo.id])
        #expect(controller.activeRun?.queuedCount == 2)
        // The unaffected pass/skip keep their previous results.
        #expect(controller.latestResultsByTestID[pass.id]?.outcome == .passed)
        #expect(controller.latestResultsByTestID[skip.id]?.outcome == .skipped)
        #expect(controller.latestResultsByTestID[failOne.id]?.outcome == .queued)
        #expect(controller.latestResultsByTestID[failTwo.id]?.outcome == .queued)

        // Rerun pass removes the first failure from the next retry while the
        // second failure stays eligible.
        backend.emitCase(makeTestResult(failOne, outcome: .passed, runID: 20, durationMs: 8, timestampMs: 30))
        backend.emitCase(makeTestResult(failTwo, outcome: .failed, runID: 20, durationMs: 9, timestampMs: 31))
        await waitForBackendEvent {
            controller.latestResultsByTestID[failOne.id]?.outcome == .passed
                && controller.latestResultsByTestID[failTwo.id]?.outcome == .failed
        }
        #expect(controller.failedTestsInScope.map(\.id) == [failTwo.id])
        #expect(controller.canRerunFailed)

        // When both rerun tests pass, Rerun Failed is disabled and is a no-op.
        backend.emitCase(makeTestResult(failTwo, outcome: .passed, runID: 21, durationMs: 9, timestampMs: 32))
        await waitForBackendEvent { controller.latestResultsByTestID[failTwo.id]?.outcome == .passed }
        #expect(controller.failedTestsInScope.isEmpty)
        #expect(!controller.canRerunFailed)
        let rerunCount = backend.rerunRequests.count
        controller.rerunFailedTests()
        #expect(backend.rerunRequests.count == rerunCount)

        // Backend-reported unavailable IDs/names are captured exactly.
        let backendUnavailable = FakeTestExplorerBackend()
        let controllerTwo = boundTestExplorer(backend: backendUnavailable, isTrusted: true)
        controllerTwo.discoverySnapshot = makeTestDiscoverySnapshot(tests: [failOne])
        controllerTwo.latestResultsByTestID = [failOne.id: makeTestResult(failOne, outcome: .failed, runID: 1)]
        backendUnavailable.setRerunHandler { _ in
            TestRunStartResult(
                started: true,
                runID: 30,
                snapshot: makeTestRunSnapshot(
                    runID: 30,
                    state: .running,
                    results: [makeTestResult(failOne, outcome: .queued, runID: 30, timestampMs: 1)]
                ),
                unavailableTestIDs: ["gone-id-2"],
                unavailableDisplayNames: ["HandlesExpiredAuthorization"]
            )
        }
        controllerTwo.rerunFailedTests()
        #expect(controllerTwo.unavailableFailedTests.count == 1)
        #expect(controllerTwo.unavailableFailedTests[0].testID == "gone-id-2")
        #expect(controllerTwo.unavailableFailedTests[0].displayName == "HandlesExpiredAuthorization")
        #expect(controllerTwo.unavailableFailedTests[0].statusText == "Unavailable")
    }

    @Test("#114 resolves declarations by project, chooser keeps selection, missing source leaves editor untouched")
    func declarationResolutionFlows() async throws {
        let source = """
        using Xunit;
        namespace Harbor.Api.Tests;
        public class CheckoutTests
        {
            [Fact]
            public void AppliesMemberDiscount()
            {
            }
        }
        """
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TestExplorerDeclaration-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("CheckoutTests.cs")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
        try source.write(to: fileURL, atomically: true, encoding: .utf8)
        let document = try makeWorkbenchDocument(
            id: "CheckoutTests.cs",
            fileName: "CheckoutTests.cs",
            source: source,
            path: fileURL.path,
            recoveryRevision: 1
        )
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let originalSelection = model.activeDocument?.selection

        let test = makeTestIdentity(
            id: "checkout-discount",
            projectPath: "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
            className: "Harbor.Api.Tests.CheckoutTests",
            methodName: "AppliesMemberDiscount",
            displayName: "AppliesMemberDiscount",
            sourceFile: fileURL.path,
            sourceLine: 6
        )
        let duplicate = makeTestIdentity(
            id: "other-project-discount",
            projectPath: "/ws/Harbor.Other.Tests/Harbor.Other.Tests.csproj",
            projectName: "Harbor.Other.Tests",
            className: "Harbor.Other.Tests.CheckoutTests",
            methodName: "AppliesMemberDiscount",
            displayName: "AppliesMemberDiscount"
        )
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: [test, duplicate])
        controller.selectedTestID = test.id

        // Duplicate names across projects resolve strictly to the selected project.
        backend.setResolutionHandler { testID in
            #expect(testID == test.id)
            return TestDeclarationResolution(
                testID: testID,
                state: .resolved,
                candidates: [
                    TestDeclarationCandidate(
                        filePath: fileURL.path,
                        displayLocation: "Harbor.Api.Tests / CheckoutTests.cs · 6",
                        line: 6,
                        column: 17,
                        signature: "public void AppliesMemberDiscount()",
                        previewLines: ["    [Fact]", "    public void AppliesMemberDiscount()"]
                    ),
                ]
            )
        }
        await controller.openDeclaration(for: test.id, in: model)
        #expect(backend.resolutionTestIDs == [test.id])
        #expect(controller.selectedTestID == test.id)
        #expect(controller.pendingDeclarationChooser == nil)
        #expect(controller.missingSourceNotice == nil)
        #expect(model.activeDocumentId == document.id)
        #expect(model.activeDocument?.cursorLine == 6)
        #expect(model.activeDocument?.cursorColumn == 38)

        // Ambiguous resolution opens chooser preserving Test Explorer selection.
        let candidateOne = TestDeclarationCandidate(
            filePath: fileURL.path,
            displayLocation: "Harbor.Api.Tests / CheckoutTests.cs · 6",
            line: 6,
            column: 17,
            signature: "public void AppliesMemberDiscount()",
            previewLines: ["    [Fact]", "    public void AppliesMemberDiscount()"]
        )
        let candidateTwo = TestDeclarationCandidate(
            filePath: fileURL.path,
            displayLocation: "Harbor.Api.Tests / OrderServiceTests.cs · 3",
            line: 3,
            column: 14,
            signature: "public void AppliesMemberDiscount(string code)",
            previewLines: ["    [Fact]", "    public void AppliesMemberDiscount(string code)"]
        )
        backend.setResolutionHandler { testID in
            TestDeclarationResolution(
                testID: testID,
                state: .ambiguous,
                candidates: [candidateOne, candidateTwo],
                reason: "Found 2 matching declarations."
            )
        }
        await controller.openDeclaration(for: test.id, in: model)
        let chooser = try #require(controller.pendingDeclarationChooser)
        #expect(chooser.title == "Open Declaration · AppliesMemberDiscount")
        #expect(chooser.candidates.map(\.id) == [candidateOne.id, candidateTwo.id])
        #expect(chooser.candidates.map(\.signature) == [candidateOne.signature, candidateTwo.signature])
        #expect(chooser.candidates[0].previewLines.count == 2)
        #expect(controller.selectedTestID == test.id)
        #expect(model.activeDocument?.cursorLine == 6)

        await controller.selectDeclarationCandidate(candidateTwo, in: model)
        #expect(controller.pendingDeclarationChooser == nil)
        #expect(controller.selectedTestID == test.id)
        #expect(model.activeDocumentId == document.id)
        #expect(model.activeDocument?.cursorLine == 3)
        #expect(model.activeDocument?.cursorColumn == 27)

        // Dismissing the chooser touches neither selection nor editor.
        await controller.openDeclaration(for: test.id, in: model)
        #expect(controller.pendingDeclarationChooser != nil)
        controller.dismissDeclarationChooser()
        #expect(controller.pendingDeclarationChooser == nil)
        #expect(controller.selectedTestID == test.id)
        #expect(model.activeDocument?.cursorLine == 3)

        // Missing source explains the failure naming the test and leaves editor/selection untouched.
        model.updateCursor(line: 3, column: 5, for: document.id)
        let cursorBefore = model.activeDocument?.cursorLine
        controller.selectedTestID = duplicate.id
        backend.setResolutionHandler { testID in
            TestDeclarationResolution(
                testID: testID,
                state: .missing,
                candidates: [],
                reason: "No declaration for HandlesExpiredAuthorization was found inside project Harbor.Other.Tests."
            )
        }
        await controller.openDeclaration(for: duplicate.id, in: model)
        let notice = try #require(controller.missingSourceNotice)
        #expect(notice.title == "Source unavailable")
        #expect(notice.explanation.contains("AppliesMemberDiscount"))
        #expect(notice.testID == duplicate.id)
        #expect(controller.pendingDeclarationChooser == nil)
        #expect(controller.selectedTestID == duplicate.id)
        #expect(model.activeDocumentId == document.id)
        #expect(model.activeDocument?.cursorLine == cursorBefore)
        #expect(model.activeDocument?.cursorColumn == 5)
        #expect(model.activeDocument?.selection == originalSelection)

        // Clickable stack frames open existing files at their line.
        let frame = TestStackFrame(
            filePath: fileURL.path,
            fileName: "CheckoutTests.cs",
            line: 6,
            symbol: "CheckoutTests"
        )
        await controller.openStackFrame(frame, in: model)
        #expect(model.activeDocument?.cursorLine == 6)
        #expect(model.activeDocument?.cursorColumn == 1)
    }

    // MARK: - Restricted workspace trust prompt & resume (#109)

    @Test("#109 manual discovery in restricted workspace prompts for trust and resumes only when granted")
    func manualDiscoveryPromptsForTrustAndResumesOnGrant() {
        let workspacePath = "/tmp/harbor-trust-resume"
        let backend = FakeTestExplorerBackend()
        let toolsInstance = StubTrustWorkspaceToolsInstance(trusted: false)
        let provider = StubTrustWorkspaceToolsProvider(instance: toolsInstance)
        let toolsController = WorkspaceToolsController(
            workspacePath: workspacePath,
            selectedPath: nil,
            workspaceName: "Harbor",
            storageDirectory: "/tmp/mink-trust-storage",
            provider: provider
        )
        let controller = TestExplorerController()
        controller.bind(
            workspacePath: workspacePath,
            backend: backend,
            workspaceTools: toolsController,
            isWorkspaceTrusted: false
        )
        controller.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: "Harbor.Api.Tests",
                name: "Harbor.Api.Tests",
                path: "\(workspacePath)/Harbor.Api.Tests/Harbor.Api.Tests.csproj",
                kind: .project,
                frameworks: ["net9.0"],
                isTestProject: true
            ),
        ])

        // Manual discovery requests trust instead of spawning anything.
        controller.discoverTests(isAutomatic: false)
        #expect(toolsController.pendingTrustRequest != nil)
        #expect(backend.discoveryRequests.isEmpty)

        // Dismissing the trust prompt cancels the pending action cleanly.
        toolsController.dismissTrustPrompt()
        controller.cancelPendingActionAfterTrust()
        controller.updateWorkspaceTrust(isTrusted: true)
        #expect(backend.discoveryRequests.isEmpty)

        // Revoke trust, request manual discovery again, and grant trust -> resumes automatically once.
        controller.updateWorkspaceTrust(isTrusted: false)
        controller.discoverTests(isAutomatic: false)
        #expect(toolsController.pendingTrustRequest != nil)
        #expect(backend.discoveryRequests.isEmpty)

        controller.updateWorkspaceTrust(isTrusted: true)
        #expect(backend.discoveryRequests.count == 1)
        #expect(backend.discoveryRequests[0].isAutomatic == false)
    }
}

private final class StubTrustWorkspaceToolsInstance: WorkspaceToolsInstance, @unchecked Sendable {
    var trusted: Bool
    init(trusted: Bool) { self.trusted = trusted }
    func isTrusted() -> Bool { trusted }
    func grant() -> Bool { trusted = true; return true }
    func revoke() -> (interrupted: [String], persisted: Bool) { trusted = false; return ([], true) }
    func close() {}
    func cancel(id: UInt64) {}
    func start(action: String, listener: WorkspaceToolEventListener) -> UInt64 { 0 }
    func checkTool() -> WorkspaceToolStatusPayload {
        WorkspaceToolStatusPayload(state: "available", message: "ok")
    }
}

private struct StubTrustWorkspaceToolsProvider: WorkspaceToolsProviding {
    let instance: StubTrustWorkspaceToolsInstance
    func makeWorkspaceTools(path: String, storageDir: String) -> any WorkspaceToolsInstance {
        instance
    }
}

// MARK: - Wave 4A Visual Studio parity core

@Suite("Test Explorer Visual Studio parity core")
@MainActor
struct TestExplorerVisualStudioParityTests {
    @Test("post-build refresh discovers affected test projects only when trusted and runs only when opted in")
    func postBuildDiscoveryAndOptionalRun() async {
        let projectPath = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let target = DotnetTargetDescriptor(
            id: "harbor-tests",
            name: "Harbor.Api.Tests",
            path: projectPath,
            frameworks: ["net9.0"]
        )

        // Untrusted workspaces never spawn discovery or runs.
        let untrustedBackend = FakeTestExplorerBackend()
        let untrusted = boundTestExplorer(backend: untrustedBackend, isTrusted: false)
        untrusted.notifyWorkspaceTargetsReady([target])
        untrusted.notifyBuildSucceeded(targetPath: projectPath, framework: "net9.0")
        #expect(untrustedBackend.discoveryRequests.isEmpty)
        #expect(untrustedBackend.startedRunCount == 0)

        let discovered = makeTestIdentity(
            id: "built-1",
            projectPath: projectPath,
            methodName: "NewlyBuiltTest"
        )
        let backend = FakeTestExplorerBackend()
        backend.setDiscoveryHandler { request in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 5,
                snapshot: makeTestDiscoverySnapshot(
                    tests: [discovered],
                    isAutomatic: request.isAutomatic
                )
            )
        }
        let controller = boundTestExplorer(backend: backend, isTrusted: true)
        controller.notifyWorkspaceTargetsReady([target])
        #expect(backend.discoveryRequests.isEmpty)

        controller.notifyBuildSucceeded(targetPath: projectPath, framework: "net9.0")
        #expect(backend.discoveryRequests.count == 1)
        let request = backend.discoveryRequests[0]
        #expect(request.isAutomatic == true)
        #expect(request.targets.map(\.projectPath) == [projectPath])
        #expect(request.targets.first?.framework == "net9.0")
        #expect(backend.startedRunCount == 0)
        #expect(controller.discoverySnapshot.tests.map(\.id) == [discovered.id])

        // Unrelated build targets do not trigger discovery.
        controller.notifyBuildSucceeded(
            targetPath: "/ws/Harbor.Core/Harbor.Core.csproj",
            framework: nil
        )
        #expect(backend.discoveryRequests.count == 1)
        #expect(backend.startedRunCount == 0)

        // Solution builds refresh all test projects contained in the solution.
        controller.notifyBuildSucceeded(targetPath: "/ws/Harbor.sln", framework: nil)
        #expect(backend.discoveryRequests.count == 2)
        #expect(backend.startedRunCount == 0)

        // Opt-in Run tests after build triggers the affected project once discovery completes.
        let runBackend = FakeTestExplorerBackend()
        runBackend.setDiscoveryHandler { request in
            TestDiscoveryStartResult(
                started: true,
                discoveryID: 9,
                snapshot: makeTestDiscoverySnapshot(
                    tests: [discovered],
                    isAutomatic: request.isAutomatic
                )
            )
        }
        let runController = boundTestExplorer(backend: runBackend, isTrusted: true)
        runController.notifyWorkspaceTargetsReady([target])
        runController.setRunTestsAfterBuild(true)
        runController.notifyBuildSucceeded(targetPath: projectPath, framework: nil)
        #expect(runBackend.discoveryRequests.count == 1)
        #expect(runBackend.groupRunRequests.count == 1)
        #expect(runBackend.groupRunRequests[0].kind == .projectGroup)
        #expect(runBackend.groupRunRequests[0].projectPath == projectPath)

        // Untrusted workspace with runTestsAfterBuild enabled still runs nothing.
        let restrictedBackend = FakeTestExplorerBackend()
        let restricted = boundTestExplorer(backend: restrictedBackend, isTrusted: false)
        restricted.notifyWorkspaceTargetsReady([target])
        restricted.setRunTestsAfterBuild(true)
        restricted.notifyBuildSucceeded(targetPath: projectPath, framework: nil)
        #expect(restrictedBackend.discoveryRequests.isEmpty)
        #expect(restrictedBackend.startedRunCount == 0)
    }

    @Test("outcome filter toggles combine with search and clearAllFilters restores expansion and selection")
    func outcomeFiltersSearchAndClearAll() {
        let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let failed = makeTestIdentity(
            id: "failed-1",
            projectPath: project,
            methodName: "FailsPayment",
            displayName: "FailsPayment"
        )
        let passed = makeTestIdentity(
            id: "passed-1",
            projectPath: project,
            methodName: "AcceptsPayment",
            displayName: "AcceptsPayment"
        )
        let skipped = makeTestIdentity(
            id: "skipped-1",
            projectPath: project,
            methodName: "SkipsPayment",
            displayName: "SkipsPayment"
        )
        let notRun = makeTestIdentity(
            id: "notrun-1",
            projectPath: project,
            methodName: "QueuedPayment",
            displayName: "QueuedPayment"
        )
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(
            tests: [failed, passed, skipped, notRun]
        )
        controller.latestResultsByTestID = [
            failed.id: makeTestResult(failed, outcome: .failed, durationMs: 12),
            passed.id: makeTestResult(passed, outcome: .passed, durationMs: 8),
            skipped.id: makeTestResult(skipped, outcome: .skipped, skipReason: "Requires sandbox"),
        ]
        controller.selectedTestID = passed.id
        let classNodeID = try! #require(
            controller.tree.roots.first?.children.first?.children.first?.id
        )
        controller.setExpanded(classNodeID, isExpanded: false)
        let expansionBefore = controller.expandedNodeIDs
        #expect(!expansionBefore.isEmpty)

        controller.toggleOutcomeFilter(.failed)
        #expect(controller.activeOutcomeFilters == [.failed])
        #expect(controller.tree.visibleTests.map(\.id) == [failed.id])
        #expect(controller.tree.summary.visibleCount == 1)
        #expect(controller.tree.summary.totalFailedCount == 1)
        #expect(controller.tree.summary.totalPassedCount == 1)
        #expect(controller.tree.summary.totalSkippedCount == 1)
        #expect(controller.tree.summary.totalNotRunCount == 1)
        #expect(controller.tree.summary.isFiltered)
        #expect(controller.tree.roots.count == 1) // ancestor rows retained

        // Combine with text search.
        controller.searchQuery = "fails"
        #expect(controller.tree.visibleTests.map(\.id) == [failed.id])
        controller.searchQuery = "accepts"
        #expect(controller.tree.visibleTests.isEmpty)
        controller.clearSearch()
        #expect(controller.tree.visibleTests.map(\.id) == [failed.id])
        #expect(controller.activeOutcomeFilters == [.failed])

        // Multiple active outcome filters are additive.
        controller.toggleOutcomeFilter(.skipped)
        #expect(Set(controller.tree.visibleTests.map(\.id)) == Set([failed.id, skipped.id]))
        #expect(controller.activeOutcomeFilters == [.failed, .skipped])

        controller.clearAllFilters()
        #expect(controller.searchQuery.isEmpty)
        #expect(controller.activeOutcomeFilters.isEmpty)
        #expect(controller.expandedNodeIDs == expansionBefore)
        #expect(controller.selectedTestID == passed.id)
        #expect(controller.tree.visibleTests.count == 4)
        #expect(!controller.tree.summary.isFiltered)
        #expect(controller.tree.summary.totalFailedCount == 1)
    }

    @Test("VS grouping modes, aggregate outcome/duration, expand/collapse, repeat last run and reveal")
    func groupingAggregateExpandRepeatAndReveal() {
        let project = "/ws/Harbor.Api.Tests/Harbor.Api.Tests.csproj"
        let failed = TestCaseIdentity(
            id: "n1",
            projectPath: project,
            projectName: "Harbor.Api.Tests",
            framework: "net9.0",
            runner: .xUnit,
            fullyQualifiedName: "Harbor.Api.Tests.CheckoutTests.Pays",
            displayName: "Pays",
            methodName: "Pays",
            className: "Harbor.Api.Tests.CheckoutTests",
            traits: ["Category=Unit"]
        )
        let passed = TestCaseIdentity(
            id: "n2",
            projectPath: project,
            projectName: "Harbor.Api.Tests",
            framework: "net9.0",
            runner: .xUnit,
            fullyQualifiedName: "Harbor.Api.Tests.OrderTests.Creates",
            displayName: "Creates",
            methodName: "Creates",
            className: "Harbor.Api.Tests.OrderTests",
            traits: ["Category=Integration"]
        )
        let backend = FakeTestExplorerBackend()
        let controller = boundTestExplorer(backend: backend, isTrusted: true)
        controller.discoverySnapshot = makeTestDiscoverySnapshot(tests: [failed, passed])
        controller.latestResultsByTestID = [
            failed.id: makeTestResult(failed, outcome: .failed, durationMs: 14),
            passed.id: makeTestResult(passed, outcome: .passed, durationMs: 9),
        ]

        #expect(TestGroupingMode.projectFrameworkClass.rawValue == "Project / Framework / Class")
        #expect(TestGroupingMode.projectFrameworkNamespaceClass.rawValue == "Project / Framework / Namespace / Class")
        #expect(TestGroupingMode.projectNamespaceClass.rawValue == "Project / Namespace / Class")
        #expect(TestGroupingMode.traits.rawValue == "Traits")
        #expect(failed.namespaceName == "Harbor.Api.Tests")
        #expect(failed.simpleClassName == "CheckoutTests")
        #expect(makeTestIdentity(id: "global", className: "GlobalTests", methodName: "Runs").namespaceName == "<Global>")

        controller.groupingMode = .projectFrameworkNamespaceClass
        let framework = try! #require(controller.tree.roots.first?.children.first)
        #expect(framework.kind == .framework)
        let namespace = try! #require(framework.children.first)
        #expect(namespace.kind == .namespaceGroup)
        #expect(namespace.title == "Harbor.Api.Tests")
        #expect(namespace.children.allSatisfy { $0.kind == .classGroup })
        #expect(framework.aggregateOutcome == .failed)
        #expect(framework.totalDurationMs == 23)
        #expect(controller.tree.roots.first?.aggregateOutcome == .failed)
        #expect(controller.tree.roots.first?.totalDurationMs == 23)

        controller.groupingMode = .projectNamespaceClass
        let projectNode = try! #require(controller.tree.roots.first)
        #expect(projectNode.children.allSatisfy { $0.kind == .namespaceGroup })
        let namespaceNode = try! #require(projectNode.children.first)
        #expect(namespaceNode.children.first?.kind == .classGroup)

        controller.groupingMode = .traits
        let traitRoots = controller.tree.roots
        #expect(traitRoots.allSatisfy { $0.kind == .traitGroup })
        #expect(Set(traitRoots.map(\.title)) == Set(["Category=Unit", "Category=Integration"]))
        let unitRoot = try! #require(traitRoots.first { $0.title == "Category=Unit" })
        #expect(unitRoot.visibleCount == 1)

        controller.groupingMode = .projectFrameworkClass
        controller.searchQuery = "Integration"
        #expect(controller.tree.visibleTests.map(\.id) == [passed.id])
        controller.clearSearch()

        controller.expandAll()
        #expect(controller.tree.rows.count > controller.tree.roots.count)
        controller.collapseAll()
        #expect(controller.expandedNodeIDs.isEmpty)
        #expect(controller.tree.rows.count == controller.tree.roots.count)

        // Repeat last run reissues the exact group request.
        controller.runClass(
            projectPath: project,
            framework: "net9.0",
            className: "Harbor.Api.Tests.CheckoutTests"
        )
        #expect(controller.canRepeatLastRun)
        let initialCount = backend.groupRunRequests.count
        controller.repeatLastRun()
        #expect(backend.groupRunRequests.count == initialCount + 1)
        #expect(backend.groupRunRequests.last?.kind == .classGroup)
        #expect(backend.groupRunRequests.last?.className == "Harbor.Api.Tests.CheckoutTests")

        // Reveal clears blocking filters, opens Tests inspector, expands ancestors and selects.
        let model = makeWorkbenchModel(documents: [])
        controller.searchQuery = "Creates"
        controller.toggleOutcomeFilter(.passed)
        #expect(controller.tree.visibleTests.map(\.id) == [passed.id])
        controller.revealTest(failed.id, in: model)
        #expect(model.selectedRightRailTab == .tests)
        #expect(model.isInspectorVisible)
        #expect(controller.searchQuery.isEmpty)
        #expect(controller.activeOutcomeFilters.isEmpty)
        #expect(controller.selectedTestID == failed.id)
        let checkClassID = TestExplorerTreeBuilder.classNodeID(
            projectPath: project,
            framework: "net9.0",
            className: "Harbor.Api.Tests.CheckoutTests"
        )
        #expect(controller.expandedNodeIDs.contains(checkClassID))
    }

    @Test("C# scanner detects xUnit, NUnit and MSTest attributes, namespaces and traits")
    func csharpScannerDetectsAttributesNamespacesAndTraits() {
        let source = """
        namespace Harbor.Api.Tests
        {
            [Trait("Category", "Unit")]
            public class CheckoutTests
            {
                [Fact(Skip = "Requires sandbox credentials")]
                public void Pays() { }

                [Theory]
                [InlineData(100)]
                public void Computes(int total) { }
            }
        }

        namespace Harbor.Api.Integration;
        [Category("Slow")]
        public sealed class OrderTests
        {
            [Test]
            public void CreatesOrder() { }

            [TestCase(42)]
            public void FindsOrder(int id) { }
        }

        [TestCategory("Integration")]
        public class ShippingTests
        {
            [TestMethod]
            public void Ships() { }

            [DataTestMethod]
            public void ShipsWithData() { }
        }
        """
        let detected = CSharpSourceTestScanner.scan(source)
        #expect(detected.map(\.methodName) == [
            "Pays", "Computes", "CreatesOrder", "FindsOrder", "Ships", "ShipsWithData",
        ])

        let pays = try! #require(detected.first { $0.methodName == "Pays" })
        #expect(pays.namespaceName == "Harbor.Api.Tests")
        #expect(pays.className == "CheckoutTests")
        #expect(pays.qualifiedClassName == "Harbor.Api.Tests.CheckoutTests")
        #expect(pays.classLine == 4)
        #expect(pays.methodLine == 7)
        #expect(pays.isParameterized == false)
        #expect(pays.inferredRunner == .xUnit)
        #expect(pays.traits == ["Category=Unit"])

        let computes = try! #require(detected.first { $0.methodName == "Computes" })
        #expect(computes.isParameterized)
        #expect(computes.inferredRunner == .xUnit)

        let creates = try! #require(detected.first { $0.methodName == "CreatesOrder" })
        #expect(creates.namespaceName == "Harbor.Api.Integration")
        #expect(creates.inferredRunner == .nUnit)
        #expect(creates.traits == ["Slow"])

        let finds = try! #require(detected.first { $0.methodName == "FindsOrder" })
        #expect(finds.isParameterized)
        #expect(finds.inferredRunner == .nUnit)

        let ships = try! #require(detected.first { $0.methodName == "Ships" })
        #expect(ships.inferredRunner == .msTest)
        #expect(ships.traits == ["Integration"])

        let shipsWithData = try! #require(detected.first { $0.methodName == "ShipsWithData" })
        #expect(shipsWithData.inferredRunner == .msTest)
        #expect(shipsWithData.isParameterized)
    }
}

@Suite("Test Explorer real-time source sync")
@MainActor
struct TestExplorerRealtimeSourceSyncTests {
    @Test("offline project source scan populates Test Explorer and Test CodeLens without backend calls")
    func offlineSourceScanPopulatesExplorerAndCodeLens() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkOfflineScan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projectDir = root.appendingPathComponent("Offline.Tests", isDirectory: true)
        let projectURL = projectDir.appendingPathComponent("Offline.Tests.csproj")
        let testsURL = projectDir.appendingPathComponent("OfflineTests.cs")
        let secondURL = projectDir.appendingPathComponent("SecondTests.cs")
        let binURL = projectDir.appendingPathComponent("bin/SkippedTests.cs")
        let objURL = projectDir.appendingPathComponent("obj/SkippedTests.cs")
        let bigURL = projectDir.appendingPathComponent("BigTests.cs")
        func write(_ text: String, to url: URL) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
            <IsTestProject>true</IsTestProject>
          </PropertyGroup>
        </Project>
        """, to: projectURL)
        let testsSource = """
        using Xunit;
        namespace Offline.Tests;
        public class OfflineTests
        {
            [Fact]
            public void ScansImmediately() { }
        }
        """
        try write(testsSource, to: testsURL)
        try write("""
        using Xunit;
        namespace Offline.Tests;
        public class SecondTests
        {
            [Test]
            public void SecondScanned() { }
        }
        """, to: secondURL)
        let skippedSource = """
        using Xunit;
        namespace Offline.Tests;
        public class SkippedTests
        {
            [Fact]
            public void SkippedInIgnoredDirectory() { }
        }
        """
        try write(skippedSource, to: binURL)
        try write(skippedSource, to: objURL)
        let bigSource = """
        using Xunit;
        namespace Offline.Tests;
        public class BigTests
        {
            [Fact]
            public void OversizedFileSkipped() { }
        }
        """
            + String(repeating: "// filler line\n", count: 120_000)
        try write(bigSource, to: bigURL)

        let document = try makeWorkbenchDocument(
            id: testsURL.path,
            fileName: "OfflineTests.cs",
            source: testsSource,
            path: testsURL.path,
            recoveryRevision: 1
        )
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let backend = FakeTestExplorerBackend()
        let controller = model.testExplorerController
        controller.bind(
            workspacePath: root.path,
            backend: backend,
            isWorkspaceTrusted: false
        )
        controller.notifyWorkspaceTargetsReady([
            DotnetTargetDescriptor(
                id: projectURL.path,
                name: "Offline.Tests",
                path: projectURL.path,
                frameworks: ["net9.0"]
            ),
        ])

        await waitUntil { controller.tree.visibleTests.count >= 2 }
        let treeTests = controller.tree.visibleTests
        #expect(treeTests.contains { $0.methodName == "ScansImmediately" })
        #expect(treeTests.contains { $0.methodName == "SecondScanned" })
        #expect(!treeTests.contains { $0.methodName == "SkippedInIgnoredDirectory" })
        #expect(!treeTests.contains { $0.methodName == "OversizedFileSkipped" })
        #expect(controller.effectiveTests.count == 2)

        model.codeLensController.refresh(in: model)
        let lenses = model.codeLensController.annotations.compactMap(\.testLens)
        let lensNames = Set(lenses.map(\.declarationName))
        #expect(lensNames.contains("ScansImmediately"))
        #expect(!lensNames.contains("SkippedInIgnoredDirectory"))
        #expect(!lensNames.contains("OversizedFileSkipped"))
        let scannedLens = try #require(lenses.first { $0.declarationName == "ScansImmediately" })
        let treeTest = try #require(treeTests.first { $0.methodName == "ScansImmediately" })
        #expect(scannedLens.testIDs == [treeTest.id])
        #expect(backend.discoveryRequests.isEmpty)
        #expect(backend.startedRunCount == 0)
    }
}
