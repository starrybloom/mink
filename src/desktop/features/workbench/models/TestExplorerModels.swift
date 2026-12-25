import Foundation

// App-facing Swift value models for Test Explorer discovery, execution, live
// outcomes, rerun selection, declaration resolution, and inline test CodeLens
// (#107–#115). These types never import the generated UniFFI module; the live
// runtime bridge converts to/from `MinkRuntime` types.

// MARK: - Core enumerations

public enum TestRunnerKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case xUnit
    case nUnit
    case msTest
    case unknown

    public var displayName: String {
        switch self {
        case .xUnit: return "xUnit"
        case .nUnit: return "NUnit"
        case .msTest: return "MSTest"
        case .unknown: return "Unknown"
        }
    }
}

public enum TestOutcomeKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case notRun
    case queued
    case running
    case passed
    case failed
    case skipped

    public var displayName: String {
        switch self {
        case .notRun: return "Not run"
        case .queued: return "Queued"
        case .running: return "Running"
        case .passed: return "Passed"
        case .failed: return "Failed"
        case .skipped: return "Skipped"
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .passed, .failed, .skipped: return true
        case .notRun, .queued, .running: return false
        }
    }
}

public enum TestDiscoveryState: String, Sendable, Equatable, Hashable, CaseIterable {
    case idle
    case discovering
    case ready
    case noTests
    case missingRuntime
    case failedStale
    case restrictedCached
    case cancelled
}

public enum TestTargetRefreshState: String, Sendable, Equatable, Hashable, CaseIterable {
    case pending
    case refreshed
    case noTests
    case notRefreshed
    case missingRuntime
    case failed
}

public enum TestRunState: String, Sendable, Equatable, Hashable, CaseIterable {
    case queued
    case running
    case completed
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: return true
        case .queued, .running: return false
        }
    }
}

public enum TestRunGroupKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case classGroup
    case projectGroup
    case allTargets
    case explicitList
    case methodGroup
}

// MARK: - Discovery

public struct TestCaseIdentity: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var projectPath: String
    public var projectName: String
    public var framework: String
    public var runner: TestRunnerKind
    public var fullyQualifiedName: String
    public var displayName: String
    public var isParameterized: Bool
    public var methodName: String
    public var className: String
    public var parameterGroupKey: String
    public var sourceFile: String?
    public var sourceLine: Int?

    public init(
        id: String,
        projectPath: String,
        projectName: String,
        framework: String,
        runner: TestRunnerKind,
        fullyQualifiedName: String,
        displayName: String,
        isParameterized: Bool = false,
        methodName: String,
        className: String,
        parameterGroupKey: String? = nil,
        sourceFile: String? = nil,
        sourceLine: Int? = nil
    ) {
        self.id = id
        self.projectPath = projectPath
        self.projectName = projectName
        self.framework = framework
        self.runner = runner
        self.fullyQualifiedName = fullyQualifiedName
        self.displayName = displayName
        self.isParameterized = isParameterized
        self.methodName = methodName
        self.className = className
        self.parameterGroupKey = parameterGroupKey
            ?? "\(projectPath)|\(framework)|\(className)|\(methodName)"
        self.sourceFile = sourceFile
        self.sourceLine = sourceLine
    }

    /// Target identity for this test's project/framework pair.
    public var targetID: String { "\(projectPath)|\(framework)" }

    /// Simple class name for display grouping.
    public var simpleClassName: String {
        className.split(separator: ".").last.map(String.init) ?? className
    }
}

public struct TestTargetStatus: Identifiable, Sendable, Equatable {
    public var projectPath: String
    public var projectName: String
    public var framework: String
    public var state: TestTargetRefreshState
    public var testCount: Int
    public var errorMessage: String?

    public var id: String { "\(projectPath)|\(framework)" }

    public init(
        projectPath: String,
        projectName: String,
        framework: String,
        state: TestTargetRefreshState = .pending,
        testCount: Int = 0,
        errorMessage: String? = nil
    ) {
        self.projectPath = projectPath
        self.projectName = projectName
        self.framework = framework
        self.state = state
        self.testCount = testCount
        self.errorMessage = errorMessage
    }
}

public struct TestDiscoveryTarget: Identifiable, Sendable, Equatable, Hashable {
    public var targetID: String
    public var projectPath: String
    public var projectName: String
    public var framework: String?

    public var id: String { "\(targetID)|\(framework ?? "")" }

    public init(
        targetID: String,
        projectPath: String,
        projectName: String,
        framework: String? = nil
    ) {
        self.targetID = targetID
        self.projectPath = projectPath
        self.projectName = projectName
        self.framework = framework
    }
}

public struct TestDiscoveryRequest: Sendable, Equatable {
    public var targets: [TestDiscoveryTarget]
    public var configuration: BuildConfiguration
    public var isAutomatic: Bool

    public init(
        targets: [TestDiscoveryTarget] = [],
        configuration: BuildConfiguration = .debug,
        isAutomatic: Bool = false
    ) {
        self.targets = targets
        self.configuration = configuration
        self.isAutomatic = isAutomatic
    }
}

public struct TestDiscoverySnapshot: Sendable, Equatable {
    public var workspacePath: String
    public var discoveryID: UInt64
    public var state: TestDiscoveryState
    public var isStale: Bool
    public var isUnverifiedCache: Bool
    public var isAutomatic: Bool
    public var completedTargets: Int
    public var totalTargets: Int
    public var executedCount: Int
    public var currentProject: String?
    public var tests: [TestCaseIdentity]
    public var lastSucceededTimestampMs: UInt64?
    public var cachedTimestampMs: UInt64?
    public var errorMessage: String?
    public var requiredRuntime: String?
    public var detectedRuntime: String?
    public var targetStatuses: [TestTargetStatus]
    public var cachedResults: [TestCaseResult]

    public init(
        workspacePath: String = "",
        discoveryID: UInt64 = 0,
        state: TestDiscoveryState = .idle,
        isStale: Bool = false,
        isUnverifiedCache: Bool = false,
        isAutomatic: Bool = false,
        completedTargets: Int = 0,
        totalTargets: Int = 0,
        executedCount: Int = 0,
        currentProject: String? = nil,
        tests: [TestCaseIdentity] = [],
        lastSucceededTimestampMs: UInt64? = nil,
        cachedTimestampMs: UInt64? = nil,
        errorMessage: String? = nil,
        requiredRuntime: String? = nil,
        detectedRuntime: String? = nil,
        targetStatuses: [TestTargetStatus] = [],
        cachedResults: [TestCaseResult] = []
    ) {
        self.workspacePath = workspacePath
        self.discoveryID = discoveryID
        self.state = state
        self.isStale = isStale
        self.isUnverifiedCache = isUnverifiedCache
        self.isAutomatic = isAutomatic
        self.completedTargets = completedTargets
        self.totalTargets = totalTargets
        self.executedCount = executedCount
        self.currentProject = currentProject
        self.tests = tests
        self.lastSucceededTimestampMs = lastSucceededTimestampMs
        self.cachedTimestampMs = cachedTimestampMs
        self.errorMessage = errorMessage
        self.requiredRuntime = requiredRuntime
        self.detectedRuntime = detectedRuntime
        self.targetStatuses = targetStatuses
        self.cachedResults = cachedResults
    }

    public var isCached: Bool {
        isUnverifiedCache || cachedTimestampMs != nil || state == .restrictedCached
    }

    public var progressFraction: Double {
        guard totalTargets > 0 else { return 0 }
        return min(1, max(0, Double(completedTargets) / Double(totalTargets)))
    }
}

public struct TestDiscoveryStartResult: Sendable, Equatable {
    public var started: Bool
    public var discoveryID: UInt64
    public var snapshot: TestDiscoverySnapshot?
    public var rejectionReason: String?

    public init(
        started: Bool = false,
        discoveryID: UInt64 = 0,
        snapshot: TestDiscoverySnapshot? = nil,
        rejectionReason: String? = nil
    ) {
        self.started = started
        self.discoveryID = discoveryID
        self.snapshot = snapshot
        self.rejectionReason = rejectionReason
    }
}

// MARK: - Runs and outcomes

public struct TestStackFrame: Identifiable, Sendable, Equatable, Hashable {
    public var filePath: String?
    public var fileName: String?
    public var line: Int?
    public var symbol: String

    public var id: String {
        "\(filePath ?? fileName ?? "")|\(line ?? 0)|\(symbol)"
    }

    public init(
        filePath: String? = nil,
        fileName: String? = nil,
        line: Int? = nil,
        symbol: String = ""
    ) {
        self.filePath = filePath
        self.fileName = fileName
        self.line = line
        self.symbol = symbol
    }

    public var displayLocation: String {
        let name = fileName
            ?? filePath.map { ($0 as NSString).lastPathComponent }
            ?? symbol
        if let line, !name.isEmpty {
            return "\(name):\(line)"
        }
        return name
    }
}

public struct TestCaseResult: Sendable, Equatable {
    public var workspacePath: String
    public var runID: UInt64
    public var testID: String
    public var projectPath: String
    public var projectName: String
    public var framework: String
    public var runner: TestRunnerKind
    public var fullyQualifiedName: String
    public var displayName: String
    public var className: String
    public var methodName: String
    public var outcome: TestOutcomeKind
    public var durationMs: UInt64?
    public var errorMessage: String?
    public var expected: String?
    public var actual: String?
    public var stdout: String?
    public var stderr: String?
    public var skipReason: String?
    public var stackFrames: [TestStackFrame]
    public var timestampMs: UInt64

    public init(
        workspacePath: String = "",
        runID: UInt64 = 0,
        testID: String = "",
        projectPath: String = "",
        projectName: String = "",
        framework: String = "",
        runner: TestRunnerKind = .unknown,
        fullyQualifiedName: String = "",
        displayName: String = "",
        className: String = "",
        methodName: String = "",
        outcome: TestOutcomeKind = .notRun,
        durationMs: UInt64? = nil,
        errorMessage: String? = nil,
        expected: String? = nil,
        actual: String? = nil,
        stdout: String? = nil,
        stderr: String? = nil,
        skipReason: String? = nil,
        stackFrames: [TestStackFrame] = [],
        timestampMs: UInt64 = 0
    ) {
        self.workspacePath = workspacePath
        self.runID = runID
        self.testID = testID
        self.projectPath = projectPath
        self.projectName = projectName
        self.framework = framework
        self.runner = runner
        self.fullyQualifiedName = fullyQualifiedName
        self.displayName = displayName
        self.className = className
        self.methodName = methodName
        self.outcome = outcome
        self.durationMs = durationMs
        self.errorMessage = errorMessage
        self.expected = expected
        self.actual = actual
        self.stdout = stdout
        self.stderr = stderr
        self.skipReason = skipReason
        self.stackFrames = stackFrames
        self.timestampMs = timestampMs
    }

    public var isTerminalOutcome: Bool { outcome.isTerminal }

    public var hasOutput: Bool {
        !(stdout?.isEmpty ?? true) || !(stderr?.isEmpty ?? true)
    }

    public var outputText: String {
        [stdout, stderr]
            .compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            .joined(separator: "\n")
    }
}

public struct TestRunSnapshot: Sendable, Equatable {
    public var workspacePath: String
    public var runID: UInt64
    public var state: TestRunState
    public var groupKind: TestRunGroupKind
    public var scopeLabel: String
    public var results: [TestCaseResult]
    public var passedCount: Int
    public var failedCount: Int
    public var skippedCount: Int
    public var runningCount: Int
    public var queuedCount: Int
    public var notRunCount: Int
    public var startedAtMs: UInt64
    public var finishedAtMs: UInt64?
    public var durationMs: UInt64
    public var message: String?

    public init(
        workspacePath: String = "",
        runID: UInt64 = 0,
        state: TestRunState = .queued,
        groupKind: TestRunGroupKind = .explicitList,
        scopeLabel: String = "",
        results: [TestCaseResult] = [],
        passedCount: Int = 0,
        failedCount: Int = 0,
        skippedCount: Int = 0,
        runningCount: Int = 0,
        queuedCount: Int = 0,
        notRunCount: Int = 0,
        startedAtMs: UInt64 = 0,
        finishedAtMs: UInt64? = nil,
        durationMs: UInt64 = 0,
        message: String? = nil
    ) {
        self.workspacePath = workspacePath
        self.runID = runID
        self.state = state
        self.groupKind = groupKind
        self.scopeLabel = scopeLabel
        self.results = results
        self.passedCount = passedCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
        self.runningCount = runningCount
        self.queuedCount = queuedCount
        self.notRunCount = notRunCount
        self.startedAtMs = startedAtMs
        self.finishedAtMs = finishedAtMs
        self.durationMs = durationMs
        self.message = message
    }

    public var isTerminal: Bool { state.isTerminal }

    public var completedCount: Int {
        passedCount + failedCount + skippedCount
    }
}

public struct TestRunAmbiguity: Sendable, Equatable {
    public var selectedTestID: String
    public var selectedDisplayName: String
    public var methodName: String
    public var runner: TestRunnerKind
    public var matchingTestIDs: [String]
    public var matchingDisplayNames: [String]
    public var explanation: String

    public init(
        selectedTestID: String,
        selectedDisplayName: String,
        methodName: String,
        runner: TestRunnerKind,
        matchingTestIDs: [String],
        matchingDisplayNames: [String],
        explanation: String
    ) {
        self.selectedTestID = selectedTestID
        self.selectedDisplayName = selectedDisplayName
        self.methodName = methodName
        self.runner = runner
        self.matchingTestIDs = matchingTestIDs
        self.matchingDisplayNames = matchingDisplayNames
        self.explanation = explanation
    }
}

public struct TestRunStartResult: Sendable, Equatable {
    public var started: Bool
    public var runID: UInt64
    public var snapshot: TestRunSnapshot?
    public var rejectionReason: String?
    public var ambiguity: TestRunAmbiguity?
    public var unavailableTestIDs: [String]
    public var unavailableDisplayNames: [String]

    public init(
        started: Bool = false,
        runID: UInt64 = 0,
        snapshot: TestRunSnapshot? = nil,
        rejectionReason: String? = nil,
        ambiguity: TestRunAmbiguity? = nil,
        unavailableTestIDs: [String] = [],
        unavailableDisplayNames: [String] = []
    ) {
        self.started = started
        self.runID = runID
        self.snapshot = snapshot
        self.rejectionReason = rejectionReason
        self.ambiguity = ambiguity
        self.unavailableTestIDs = unavailableTestIDs
        self.unavailableDisplayNames = unavailableDisplayNames
    }
}

public struct TestRunSingleRequest: Sendable, Equatable {
    public var testID: String
    public var configuration: BuildConfiguration
    public var allowBroadenedParameterizedRun: Bool

    public init(
        testID: String,
        configuration: BuildConfiguration = .debug,
        allowBroadenedParameterizedRun: Bool = false
    ) {
        self.testID = testID
        self.configuration = configuration
        self.allowBroadenedParameterizedRun = allowBroadenedParameterizedRun
    }
}

public struct TestRunGroupRequest: Sendable, Equatable {
    public var kind: TestRunGroupKind
    public var projectPath: String?
    public var framework: String?
    public var className: String?
    public var methodName: String?
    public var testIDs: [String]
    public var configuration: BuildConfiguration

    public init(
        kind: TestRunGroupKind,
        projectPath: String? = nil,
        framework: String? = nil,
        className: String? = nil,
        methodName: String? = nil,
        testIDs: [String] = [],
        configuration: BuildConfiguration = .debug
    ) {
        self.kind = kind
        self.projectPath = projectPath
        self.framework = framework
        self.className = className
        self.methodName = methodName
        self.testIDs = testIDs
        self.configuration = configuration
    }
}

public struct TestRerunFailedRequest: Sendable, Equatable {
    public var projectPath: String?
    public var framework: String?
    public var className: String?
    public var visibleTestIDs: [String]
    public var configuration: BuildConfiguration

    public init(
        projectPath: String? = nil,
        framework: String? = nil,
        className: String? = nil,
        visibleTestIDs: [String] = [],
        configuration: BuildConfiguration = .debug
    ) {
        self.projectPath = projectPath
        self.framework = framework
        self.className = className
        self.visibleTestIDs = visibleTestIDs
        self.configuration = configuration
    }
}

// MARK: - Disappeared failed tests (#113)

public struct TestUnavailableItem: Identifiable, Sendable, Equatable {
    public let testID: String
    public let displayName: String
    public let reason: String?

    public var id: String { testID }
    public var title: String { displayName }
    public var statusText: String { "Unavailable" }
    public var isUnavailable: Bool { true }

    public init(testID: String, displayName: String, reason: String? = nil) {
        self.testID = testID
        self.displayName = displayName
        self.reason = reason
    }
}

// MARK: - Declaration resolution (#114)

public enum TestDeclarationResolutionState: String, Sendable, Equatable, Hashable, CaseIterable {
    case resolved
    case ambiguous
    case missing
}

public struct TestDeclarationCandidate: Identifiable, Sendable, Equatable, Hashable {
    public var filePath: String
    public var displayLocation: String
    public var line: Int
    public var column: Int
    public var signature: String
    public var previewLines: [String]

    public var id: String { "\(filePath)|\(line)|\(column)" }

    public init(
        filePath: String,
        displayLocation: String,
        line: Int,
        column: Int,
        signature: String,
        previewLines: [String] = []
    ) {
        self.filePath = filePath
        self.displayLocation = displayLocation
        self.line = line
        self.column = column
        self.signature = signature
        self.previewLines = previewLines
    }
}

public struct TestDeclarationResolution: Sendable, Equatable {
    public var testID: String
    public var state: TestDeclarationResolutionState
    public var candidates: [TestDeclarationCandidate]
    public var reason: String?

    public init(
        testID: String,
        state: TestDeclarationResolutionState = .missing,
        candidates: [TestDeclarationCandidate] = [],
        reason: String? = nil
    ) {
        self.testID = testID
        self.state = state
        self.candidates = candidates
        self.reason = reason
    }

    public var primaryCandidate: TestDeclarationCandidate? {
        state == .resolved ? candidates.first : nil
    }
}

public struct TestDeclarationChooserState: Identifiable, Sendable, Equatable {
    public let id: String
    public let testID: String
    public let testDisplayName: String
    public let methodName: String
    public let title: String
    public let reason: String?
    public let candidates: [TestDeclarationCandidate]

    public init(
        testID: String,
        testDisplayName: String? = nil,
        methodName: String? = nil,
        candidates: [TestDeclarationCandidate],
        reason: String? = nil
    ) {
        let resolvedDisplay = (testDisplayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedMethod = (methodName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let methodLabel = !resolvedMethod.isEmpty
            ? resolvedMethod
            : (!resolvedDisplay.isEmpty ? resolvedDisplay : testID)
        self.id = testID
        self.testID = testID
        self.testDisplayName = resolvedDisplay.isEmpty ? methodLabel : resolvedDisplay
        self.methodName = methodLabel
        self.title = "Open Declaration · \(methodLabel)"
        self.reason = reason
        self.candidates = candidates
    }
}

public struct TestMissingSourceNotice: Identifiable, Sendable, Equatable {
    public let id: String
    public let testID: String
    public let testDisplayName: String
    public let title: String
    public let explanation: String

    public var message: String { explanation }

    public init(
        testID: String,
        testDisplayName: String,
        explanation: String,
        title: String = "Source unavailable"
    ) {
        self.id = testID
        self.testID = testID
        self.testDisplayName = testDisplayName
        self.title = title
        self.explanation = explanation
    }
}

// MARK: - Grouping and failure tabs

public enum TestGroupingMode: String, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case projectFrameworkClass = "Project / Framework / Class"
    case projectClass = "Project / Class"
    case outcome = "Outcome"

    public var id: String { rawValue }
    public var title: String { rawValue }
    public var displayName: String { rawValue }
}

public enum TestFailureDetailTab: String, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case failure
    case output
    case stackTrace

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .failure: return "Failure"
        case .output: return "Output"
        case .stackTrace: return "Stack Trace"
        }
    }
}

// MARK: - Target descriptor

public struct DotnetTargetDescriptor: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let path: String
    public let kind: BuildRunTargetKind
    public let frameworks: [String]
    public let isTestProject: Bool
    public let framework: String?

    public init(
        id: String? = nil,
        name: String,
        path: String,
        kind: BuildRunTargetKind = .project,
        frameworks: [String] = [],
        isTestProject: Bool = true,
        framework: String? = nil
    ) {
        self.id = id ?? path
        self.name = name
        self.path = path
        self.kind = kind
        self.frameworks = frameworks
        self.isTestProject = isTestProject
        self.framework = framework
    }
}

// MARK: - Inline test CodeLens (#115)

public enum InlineTestLensKind: Sendable, Equatable, Hashable {
    case classGroup(className: String, testIDs: [String])
    case singleTest(testID: String)
    case theoryMethod(methodName: String, testIDs: [String])

    public var testIDs: [String] {
        switch self {
        case .classGroup(_, let testIDs), .theoryMethod(_, let testIDs):
            return testIDs
        case .singleTest(let testID):
            return [testID]
        }
    }

    public var className: String? {
        if case .classGroup(let className, _) = self { return className }
        return nil
    }

    public var methodName: String? {
        switch self {
        case .theoryMethod(let methodName, _): return methodName
        case .singleTest: return nil
        case .classGroup: return nil
        }
    }

    public var isGroup: Bool {
        switch self {
        case .classGroup, .theoryMethod: return true
        case .singleTest: return false
        }
    }

    public var declarationName: String {
        switch self {
        case .classGroup(let className, _): return className
        case .singleTest(let testID): return testID
        case .theoryMethod(let methodName, _): return methodName
        }
    }
}

public enum InlineTestLensState: Sendable, Equatable, Hashable {
    case notRun
    case queued
    case running(elapsedMs: UInt64?)
    case passed(durationMs: UInt64?)
    case failed(durationMs: UInt64?, message: String?)
    case skipped(reason: String?)
    case mixed(passed: Int, failed: Int, skipped: Int, running: Int, total: Int)

    public var isActive: Bool {
        switch self {
        case .queued, .running:
            return true
        case .mixed(_, _, _, let running, _):
            return running > 0
        case .notRun, .passed, .failed, .skipped:
            return false
        }
    }

    public var statusText: String {
        switch self {
        case .notRun:
            return "Not run"
        case .queued:
            return "Queued"
        case .running(let elapsedMs):
            if let elapsedMs { return "Running (\(elapsedMs) ms)" }
            return "Running"
        case .passed(let durationMs):
            if let durationMs { return "Passed (\(durationMs) ms)" }
            return "Passed"
        case .failed(let durationMs, _):
            if let durationMs { return "Failed (\(durationMs) ms)" }
            return "Failed"
        case .skipped(let reason):
            let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return "Skipped (\(trimmed))" }
            return "Skipped"
        case .mixed(let passed, let failed, let skipped, let running, let total):
            let noun = total == 1 ? "test" : "tests"
            if failed > 0 || passed > 0 {
                var parts: [String] = []
                if failed > 0 { parts.append("\(failed) failed") }
                if passed > 0 { parts.append("\(passed) passed") }
                return "\(parts.joined(separator: ", ")) (\(total) \(noun))"
            }
            if running > 0 {
                return "Running (\(total) \(noun))"
            }
            if skipped > 0 {
                return "Skipped (\(total) \(noun))"
            }
            return "Not run"
        }
    }

    public func actionTitle(for kind: InlineTestLensKind) -> String {
        if isActive { return "Cancel" }
        return kind.isGroup ? "Run all" : "Run"
    }
}

public struct InlineTestLens: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let declarationLine: Int
    public let projectPath: String
    public let framework: String
    public let kind: InlineTestLensKind
    public let state: InlineTestLensState
    public let statusText: String
    public let actionTitle: String
    public let declarationName: String

    public init(
        id: String,
        declarationLine: Int,
        projectPath: String,
        framework: String,
        kind: InlineTestLensKind,
        state: InlineTestLensState,
        statusText: String? = nil,
        actionTitle: String? = nil,
        declarationName: String? = nil
    ) {
        self.id = id
        self.declarationLine = max(0, declarationLine)
        self.projectPath = projectPath
        self.framework = framework
        self.kind = kind
        self.state = state
        self.statusText = statusText ?? state.statusText
        self.actionTitle = actionTitle ?? state.actionTitle(for: kind)
        self.declarationName = declarationName ?? kind.declarationName
    }

    public var testIDs: [String] { kind.testIDs }
    public var className: String? { kind.className }
    public var methodName: String? { kind.methodName }
    public var isRunning: Bool { state.isActive }
}

// MARK: - Test Explorer tree projection (#108)

public struct TestExplorerCounts: Sendable, Equatable, Hashable {
    public var visibleCount: Int
    public var passedCount: Int
    public var failedCount: Int
    public var skippedCount: Int
    public var runningCount: Int
    public var queuedCount: Int
    public var notRunCount: Int

    public static let zero = TestExplorerCounts()

    public init(
        visibleCount: Int = 0,
        passedCount: Int = 0,
        failedCount: Int = 0,
        skippedCount: Int = 0,
        runningCount: Int = 0,
        queuedCount: Int = 0,
        notRunCount: Int = 0
    ) {
        self.visibleCount = visibleCount
        self.passedCount = passedCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
        self.runningCount = runningCount
        self.queuedCount = queuedCount
        self.notRunCount = notRunCount
    }

    public var failureCount: Int { failedCount }

    public mutating func add(_ other: TestExplorerCounts) {
        visibleCount += other.visibleCount
        passedCount += other.passedCount
        failedCount += other.failedCount
        skippedCount += other.skippedCount
        runningCount += other.runningCount
        queuedCount += other.queuedCount
        notRunCount += other.notRunCount
    }

    public mutating func add(outcome: TestOutcomeKind) {
        visibleCount += 1
        switch outcome {
        case .notRun: notRunCount += 1
        case .queued: queuedCount += 1
        case .running: runningCount += 1
        case .passed: passedCount += 1
        case .failed: failedCount += 1
        case .skipped: skippedCount += 1
        }
    }

    public static func + (lhs: TestExplorerCounts, rhs: TestExplorerCounts) -> TestExplorerCounts {
        var result = lhs
        result.add(rhs)
        return result
    }

    public static func summarizing(outcomes: some Sequence<TestOutcomeKind>) -> TestExplorerCounts {
        var counts = TestExplorerCounts()
        for outcome in outcomes { counts.add(outcome: outcome) }
        return counts
    }
}

public enum TestExplorerNodeKind: String, Sendable, Equatable, Hashable {
    case project
    case framework
    case classGroup
    case theoryMethod
    case test
    case outcomeGroup
    case showMoreClasses
    case showMoreTests
}

public struct TestExplorerHighlightSegment: Sendable, Equatable, Hashable {
    public let text: String
    public let isMatch: Bool

    public init(text: String, isMatch: Bool) {
        self.text = text
        self.isMatch = isMatch
    }
}

public struct TestExplorerNode: Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: TestExplorerNodeKind
    public let title: String
    public let subtitle: String?
    public let children: [TestExplorerNode]
    public let counts: TestExplorerCounts
    public let test: TestCaseIdentity?
    public let result: TestCaseResult?
    public let testID: String?
    public let projectPath: String?
    public let projectName: String?
    public let framework: String?
    public let className: String?
    public let methodName: String?
    public let runner: TestRunnerKind?
    public let highlightRanges: [Range<String.Index>]
    public let isExpanded: Bool
    public let remainingCount: Int?
    public let parentID: String?

    public init(
        id: String,
        kind: TestExplorerNodeKind,
        title: String,
        subtitle: String? = nil,
        children: [TestExplorerNode] = [],
        counts: TestExplorerCounts = .zero,
        test: TestCaseIdentity? = nil,
        result: TestCaseResult? = nil,
        testID: String? = nil,
        projectPath: String? = nil,
        projectName: String? = nil,
        framework: String? = nil,
        className: String? = nil,
        methodName: String? = nil,
        runner: TestRunnerKind? = nil,
        highlightRanges: [Range<String.Index>] = [],
        isExpanded: Bool = false,
        remainingCount: Int? = nil,
        parentID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.children = children
        self.counts = counts
        self.test = test
        self.result = result
        self.testID = testID ?? test?.id
        self.projectPath = projectPath
        self.projectName = projectName
        self.framework = framework
        self.className = className
        self.methodName = methodName
        self.runner = runner
        self.highlightRanges = highlightRanges
        self.isExpanded = isExpanded
        self.remainingCount = remainingCount
        self.parentID = parentID
    }

    public var visibleCount: Int { counts.visibleCount }
    public var passedCount: Int { counts.passedCount }
    public var failedCount: Int { counts.failedCount }
    public var skippedCount: Int { counts.skippedCount }
    public var runningCount: Int { counts.runningCount }
    public var queuedCount: Int { counts.queuedCount }
    public var notRunCount: Int { counts.notRunCount }
    public var failureCount: Int { counts.failedCount }
    public var matchRanges: [Range<String.Index>] { highlightRanges }
    public var highlightedRanges: [Range<String.Index>] { highlightRanges }
    public var hasChildren: Bool { !children.isEmpty }

    public var outcome: TestOutcomeKind? {
        guard kind == .test else { return nil }
        return result?.outcome ?? .notRun
    }

    public var durationMs: UInt64? { result?.durationMs }

    public var highlightSegments: [TestExplorerHighlightSegment] {
        guard !title.isEmpty else { return [] }
        guard !highlightRanges.isEmpty else {
            return [TestExplorerHighlightSegment(text: title, isMatch: false)]
        }
        var segments: [TestExplorerHighlightSegment] = []
        var cursor = title.startIndex
        for range in highlightRanges where range.lowerBound >= cursor {
            if cursor < range.lowerBound {
                segments.append(
                    TestExplorerHighlightSegment(
                        text: String(title[cursor..<range.lowerBound]),
                        isMatch: false
                    )
                )
            }
            segments.append(
                TestExplorerHighlightSegment(
                    text: String(title[range]),
                    isMatch: true
                )
            )
            cursor = range.upperBound
        }
        if cursor < title.endIndex {
            segments.append(
                TestExplorerHighlightSegment(
                    text: String(title[cursor..<title.endIndex]),
                    isMatch: false
                )
            )
        }
        return segments
    }
}

public struct TestExplorerSummary: Sendable, Equatable {
    public let counts: TestExplorerCounts
    public let totalDiscoveredCount: Int
    public let isFiltered: Bool
    public let query: String
    public let selectedTargetID: String?
    public let groupingMode: TestGroupingMode

    public init(
        counts: TestExplorerCounts = .zero,
        totalDiscoveredCount: Int = 0,
        isFiltered: Bool = false,
        query: String = "",
        selectedTargetID: String? = nil,
        groupingMode: TestGroupingMode = .projectFrameworkClass
    ) {
        self.counts = counts
        self.totalDiscoveredCount = totalDiscoveredCount
        self.isFiltered = isFiltered
        self.query = query
        self.selectedTargetID = selectedTargetID
        self.groupingMode = groupingMode
    }

    public var visibleCount: Int { counts.visibleCount }
    public var passedCount: Int { counts.passedCount }
    public var failedCount: Int { counts.failedCount }
    public var skippedCount: Int { counts.skippedCount }
    public var runningCount: Int { counts.runningCount }
    public var queuedCount: Int { counts.queuedCount }
    public var notRunCount: Int { counts.notRunCount }
    public var failureCount: Int { counts.failedCount }
    public var totalTestCount: Int { counts.visibleCount }
}

public struct TestExplorerRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let node: TestExplorerNode
    public let depth: Int

    public init(node: TestExplorerNode, depth: Int) {
        self.id = node.id
        self.node = node
        self.depth = depth
    }

    public var hasChildren: Bool { !node.children.isEmpty }
    public var isExpanded: Bool { node.isExpanded }
}

public struct TestExplorerTree: Sendable, Equatable {
    public let roots: [TestExplorerNode]
    public let rows: [TestExplorerRow]
    public let summary: TestExplorerSummary
    public let visibleTests: [TestCaseIdentity]
    public let groupingMode: TestGroupingMode
    public let searchQuery: String

    public init(
        roots: [TestExplorerNode] = [],
        rows: [TestExplorerRow] = [],
        summary: TestExplorerSummary = TestExplorerSummary(),
        visibleTests: [TestCaseIdentity] = [],
        groupingMode: TestGroupingMode = .projectFrameworkClass,
        searchQuery: String = ""
    ) {
        self.roots = roots
        self.rows = rows
        self.summary = summary
        self.visibleTests = visibleTests
        self.groupingMode = groupingMode
        self.searchQuery = searchQuery
    }

    public var visibleTestIDs: [String] { visibleTests.map(\.id) }
    public var isEmpty: Bool { rows.isEmpty }
}

// MARK: - Tree builder (#108)

public struct TestExplorerTreeBuilder: Sendable, Equatable {
    public static let defaultClassBatchSize = 50
    public static let defaultTestBatchSize = 50

    public let classBatchSize: Int
    public let testBatchSize: Int

    public init(
        classBatchSize: Int = TestExplorerTreeBuilder.defaultClassBatchSize,
        testBatchSize: Int = TestExplorerTreeBuilder.defaultTestBatchSize
    ) {
        self.classBatchSize = max(1, classBatchSize)
        self.testBatchSize = max(1, testBatchSize)
    }

    public func build(
        tests: [TestCaseIdentity],
        resultsByTestID: [String: TestCaseResult] = [:],
        groupingMode: TestGroupingMode = .projectFrameworkClass,
        selectedTargetID: String? = nil,
        targets: [DotnetTargetDescriptor] = [],
        searchQuery: String = "",
        expandedNodeIDs: Set<String> = [],
        extraTestBatchesByNodeID: [String: Int] = [:],
        extraClassBatchesByNodeID: [String: Int] = [:]
    ) -> TestExplorerTree {
        var seen = Set<String>()
        var uniqueTests: [TestCaseIdentity] = []
        uniqueTests.reserveCapacity(tests.count)
        for test in tests where seen.insert(test.id).inserted {
            uniqueTests.append(test)
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmedQuery
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let selectedDescriptor = targets.first { $0.id == selectedTargetID }

        var visible: [VisibleRecord] = []
        visible.reserveCapacity(uniqueTests.count)
        var summaryCounts = TestExplorerCounts()
        for test in uniqueTests {
            guard Self.matchesTarget(
                test,
                selectedTargetID: selectedTargetID,
                descriptor: selectedDescriptor
            ) else { continue }
            guard Self.matchesSearch(test, tokens: tokens) else { continue }
            let result = resultsByTestID[test.id]
            let outcome = result?.outcome ?? .notRun
            visible.append(VisibleRecord(identity: test, result: result, outcome: outcome))
            summaryCounts.add(outcome: outcome)
        }

        let autoExpandMatches = !tokens.isEmpty
        let mutables: [MutableTreeNode]
        switch groupingMode {
        case .projectFrameworkClass:
            mutables = Self.buildByProjectFrameworkClass(visible)
        case .projectClass:
            mutables = Self.buildByProjectClass(visible)
        case .outcome:
            mutables = Self.buildByOutcome(visible)
        }
        for root in mutables {
            Self.finalizeCounts(root)
        }

        let context = ConversionContext(
            builder: self,
            groupingMode: groupingMode,
            tokens: tokens,
            expandedNodeIDs: expandedNodeIDs,
            autoExpandMatches: autoExpandMatches,
            extraTestBatchesByNodeID: extraTestBatchesByNodeID,
            extraClassBatchesByNodeID: extraClassBatchesByNodeID
        )
        let roots = mutables.map { context.convert($0, parentID: nil) }

        var rows: [TestExplorerRow] = []
        func appendRows(_ node: TestExplorerNode, depth: Int) {
            rows.append(TestExplorerRow(node: node, depth: depth))
            guard node.isExpanded, !node.children.isEmpty else { return }
            for child in node.children {
                appendRows(child, depth: depth + 1)
            }
        }
        for root in roots {
            appendRows(root, depth: 0)
        }

        let summary = TestExplorerSummary(
            counts: summaryCounts,
            totalDiscoveredCount: uniqueTests.count,
            isFiltered: selectedTargetID != nil || !tokens.isEmpty,
            query: trimmedQuery,
            selectedTargetID: selectedTargetID,
            groupingMode: groupingMode
        )
        return TestExplorerTree(
            roots: roots,
            rows: rows,
            summary: summary,
            visibleTests: visible.map(\.identity),
            groupingMode: groupingMode,
            searchQuery: trimmedQuery
        )
    }

    /// Stable group IDs that the tree builder creates for the current tests.
    /// Used by the controller to auto-expand newly discovered groups without
    /// re-expanding groups the user previously collapsed.
    public static func groupNodeIDs(
        tests: [TestCaseIdentity],
        groupingMode: TestGroupingMode
    ) -> Set<String> {
        var ids = Set<String>()
        switch groupingMode {
        case .projectFrameworkClass:
            let byProject = Dictionary(grouping: tests, by: \.projectPath)
            for (projectPath, projectTests) in byProject {
                ids.insert(projectNodeID(projectPath))
                let byFramework = Dictionary(grouping: projectTests, by: \.framework)
                for (framework, frameworkTests) in byFramework {
                    ids.insert(frameworkNodeID(projectPath: projectPath, framework: framework))
                    let byClass = Dictionary(grouping: frameworkTests, by: \.className)
                    for (className, classTests) in byClass {
                        ids.insert(classNodeID(
                            projectPath: projectPath,
                            framework: framework,
                            className: className
                        ))
                        addMethodNodeIDs(
                            classTests,
                            to: &ids,
                            methodID: { methodName in
                                methodNodeID(
                                    projectPath: projectPath,
                                    framework: framework,
                                    className: className,
                                    methodName: methodName
                                )
                            }
                        )
                    }
                }
            }
        case .projectClass:
            let byProject = Dictionary(grouping: tests, by: \.projectPath)
            for (projectPath, projectTests) in byProject {
                ids.insert(projectNodeID(projectPath))
                let byClass = Dictionary(grouping: projectTests, by: \.className)
                for (className, classTests) in byClass {
                    ids.insert(projectClassNodeID(projectPath: projectPath, className: className))
                    addMethodNodeIDs(
                        classTests,
                        to: &ids,
                        methodID: { methodName in
                            projectClassMethodNodeID(
                                projectPath: projectPath,
                                className: className,
                                methodName: methodName
                            )
                        }
                    )
                }
            }
        case .outcome:
            // Outcome buckets can hold any discovered test as results change,
            // so include every outcome bucket up front.
            for outcome in TestOutcomeKind.allCases {
                ids.insert(outcomeNodeID(outcome))
            }
            for test in tests {
                for outcome in TestOutcomeKind.allCases {
                    ids.insert(outcomeProjectNodeID(outcome, projectPath: test.projectPath))
                    ids.insert(outcomeClassNodeID(
                        outcome,
                        projectPath: test.projectPath,
                        className: test.className
                    ))
                }
            }
            let byProject = Dictionary(grouping: tests, by: \.projectPath)
            for (projectPath, projectTests) in byProject {
                let byClass = Dictionary(grouping: projectTests, by: \.className)
                for (className, classTests) in byClass {
                    let byMethod = Dictionary(grouping: classTests, by: \.methodName)
                    for outcome in TestOutcomeKind.allCases {
                        for (methodName, methodTests) in byMethod where methodTests.count > 1 {
                            ids.insert(outcomeMethodNodeID(
                                outcome,
                                projectPath: projectPath,
                                className: className,
                                methodName: methodName
                            ))
                        }
                    }
                }
            }
        }
        return ids
    }

    // MARK: - Stable node IDs

    static func projectNodeID(_ projectPath: String) -> String {
        "project|\(projectPath)"
    }

    static func frameworkNodeID(projectPath: String, framework: String) -> String {
        "framework|\(projectPath)|\(framework)"
    }

    static func classNodeID(projectPath: String, framework: String, className: String) -> String {
        "class|\(projectPath)|\(framework)|\(className)"
    }

    static func methodNodeID(
        projectPath: String,
        framework: String,
        className: String,
        methodName: String
    ) -> String {
        "method|\(projectPath)|\(framework)|\(className)|\(methodName)"
    }

    static func projectClassNodeID(projectPath: String, className: String) -> String {
        "projectClass|class|\(projectPath)|\(className)"
    }

    static func projectClassMethodNodeID(
        projectPath: String,
        className: String,
        methodName: String
    ) -> String {
        "projectClass|method|\(projectPath)|\(className)|\(methodName)"
    }

    static func outcomeNodeID(_ outcome: TestOutcomeKind) -> String {
        "outcome|\(outcome.rawValue)"
    }

    static func outcomeProjectNodeID(_ outcome: TestOutcomeKind, projectPath: String) -> String {
        "outcome|\(outcome.rawValue)|project|\(projectPath)"
    }

    static func outcomeClassNodeID(
        _ outcome: TestOutcomeKind,
        projectPath: String,
        className: String
    ) -> String {
        "outcome|\(outcome.rawValue)|class|\(projectPath)|\(className)"
    }

    static func outcomeMethodNodeID(
        _ outcome: TestOutcomeKind,
        projectPath: String,
        className: String,
        methodName: String
    ) -> String {
        "outcome|\(outcome.rawValue)|method|\(projectPath)|\(className)|\(methodName)"
    }

    static func showMoreTestsNodeID(parentID: String) -> String {
        "showMoreTests|\(parentID)"
    }

    static func showMoreClassesNodeID(parentID: String) -> String {
        "showMoreClasses|\(parentID)"
    }

    // MARK: - Matching

    static func matchesTarget(
        _ test: TestCaseIdentity,
        selectedTargetID: String?,
        descriptor: DotnetTargetDescriptor?
    ) -> Bool {
        guard let selectedTargetID else { return true }
        if let descriptor {
            guard DiagnosticTargetIdentity.pathsMatch(test.projectPath, descriptor.path) else {
                return false
            }
            if let framework = descriptor.framework, !framework.isEmpty {
                return test.framework == framework
            }
            return true
        }
        if test.projectPath == selectedTargetID { return true }
        if selectedTargetID.contains("/") || selectedTargetID.hasSuffix(".csproj") {
            return DiagnosticTargetIdentity.pathsMatch(test.projectPath, selectedTargetID)
        }
        return false
    }

    static func matchesSearch(_ test: TestCaseIdentity, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let searchable = [
            test.displayName,
            test.methodName,
            test.className,
            test.projectName,
            test.framework,
            test.runner.displayName,
            test.fullyQualifiedName,
        ].joined(separator: " ").lowercased()
        return tokens.allSatisfy { searchable.contains($0) }
    }

    static func highlightRanges(in title: String, tokens: [String]) -> [Range<String.Index>] {
        guard !title.isEmpty, !tokens.isEmpty else { return [] }
        var found: [Range<String.Index>] = []
        for token in tokens where !token.isEmpty {
            var searchStart = title.startIndex
            while searchStart < title.endIndex,
                  let range = title.range(
                    of: token,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchStart..<title.endIndex
                  ) {
                found.append(range)
                if range.upperBound > range.lowerBound {
                    searchStart = range.upperBound
                } else {
                    searchStart = title.index(after: range.lowerBound)
                }
            }
        }
        guard !found.isEmpty else { return [] }
        found.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in found {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    // MARK: - Build internals

    private static func addMethodNodeIDs(
        _ classTests: [TestCaseIdentity],
        to ids: inout Set<String>,
        methodID: (String) -> String
    ) {
        let byMethod = Dictionary(grouping: classTests, by: \.methodName)
        for (methodName, methodTests) in byMethod where methodTests.count > 1 {
            ids.insert(methodID(methodName))
        }
    }

    private struct VisibleRecord {
        let identity: TestCaseIdentity
        let result: TestCaseResult?
        let outcome: TestOutcomeKind
    }

    private final class MutableTreeNode {
        let id: String
        let kind: TestExplorerNodeKind
        let title: String
        let subtitle: String?
        let test: TestCaseIdentity?
        let result: TestCaseResult?
        let projectPath: String?
        let projectName: String?
        let framework: String?
        let className: String?
        let methodName: String?
        let runner: TestRunnerKind?
        var children: [MutableTreeNode] = []
        var counts: TestExplorerCounts = .zero

        init(
            id: String,
            kind: TestExplorerNodeKind,
            title: String,
            subtitle: String? = nil,
            test: TestCaseIdentity? = nil,
            result: TestCaseResult? = nil,
            projectPath: String? = nil,
            projectName: String? = nil,
            framework: String? = nil,
            className: String? = nil,
            methodName: String? = nil,
            runner: TestRunnerKind? = nil
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.subtitle = subtitle
            self.test = test
            self.result = result
            self.projectPath = projectPath
            self.projectName = projectName
            self.framework = framework
            self.className = className
            self.methodName = methodName
            self.runner = runner
        }
    }

    private static func displayProjectName(_ test: TestCaseIdentity) -> String {
        let trimmed = test.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let file = (test.projectPath as NSString).lastPathComponent
        let stem = (file as NSString).deletingPathExtension
        return stem.isEmpty ? (test.projectPath.isEmpty ? "Project" : test.projectPath) : stem
    }

    private static func displayClassName(_ className: String) -> String {
        let trimmed = className.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "(Unknown class)" }
        return trimmed.split(separator: ".").last.map(String.init) ?? trimmed
    }

    private static func runnerSubtitle(_ tests: [VisibleRecord]) -> String? {
        let names = Set(tests.map(\.identity.runner.displayName)).sorted()
        guard !names.isEmpty else { return nil }
        return names.joined(separator: ", ")
    }

    private static func buildClassChildren(
        _ classTests: [VisibleRecord],
        projectPath: String,
        framework: String,
        className: String,
        methodID: (String) -> String
    ) -> [MutableTreeNode] {
        let byMethod = Dictionary(grouping: classTests, by: \.identity.methodName)
        var nodes: [MutableTreeNode] = []
        for (methodName, methodTests) in byMethod {
            if methodTests.count > 1 {
                let sorted = methodTests.sorted {
                    $0.identity.displayName.localizedCaseInsensitiveCompare($1.identity.displayName) == .orderedAscending
                        || ($0.identity.displayName.lowercased() == $1.identity.displayName.lowercased()
                            && $0.identity.id < $1.identity.id)
                }
                let methodNode = MutableTreeNode(
                    id: methodID(methodName),
                    kind: .theoryMethod,
                    title: methodName,
                    subtitle: sorted.count > 1 ? "\(sorted.count) cases" : nil,
                    projectPath: projectPath,
                    framework: framework,
                    className: className,
                    methodName: methodName,
                    runner: sorted.first?.identity.runner
                )
                methodNode.children = sorted.map { record in
                    makeTestNode(record, projectPath: projectPath, framework: framework, className: className)
                }
                nodes.append(methodNode)
            } else if let record = methodTests.first {
                nodes.append(
                    makeTestNode(
                        record,
                        projectPath: projectPath,
                        framework: framework,
                        className: className
                    )
                )
            }
        }
        nodes.sort {
            let lhs = $0.kind == .theoryMethod ? $0.title : ($0.test?.displayName ?? $0.title)
            let rhs = $1.kind == .theoryMethod ? $1.title : ($1.test?.displayName ?? $1.title)
            let cmp = lhs.localizedCaseInsensitiveCompare(rhs)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return $0.id < $1.id
        }
        return nodes
    }

    private static func makeTestNode(
        _ record: VisibleRecord,
        projectPath: String,
        framework: String,
        className: String
    ) -> MutableTreeNode {
        MutableTreeNode(
            id: "test|\(record.identity.id)",
            kind: .test,
            title: record.identity.displayName,
            subtitle: nil,
            test: record.identity,
            result: record.result,
            projectPath: projectPath,
            projectName: record.identity.projectName,
            framework: framework,
            className: className,
            methodName: record.identity.methodName,
            runner: record.identity.runner
        )
    }

    private static func buildByProjectFrameworkClass(_ visible: [VisibleRecord]) -> [MutableTreeNode] {
        let byProject = Dictionary(grouping: visible, by: \.identity.projectPath)
        var roots: [MutableTreeNode] = []
        for (projectPath, projectTests) in byProject {
            guard let sample = projectTests.first else { continue }
            let projectName = displayProjectName(sample.identity)
            let projectNode = MutableTreeNode(
                id: projectNodeID(projectPath),
                kind: .project,
                title: projectName,
                subtitle: projectPath,
                projectPath: projectPath,
                projectName: projectName
            )
            let byFramework = Dictionary(grouping: projectTests, by: \.identity.framework)
            var frameworkNodes: [MutableTreeNode] = []
            for (framework, frameworkTests) in byFramework {
                let frameworkNode = MutableTreeNode(
                    id: frameworkNodeID(projectPath: projectPath, framework: framework),
                    kind: .framework,
                    title: framework.isEmpty ? "Default" : framework,
                    subtitle: runnerSubtitle(frameworkTests),
                    projectPath: projectPath,
                    projectName: projectName,
                    framework: framework,
                    runner: frameworkTests.first?.identity.runner
                )
                let byClass = Dictionary(grouping: frameworkTests, by: \.identity.className)
                var classNodes: [MutableTreeNode] = []
                for (className, classTests) in byClass {
                    let classNode = MutableTreeNode(
                        id: classNodeID(
                            projectPath: projectPath,
                            framework: framework,
                            className: className
                        ),
                        kind: .classGroup,
                        title: displayClassName(className),
                        subtitle: "\(classTests.count) \(classTests.count == 1 ? "test" : "tests")",
                        projectPath: projectPath,
                        projectName: projectName,
                        framework: framework,
                        className: className,
                        runner: classTests.first?.identity.runner
                    )
                    classNode.children = buildClassChildren(
                        classTests,
                        projectPath: projectPath,
                        framework: framework,
                        className: className,
                        methodID: { methodName in
                            methodNodeID(
                                projectPath: projectPath,
                                framework: framework,
                                className: className,
                                methodName: methodName
                            )
                        }
                    )
                    classNodes.append(classNode)
                }
                classNodes.sort {
                    let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                    if cmp != .orderedSame { return cmp == .orderedAscending }
                    return $0.id < $1.id
                }
                frameworkNode.children = classNodes
                frameworkNodes.append(frameworkNode)
            }
            frameworkNodes.sort {
                let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.id < $1.id
            }
            projectNode.children = frameworkNodes
            roots.append(projectNode)
        }
        roots.sort {
            let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return $0.id < $1.id
        }
        return roots
    }

    private static func buildByProjectClass(_ visible: [VisibleRecord]) -> [MutableTreeNode] {
        let byProject = Dictionary(grouping: visible, by: \.identity.projectPath)
        var roots: [MutableTreeNode] = []
        for (projectPath, projectTests) in byProject {
            guard let sample = projectTests.first else { continue }
            let projectName = displayProjectName(sample.identity)
            let projectNode = MutableTreeNode(
                id: projectNodeID(projectPath),
                kind: .project,
                title: projectName,
                subtitle: projectPath,
                projectPath: projectPath,
                projectName: projectName
            )
            let byClass = Dictionary(grouping: projectTests, by: \.identity.className)
            var classNodes: [MutableTreeNode] = []
            for (className, classTests) in byClass {
                let classNode = MutableTreeNode(
                    id: projectClassNodeID(projectPath: projectPath, className: className),
                    kind: .classGroup,
                    title: displayClassName(className),
                    subtitle: "\(classTests.count) \(classTests.count == 1 ? "test" : "tests")",
                    projectPath: projectPath,
                    projectName: projectName,
                    className: className,
                    runner: classTests.first?.identity.runner
                )
                classNode.children = buildClassChildren(
                    classTests,
                    projectPath: projectPath,
                    framework: classTests.first?.identity.framework ?? "",
                    className: className,
                    methodID: { methodName in
                        projectClassMethodNodeID(
                            projectPath: projectPath,
                            className: className,
                            methodName: methodName
                        )
                    }
                )
                classNodes.append(classNode)
            }
            classNodes.sort {
                let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.id < $1.id
            }
            projectNode.children = classNodes
            roots.append(projectNode)
        }
        roots.sort {
            let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return $0.id < $1.id
        }
        return roots
    }

    private static let outcomeDisplayOrder: [TestOutcomeKind] = [
        .failed, .running, .queued, .notRun, .passed, .skipped,
    ]

    private static func buildByOutcome(_ visible: [VisibleRecord]) -> [MutableTreeNode] {
        let byOutcome = Dictionary(grouping: visible, by: \.outcome)
        var roots: [MutableTreeNode] = []
        for outcome in Self.outcomeDisplayOrder {
            guard let outcomeTests = byOutcome[outcome], !outcomeTests.isEmpty else { continue }
            let outcomeNode = MutableTreeNode(
                id: outcomeNodeID(outcome),
                kind: .outcomeGroup,
                title: outcome.displayName
            )
            let byProject = Dictionary(grouping: outcomeTests, by: \.identity.projectPath)
            var projectNodes: [MutableTreeNode] = []
            for (projectPath, projectTests) in byProject {
                guard let sample = projectTests.first else { continue }
                let projectName = displayProjectName(sample.identity)
                let projectNode = MutableTreeNode(
                    id: outcomeProjectNodeID(outcome, projectPath: projectPath),
                    kind: .project,
                    title: projectName,
                    subtitle: projectPath,
                    projectPath: projectPath,
                    projectName: projectName
                )
                let byClass = Dictionary(grouping: projectTests, by: \.identity.className)
                var classNodes: [MutableTreeNode] = []
                for (className, classTests) in byClass {
                    let classNode = MutableTreeNode(
                        id: outcomeClassNodeID(
                            outcome,
                            projectPath: projectPath,
                            className: className
                        ),
                        kind: .classGroup,
                        title: displayClassName(className),
                        subtitle: "\(classTests.count) \(classTests.count == 1 ? "test" : "tests")",
                        projectPath: projectPath,
                        projectName: projectName,
                        className: className,
                        runner: classTests.first?.identity.runner
                    )
                    classNode.children = buildClassChildren(
                        classTests,
                        projectPath: projectPath,
                        framework: classTests.first?.identity.framework ?? "",
                        className: className,
                        methodID: { methodName in
                            outcomeMethodNodeID(
                                outcome,
                                projectPath: projectPath,
                                className: className,
                                methodName: methodName
                            )
                        }
                    )
                    classNodes.append(classNode)
                }
                classNodes.sort {
                    let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                    if cmp != .orderedSame { return cmp == .orderedAscending }
                    return $0.id < $1.id
                }
                projectNode.children = classNodes
                projectNodes.append(projectNode)
            }
            projectNodes.sort {
                let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.id < $1.id
            }
            outcomeNode.children = projectNodes
            roots.append(outcomeNode)
        }
        return roots
    }

    private static func finalizeCounts(_ node: MutableTreeNode) {
        if node.test != nil {
            var counts = TestExplorerCounts()
            let outcome = node.result?.outcome ?? .notRun
            counts.add(outcome: outcome)
            node.counts = counts
            return
        }
        var total = TestExplorerCounts()
        for child in node.children {
            finalizeCounts(child)
            total.add(child.counts)
        }
        node.counts = total
    }

    private struct ConversionContext {
        let builder: TestExplorerTreeBuilder
        let groupingMode: TestGroupingMode
        let tokens: [String]
        let expandedNodeIDs: Set<String>
        let autoExpandMatches: Bool
        let extraTestBatchesByNodeID: [String: Int]
        let extraClassBatchesByNodeID: [String: Int]

        func convert(_ node: MutableTreeNode, parentID: String?) -> TestExplorerNode {
            let limitClasses = node.children.first?.kind == .classGroup
            let limitTests = node.kind == .classGroup || node.kind == .theoryMethod
            var convertedChildren: [TestExplorerNode] = []
            if limitClasses {
                let extra = extraClassBatchesByNodeID[node.id] ?? 0
                let limit = Self.batchLimit(
                    batchSize: builder.classBatchSize,
                    extraBatches: extra
                )
                if node.children.count > limit {
                    let shown = node.children.prefix(limit)
                    let omitted = node.children.dropFirst(limit)
                    convertedChildren = shown.map { convert($0, parentID: node.id) }
                    let remainingClasses = omitted.count
                    var omittedCounts = TestExplorerCounts.zero
                    for child in omitted { omittedCounts.add(child.counts) }
                    let showMoreID = Self.showMoreClassesNodeID(parentID: node.id)
                    let title = remainingClasses == 1
                        ? "Show 1 more class"
                        : "Show \(remainingClasses) more classes"
                    convertedChildren.append(
                        TestExplorerNode(
                            id: showMoreID,
                            kind: .showMoreClasses,
                            title: title,
                            children: [],
                            counts: omittedCounts,
                            projectPath: node.projectPath,
                            projectName: node.projectName,
                            framework: node.framework,
                            className: node.className,
                            methodName: node.methodName,
                            runner: node.runner,
                            highlightRanges: [],
                            isExpanded: false,
                            remainingCount: remainingClasses,
                            parentID: node.id
                        )
                    )
                } else {
                    convertedChildren = node.children.map { convert($0, parentID: node.id) }
                }
            } else if limitTests {
                let extra = extraTestBatchesByNodeID[node.id] ?? 0
                let limit = Self.batchLimit(
                    batchSize: builder.testBatchSize,
                    extraBatches: extra
                )
                if node.children.count > limit {
                    let shown = node.children.prefix(limit)
                    let omitted = node.children.dropFirst(limit)
                    convertedChildren = shown.map { convert($0, parentID: node.id) }
                    let remainingTests = omitted.reduce(0) { $0 + $1.counts.visibleCount }
                    var omittedCounts = TestExplorerCounts.zero
                    for child in omitted { omittedCounts.add(child.counts) }
                    let showMoreID = Self.showMoreTestsNodeID(parentID: node.id)
                    let title = remainingTests == 1
                        ? "Show 1 more test"
                        : "Show \(remainingTests) more tests"
                    convertedChildren.append(
                        TestExplorerNode(
                            id: showMoreID,
                            kind: .showMoreTests,
                            title: title,
                            children: [],
                            counts: omittedCounts,
                            projectPath: node.projectPath,
                            projectName: node.projectName,
                            framework: node.framework,
                            className: node.className,
                            methodName: node.methodName,
                            runner: node.runner,
                            highlightRanges: [],
                            isExpanded: false,
                            remainingCount: remainingTests,
                            parentID: node.id
                        )
                    )
                } else {
                    convertedChildren = node.children.map { convert($0, parentID: node.id) }
                }
            } else {
                convertedChildren = node.children.map { convert($0, parentID: node.id) }
            }

            let hasChildren = !convertedChildren.isEmpty
            let isExpanded = hasChildren && (autoExpandMatches || expandedNodeIDs.contains(node.id))
            let ranges = node.kind == .showMoreClasses || node.kind == .showMoreTests
                ? []
                : TestExplorerTreeBuilder.highlightRanges(in: node.title, tokens: tokens)
            return TestExplorerNode(
                id: node.id,
                kind: node.kind,
                title: node.title,
                subtitle: node.subtitle,
                children: convertedChildren,
                counts: node.counts,
                test: node.test,
                result: node.result,
                testID: node.test?.id,
                projectPath: node.projectPath,
                projectName: node.projectName,
                framework: node.framework,
                className: node.className,
                methodName: node.methodName,
                runner: node.runner,
                highlightRanges: ranges,
                isExpanded: isExpanded,
                remainingCount: nil,
                parentID: parentID
            )
        }

        static func batchLimit(batchSize: Int, extraBatches: Int) -> Int {
            let extra = max(0, extraBatches)
            let multiplier = extra >= Int.max - 1 ? Int.max : extra + 1
            let size = max(1, batchSize)
            if multiplier > Int.max / size { return Int.max }
            return size * multiplier
        }

        static func showMoreClassesNodeID(parentID: String) -> String {
            TestExplorerTreeBuilder.showMoreClassesNodeID(parentID: parentID)
        }

        static func showMoreTestsNodeID(parentID: String) -> String {
            TestExplorerTreeBuilder.showMoreTestsNodeID(parentID: parentID)
        }
    }
}
