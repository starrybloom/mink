import AppKit
import Foundation
@testable import MinkFeatures
import Testing

/// Splits a displayed breakpoint into what the backend saves and what a session bound.
func makeBreakpointEvent(
    workspacePath: String,
    sessionId: UInt64?,
    breakpoints: [SessionBreakpoint],
    warningMessage: String?
) -> BreakpointUpdateEvent {
    BreakpointUpdateEvent(
        workspacePath: workspacePath,
        sessionId: sessionId,
        breakpoints: breakpoints.map(\.definition),
        bindings: breakpoints.compactMap(\.binding),
        warningMessage: warningMessage
    )
}

extension SessionBreakpoint {
    var definition: BreakpointRecord {
        BreakpointRecord(
            id: id, kind: kind, canonicalPath: canonicalPath, requestedLine: requestedLine,
            functionName: functionName, enabled: enabled, condition: condition,
            hitCountOperator: hitCountOperator, hitCountValue: hitCountValue, validationError: nil
        )
    }

    var binding: BreakpointBinding? {
        sessionId.map {
            BreakpointBinding(
                breakpointId: id, sessionId: $0, state: verificationState,
                boundLine: boundLine, message: verificationMessage, sourcePath: resolvedSourcePath
            )
        }
    }
}

private extension BreakpointUpdateEvent {
    var sessionBreakpoints: [SessionBreakpoint] {
        breakpoints.map { definition in
            let binding = bindings.first { $0.breakpointId == definition.id }
            return SessionBreakpoint(definition: definition, binding: binding, sessionID: binding?.sessionId)
        }
    }
}

// MARK: - Deterministic DebugBackend mock

/// Runs every call off the main thread with no lane ordering.
private struct UnorderedDebugCallExecutor: DebugCallExecutor {
    private let queued = QueuedDebugCallExecutor()
    var filterDebounce: Duration { queued.filterDebounce }

    @MainActor
    func run<Value: Sendable>(
        _ lane: DebugCallLane,
        _ work: @escaping @Sendable () -> Value,
        then apply: @escaping @MainActor (Value) -> Void
    ) {
        queued.run(.immediate, work, then: apply)
    }
}

final class MockDebugBackend: DebugBackend, @unchecked Sendable {
    /// Lines the buffer has gained above the paused statement (#1090).
    nonisolated(unsafe) var editorLineOffset: UInt32 = 0
    func editorLine(sessionID: UInt64, sourceFile: String, line: UInt32, bufferText: String) -> UInt32 {
        if Thread.isMainThread { locked { editorLineMainThreadCalls += 1 } }
        return bufferText.hasPrefix("\n") ? line + editorLineOffset : line
    }
    nonisolated(unsafe) var editorLineMainThreadCalls = 0

    final class Token: @unchecked Sendable {
        let id: UInt64
        init(id: UInt64) { self.id = id }
    }

    struct ProcessCall: Equatable {
        let dotnetOnly: Bool
        let searchQuery: String?
    }

    struct CallStackCall: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
        let threadID: Int64
        let justMyCode: Bool
        let showExternalCode: Bool
    }

    struct VariablesCall: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
        let frameID: Int64
        let sourceFile: String?
        let pausedLine: UInt32?
        let sourceText: String?
    }

    struct ExpandCall: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
        let reference: UInt64
        let ancestors: [UInt64]
    }

    struct SetVariableCall: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
        let frameID: Int64
        let parentReference: UInt64
        let name: String
        let value: String
    }

    struct WatchListCall: Equatable {
        let sessionID: UInt64?
        let stopGeneration: UInt64?
        let frameID: Int64?
    }

    struct EvaluateCall: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
        let frameID: Int64
        let expression: String
    }

    struct PinnedListCall: Equatable {
        let sessionID: UInt64?
        let stopGeneration: UInt64?
        let frameID: Int64?
        let currentFile: String?
        let currentMethod: String?
    }

    struct PinnedUpdateCall: Equatable {
        let id: String
        let note: String?
        let offsetX: Double?
        let offsetY: Double?
        let collapsed: Bool?
    }

    struct RunToLocationCall: Equatable {
        let sessionID: UInt64
        let canonicalPath: String
        let line: UInt32
    }

    struct TimelineQueryCall: Equatable {
        let sessionID: UInt64
        let categories: [DiagnosticEventCategory]
        let search: String?
        let rangeStartMs: UInt64?
        let rangeEndMs: UInt64?
    }

    struct TelemetryQueryCall: Equatable {
        let sessionID: UInt64
        let rangeStartMs: UInt64?
        let rangeEndMs: UInt64?
    }

    struct CpuProfileCall: Equatable {
        let sessionID: UInt64
        let rangeStartMs: UInt64?
        let rangeEndMs: UInt64?
        let justMyCode: Bool
        let showExternalCode: Bool
    }

    struct MemoryCompareCall: Equatable {
        let sessionID: UInt64
        let snapshotID: UInt64
        let baselineSnapshotID: UInt64?
        let search: String?
        let hideSystemTypes: Bool
    }

    struct ConsoleQueryCall: Equatable {
        let sessionID: UInt64
        let categories: [DebugConsoleCategory]
        let search: String?
    }

    struct ExceptionRuleCall: Equatable {
        let exceptionType: String
        let breakWhenThrown: Bool
        let breakOnUserUnhandled: Bool
    }

    struct HotReloadCall: Equatable {
        let sessionID: UInt64
        let updatedFiles: [DebugEnvVar]
    }

    private let lock = NSLock()
    private func locked<T>(_ body: () -> T) -> T { lock.withLock(body) }

    // MARK: Events

    private var handlers: [UInt64: @Sendable (DebugBackendEvent) -> Void] = [:]
    private var nextHandlerID: UInt64 = 1
    private var unsubscribeCallsStorage = 0

    var unsubscribeCalls: Int { locked { unsubscribeCallsStorage } }
    var subscriberCount: Int { locked { handlers.count } }

    func subscribe(_ handler: @escaping @Sendable (DebugBackendEvent) -> Void) -> AnyObject {
        locked {
            let id = nextHandlerID
            nextHandlerID += 1
            handlers[id] = handler
            return Token(id: id)
        }
    }

    func unsubscribe(_ token: AnyObject) {
        locked {
            guard let token = token as? Token else { return }
            handlers.removeValue(forKey: token.id)
            unsubscribeCallsStorage += 1
        }
    }

    func emit(_ event: DebugBackendEvent) {
        if case .sessionUpdated(let snapshot) = event {
            locked { sessionsStorage[snapshot.sessionId] = snapshot }
        }
        let current = locked { Array(handlers.values) }
        for handler in current { handler(event) }
    }

    // MARK: Resolution & processes

    private var resolutionStorage = DebugAdapterResolution(
        available: true,
        programPath: "/opt/netcoredbg",
        source: "bundled",
        version: "3.2.0",
        hotReloadDir: "/opt/hot-reload",
        state: "available",
        message: "netcoredbg 3.2.0 is available."
    )
    private var resolveAdapterCallsStorage = 0
    private var resolutionWasOnMainThreadStorage = false
    var resolutionWasOnMainThread: Bool { locked { resolutionWasOnMainThreadStorage } }
    private var processListStorage: [LocalProcessInfo] = []
    private var listProcessCallsStorage: [ProcessCall] = []

    var resolveAdapterCalls: Int { locked { resolveAdapterCallsStorage } }
    var listProcessCalls: [ProcessCall] { locked { listProcessCallsStorage } }

    func setResolution(_ resolution: DebugAdapterResolution) {
        locked { resolutionStorage = resolution }
    }

    func setProcesses(_ processes: [LocalProcessInfo]) {
        locked { processListStorage = processes }
    }

    func resolveAdapter(
        bundledDebuggerDir: String?,
        bundledHotReloadDir: String?
    ) -> DebugAdapterResolution {
        locked {
            resolveAdapterCallsStorage += 1
            resolutionWasOnMainThreadStorage = Thread.isMainThread
            return resolutionStorage
        }
    }

    func listProcesses(dotnetOnly: Bool, searchQuery: String?) -> [LocalProcessInfo] {
        let processes: [LocalProcessInfo] = locked {
            listProcessCallsStorage.append(ProcessCall(dotnetOnly: dotnetOnly, searchQuery: searchQuery))
            return processListStorage
        }
        let trimmed = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return processes.filter { process in
            if dotnetOnly && !process.isDotnet { return false }
            if trimmed.isEmpty { return true }
            return process.name.localizedCaseInsensitiveContains(trimmed)
                || process.commandLine.localizedCaseInsensitiveContains(trimmed)
                || String(process.pid).contains(trimmed)
        }
    }

    // MARK: Sessions

    private var sessionsStorage: [UInt64: DebugSessionSnapshot] = [:]
    private var launchResultsQueue: [DebugStartResult] = []
    private var launchResultStorage = DebugStartResult(started: true, sessionID: 1, message: "Debugging started.")
    private var attachResultsQueue: [DebugStartResult] = []
    private var attachResultStorage = DebugStartResult(started: true, sessionID: 2, message: "Attached.")
    private var restartResultStorage = DebugStartResult(started: true, sessionID: 3, message: "Restarted.")
    private var launchCallsStorage: [DebugLaunchRequest] = []
    private var attachCallsStorage: [DebugAttachRequest] = []
    private var restartCallsStorage: [UInt64] = []
    private var stopCallsStorage: [UInt64] = []
    private var detachCallsStorage: [UInt64] = []
    private var continueCallsStorage: [UInt64] = []
    private var pauseCallsStorage: [UInt64] = []
    private var stepIntoCallsStorage: [UInt64] = []
    private var stepOverCallsStorage: [UInt64] = []
    private var stepOutCallsStorage: [UInt64] = []
    private var runToLocationCallsStorage: [RunToLocationCall] = []
    private var runToLocationResultsQueue: [DebugStartResult] = []
    private var runToLocationResultStorage = DebugStartResult(started: true, message: "Running to cursor.")
    private var selectSessionCallsStorage: [UInt64] = []
    private var listSessionsCallsStorage = 0

    var launchCalls: [DebugLaunchRequest] { locked { launchCallsStorage } }
    var attachCalls: [DebugAttachRequest] { locked { attachCallsStorage } }
    var restartCalls: [UInt64] { locked { restartCallsStorage } }
    var stopCalls: [UInt64] { locked { stopCallsStorage } }
    var detachCalls: [UInt64] { locked { detachCallsStorage } }
    var continueCalls: [UInt64] { locked { continueCallsStorage } }
    var pauseCalls: [UInt64] { locked { pauseCallsStorage } }
    var stepIntoCalls: [UInt64] { locked { stepIntoCallsStorage } }
    private var callExecutorStorage: any DebugCallExecutor = InlineDebugCallExecutor()
    var callExecutor: any DebugCallExecutor { locked { callExecutorStorage } }
    func useQueuedCallExecutor() {
        locked { callExecutorStorage = QueuedDebugCallExecutor() }
    }
    /// Lets a later reply overtake an earlier one, to exercise the stale-reply guards.
    func useUnorderedCallExecutor() {
        locked { callExecutorStorage = UnorderedDebugCallExecutor() }
    }

    var stepOverCalls: [UInt64] { locked { stepOverCallsStorage } }
    var stepOutCalls: [UInt64] { locked { stepOutCallsStorage } }
    var runToLocationCalls: [RunToLocationCall] { locked { runToLocationCallsStorage } }
    var selectSessionCalls: [UInt64] { locked { selectSessionCallsStorage } }
    var listSessionsCalls: Int { locked { listSessionsCallsStorage } }

    func setSession(_ snapshot: DebugSessionSnapshot) {
        locked { sessionsStorage[snapshot.sessionId] = snapshot }
    }

    func setSessions(_ snapshots: [DebugSessionSnapshot]) {
        locked {
            sessionsStorage = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.sessionId, $0) })
        }
    }

    func queueLaunchResult(_ result: DebugStartResult) {
        locked { launchResultsQueue.append(result) }
    }

    func setLaunchResult(_ result: DebugStartResult) {
        locked { launchResultStorage = result }
    }

    func queueAttachResult(_ result: DebugStartResult) {
        locked { attachResultsQueue.append(result) }
    }

    func setAttachResult(_ result: DebugStartResult) {
        locked { attachResultStorage = result }
    }

    func setRestartResult(_ result: DebugStartResult) {
        locked { restartResultStorage = result }
    }

    func queueRunToLocationResult(_ result: DebugStartResult) {
        locked { runToLocationResultsQueue.append(result) }
    }

    func setRunToLocationResult(_ result: DebugStartResult) {
        locked { runToLocationResultStorage = result }
    }

    private var launchHandler: (@Sendable () -> Void)?

    func setLaunchHandler(_ handler: @escaping @Sendable () -> Void) {
        locked { launchHandler = handler }
    }

    func launch(_ request: DebugLaunchRequest) -> DebugStartResult {
        locked { launchHandler }?()
        return locked {
            launchCallsStorage.append(request)
            if !launchResultsQueue.isEmpty { return launchResultsQueue.removeFirst() }
            return launchResultStorage
        }
    }

    func attach(_ request: DebugAttachRequest) -> DebugStartResult {
        locked {
            attachCallsStorage.append(request)
            if !attachResultsQueue.isEmpty { return attachResultsQueue.removeFirst() }
            return attachResultStorage
        }
    }

    func restart(sessionID: UInt64) -> DebugStartResult {
        locked {
            restartCallsStorage.append(sessionID)
            return restartResultStorage
        }
    }

    func stop(sessionID: UInt64) {
        locked { stopCallsStorage.append(sessionID) }
    }

    func detach(sessionID: UInt64) {
        locked { detachCallsStorage.append(sessionID) }
    }

    private var continueHandlerStorage: (@Sendable () -> Void)?
    func setContinueHandler(_ handler: @escaping @Sendable () -> Void) {
        locked { continueHandlerStorage = handler }
    }

    func continueExecution(sessionID: UInt64) {
        locked { continueHandlerStorage }?()
        locked { continueCallsStorage.append(sessionID) }
    }

    func pause(sessionID: UInt64) {
        locked { pauseCallsStorage.append(sessionID) }
    }

    func stepInto(sessionID: UInt64) {
        locked { stepIntoCallsStorage.append(sessionID) }
    }

    func stepOver(sessionID: UInt64) {
        locked { stepOverCallsStorage.append(sessionID) }
    }

    func stepOut(sessionID: UInt64) {
        locked { stepOutCallsStorage.append(sessionID) }
    }

    private var runToFrameCallsStorage: [Int64] = []
    var runToFrameCalls: [Int64] { locked { runToFrameCallsStorage } }

    func runToFrame(sessionID: UInt64, frameID: Int64) -> DebugStartResult {
        locked { runToFrameCallsStorage.append(frameID) }
        return DebugStartResult(started: true, sessionID: sessionID, errorState: nil, message: "")
    }

    func runToLocation(
        sessionID: UInt64,
        canonicalPath: String,
        line: UInt32
    ) -> DebugStartResult {
        locked {
            runToLocationCallsStorage.append(
                RunToLocationCall(sessionID: sessionID, canonicalPath: canonicalPath, line: line)
            )
            if !runToLocationResultsQueue.isEmpty { return runToLocationResultsQueue.removeFirst() }
            return runToLocationResultStorage
        }
    }

    func listSessions() -> [DebugSessionSnapshot] {
        locked {
            listSessionsCallsStorage += 1
            return sessionsStorage.values.sorted { $0.sessionId < $1.sessionId }
        }
    }

    func selectSession(sessionID: UInt64) -> DebugSessionSnapshot? {
        locked {
            selectSessionCallsStorage.append(sessionID)
            guard var snapshot = sessionsStorage[sessionID] else { return nil }
            snapshot.hasUnseenBackgroundStop = false
            sessionsStorage[sessionID] = snapshot
            return snapshot
        }
    }

    // MARK: Breakpoints

    private var breakpointsStorage: [SessionBreakpoint] = []
    private var breakpointUpdateQueue: [BreakpointUpdateEvent] = []
    private var toggleBreakpointCallsStorage: [(String, UInt32)] = []
    private var breakpointBufferTextsStorage: [String?] = []
    var breakpointBufferTexts: [String?] { locked { breakpointBufferTextsStorage } }
    private var upsertSourceSpecsStorage: [SourceBreakpointSpec] = []
    private var upsertFunctionSpecsStorage: [FunctionBreakpointSpec] = []
    private var setBreakpointEnabledCallsStorage: [(String, Bool)] = []
    private var setAllBreakpointsEnabledCallsStorage: [Bool] = []
    private var deleteBreakpointCallsStorage: [String] = []
    private var deleteAllBreakpointsCallsStorage = 0
    private var listBreakpointsCallsStorage: [String?] = []

    var toggleBreakpointCalls: [(String, UInt32)] { locked { toggleBreakpointCallsStorage } }
    var upsertSourceSpecs: [SourceBreakpointSpec] { locked { upsertSourceSpecsStorage } }
    var upsertFunctionSpecs: [FunctionBreakpointSpec] { locked { upsertFunctionSpecsStorage } }
    var setBreakpointEnabledCalls: [(String, Bool)] { locked { setBreakpointEnabledCallsStorage } }
    var setAllBreakpointsEnabledCalls: [Bool] { locked { setAllBreakpointsEnabledCallsStorage } }
    var deleteBreakpointCalls: [String] { locked { deleteBreakpointCallsStorage } }
    var deleteAllBreakpointsCalls: Int { locked { deleteAllBreakpointsCallsStorage } }
    var listBreakpointsCalls: [String?] { locked { listBreakpointsCallsStorage } }

    func setBreakpoints(_ records: [SessionBreakpoint]) {
        locked { breakpointsStorage = records }
    }

    func queueBreakpointUpdate(_ event: BreakpointUpdateEvent) {
        locked { breakpointUpdateQueue.append(event) }
    }

    private func nextBreakpointEvent(defaultEvent: () -> BreakpointUpdateEvent) -> BreakpointUpdateEvent {
        if let queued = locked({ breakpointUpdateQueue.isEmpty ? nil : breakpointUpdateQueue.removeFirst() }) {
            locked { breakpointsStorage = queued.sessionBreakpoints }
            return queued
        }
        let event = defaultEvent()
        locked { breakpointsStorage = event.sessionBreakpoints }
        return event
    }

    func listBreakpoints(search: String?) -> [BreakpointRecord] {
        locked {
            listBreakpointsCallsStorage.append(search)
            let trimmed = search?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return breakpointsStorage.map(\.definition) }
            return breakpointsStorage.filter {
                ($0.canonicalPath ?? "").localizedCaseInsensitiveContains(trimmed)
                    || ($0.functionName ?? "").localizedCaseInsensitiveContains(trimmed)
                    || ($0.condition ?? "").localizedCaseInsensitiveContains(trimmed)
            }.map(\.definition)
        }
    }

    func toggleSourceBreakpoint(path: String, line: UInt32, bufferText: String?) -> BreakpointUpdateEvent {
        locked {
            toggleBreakpointCallsStorage.append((path, line))
            breakpointBufferTextsStorage.append(bufferText)
            if !breakpointUpdateQueue.isEmpty {
                let event = breakpointUpdateQueue.removeFirst()
                breakpointsStorage = event.sessionBreakpoints
                return event
            }
            if let index = breakpointsStorage.firstIndex(where: {
                $0.kind == .source
                    && ($0.canonicalPath == path)
                    && ($0.requestedLine == line || $0.boundLine == line)
            }) {
                breakpointsStorage.remove(at: index)
            } else {
                breakpointsStorage.append(
                    SessionBreakpoint(
                        id: "bp-\(path):\(line)",
                        kind: .source,
                        canonicalPath: path,
                        requestedLine: line,
                        boundLine: line,
                        functionName: nil,
                        enabled: true,
                        condition: nil,
                        hitCountOperator: nil,
                        hitCountValue: nil,
                        verificationState: .verified,
                        verificationMessage: nil,
                        sessionId: nil
                    )
                )
            }
            return makeBreakpointEvent(
                workspacePath: "/work",
                sessionId: nil,
                breakpoints: breakpointsStorage,
                warningMessage: nil
            )
        }
    }

    func upsertSourceBreakpoint(_ spec: SourceBreakpointSpec, bufferText: String?) -> BreakpointUpdateEvent {
        locked {
            upsertSourceSpecsStorage.append(spec)
            breakpointBufferTextsStorage.append(bufferText)
            if !breakpointUpdateQueue.isEmpty {
                let event = breakpointUpdateQueue.removeFirst()
                breakpointsStorage = event.sessionBreakpoints
                return event
            }
            let id = spec.id ?? "bp-\(spec.canonicalPath):\(spec.requestedLine)"
            let record = SessionBreakpoint(
                id: id,
                kind: .source,
                canonicalPath: spec.canonicalPath,
                requestedLine: spec.requestedLine,
                boundLine: spec.requestedLine,
                functionName: nil,
                enabled: spec.enabled,
                condition: spec.condition,
                hitCountOperator: spec.hitCountOperator,
                hitCountValue: spec.hitCountValue,
                verificationState: .verified,
                verificationMessage: nil,
                sessionId: nil
            )
            if let index = breakpointsStorage.firstIndex(where: { $0.id == id }) {
                breakpointsStorage[index] = record
            } else {
                breakpointsStorage.append(record)
            }
            return makeBreakpointEvent(
                workspacePath: "/work",
                sessionId: nil,
                breakpoints: breakpointsStorage,
                warningMessage: nil
            )
        }
    }

    func upsertFunctionBreakpoint(_ spec: FunctionBreakpointSpec) -> BreakpointUpdateEvent {
        locked {
            upsertFunctionSpecsStorage.append(spec)
            if !breakpointUpdateQueue.isEmpty {
                let event = breakpointUpdateQueue.removeFirst()
                breakpointsStorage = event.sessionBreakpoints
                return event
            }
            let id = spec.id ?? "fn-\(spec.functionName)"
            if breakpointsStorage.contains(where: {
                $0.id != id && $0.kind == .function && $0.functionName == spec.functionName
            }) {
                return makeBreakpointEvent(
                    workspacePath: "/work",
                    sessionId: nil,
                    breakpoints: breakpointsStorage,
                    warningMessage: "A function breakpoint for \(spec.functionName) already exists."
                )
            }
            let record = SessionBreakpoint(
                id: id,
                kind: .function,
                canonicalPath: nil,
                requestedLine: nil,
                boundLine: nil,
                functionName: spec.functionName,
                enabled: spec.enabled,
                condition: spec.condition,
                hitCountOperator: nil,
                hitCountValue: nil,
                verificationState: .verified,
                verificationMessage: nil,
                sessionId: nil
            )
            if let index = breakpointsStorage.firstIndex(where: { $0.id == id }) {
                breakpointsStorage[index] = record
            } else {
                breakpointsStorage.append(record)
            }
            return makeBreakpointEvent(
                workspacePath: "/work",
                sessionId: nil,
                breakpoints: breakpointsStorage,
                warningMessage: nil
            )
        }
    }

    func setBreakpointEnabled(id: String, enabled: Bool) -> BreakpointUpdateEvent {
        nextBreakpointEvent {
            locked {
                setBreakpointEnabledCallsStorage.append((id, enabled))
                if let index = breakpointsStorage.firstIndex(where: { $0.id == id }) {
                    breakpointsStorage[index].enabled = enabled
                }
                return makeBreakpointEvent(
                    workspacePath: "/work",
                    sessionId: nil,
                    breakpoints: breakpointsStorage,
                    warningMessage: nil
                )
            }
        }
    }

    func setAllBreakpointsEnabled(enabled: Bool) -> BreakpointUpdateEvent {
        nextBreakpointEvent {
            locked {
                setAllBreakpointsEnabledCallsStorage.append(enabled)
                for index in breakpointsStorage.indices {
                    breakpointsStorage[index].enabled = enabled
                }
                return makeBreakpointEvent(
                    workspacePath: "/work",
                    sessionId: nil,
                    breakpoints: breakpointsStorage,
                    warningMessage: nil
                )
            }
        }
    }

    func deleteBreakpoint(id: String) -> BreakpointUpdateEvent {
        nextBreakpointEvent {
            locked {
                deleteBreakpointCallsStorage.append(id)
                breakpointsStorage.removeAll { $0.id == id }
                return makeBreakpointEvent(
                    workspacePath: "/work",
                    sessionId: nil,
                    breakpoints: breakpointsStorage,
                    warningMessage: nil
                )
            }
        }
    }

    func deleteAllBreakpoints() -> BreakpointUpdateEvent {
        nextBreakpointEvent {
            locked {
                deleteAllBreakpointsCallsStorage += 1
                breakpointsStorage.removeAll()
                return makeBreakpointEvent(
                    workspacePath: "/work",
                    sessionId: nil,
                    breakpoints: breakpointsStorage,
                    warningMessage: nil
                )
            }
        }
    }

    // MARK: Exceptions

    private var exceptionRulesStorage: [ExceptionRule] = []
    private var exceptionCapabilitiesStorage = ExceptionCapabilities(
        supportsThrown: true,
        supportsUserUnhandled: true,
        supportsPerTypeFilters: true,
        explanation: "All exception filters are supported."
    )
    private var exceptionCapabilitiesCallsStorage: [UInt64?] = []
    private var listExceptionRulesCallsStorage: [String?] = []
    private var setExceptionRuleCallsStorage: [ExceptionRuleCall] = []
    private var addCustomExceptionRuleCallsStorage: [String] = []
    private var removeCustomExceptionRuleCallsStorage: [String] = []
    private var restoreDefaultExceptionRulesCallsStorage = 0
    private var restoreDefaultExceptionRulesResultStorage: [ExceptionRule]?

    var exceptionCapabilitiesCalls: [UInt64?] { locked { exceptionCapabilitiesCallsStorage } }
    var listExceptionRulesCalls: [String?] { locked { listExceptionRulesCallsStorage } }
    var setExceptionRuleCalls: [ExceptionRuleCall] { locked { setExceptionRuleCallsStorage } }
    var addCustomExceptionRuleCalls: [String] { locked { addCustomExceptionRuleCallsStorage } }
    var removeCustomExceptionRuleCalls: [String] { locked { removeCustomExceptionRuleCallsStorage } }
    var restoreDefaultExceptionRulesCalls: Int { locked { restoreDefaultExceptionRulesCallsStorage } }

    func setExceptionRules(_ rules: [ExceptionRule]) {
        locked { exceptionRulesStorage = rules }
    }

    func setExceptionCapabilities(_ capabilities: ExceptionCapabilities) {
        locked { exceptionCapabilitiesStorage = capabilities }
    }

    func setRestoreDefaultExceptionRulesResult(_ rules: [ExceptionRule]) {
        locked { restoreDefaultExceptionRulesResultStorage = rules }
    }

    func listExceptionRules(search: String?) -> [ExceptionRule] {
        locked {
            listExceptionRulesCallsStorage.append(search)
            let trimmed = search?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return exceptionRulesStorage }
            return exceptionRulesStorage.filter {
                $0.exceptionType.localizedCaseInsensitiveContains(trimmed)
                    || $0.category.localizedCaseInsensitiveContains(trimmed)
            }
        }
    }

    func exceptionCapabilities(sessionID: UInt64?) -> ExceptionCapabilities {
        locked {
            exceptionCapabilitiesCallsStorage.append(sessionID)
            return exceptionCapabilitiesStorage
        }
    }

    func setExceptionRule(
        exceptionType: String,
        breakWhenThrown: Bool,
        breakOnUserUnhandled: Bool
    ) -> [ExceptionRule] {
        locked {
            setExceptionRuleCallsStorage.append(
                ExceptionRuleCall(
                    exceptionType: exceptionType,
                    breakWhenThrown: breakWhenThrown,
                    breakOnUserUnhandled: breakOnUserUnhandled
                )
            )
            if let index = exceptionRulesStorage.firstIndex(where: { $0.exceptionType == exceptionType }) {
                exceptionRulesStorage[index].breakWhenThrown = breakWhenThrown
                exceptionRulesStorage[index].breakOnUserUnhandled = breakOnUserUnhandled
            } else {
                exceptionRulesStorage.append(
                    ExceptionRule(
                        exceptionType: exceptionType,
                        breakWhenThrown: breakWhenThrown,
                        breakOnUserUnhandled: breakOnUserUnhandled,
                        isCustom: true
                    )
                )
            }
            return exceptionRulesStorage
        }
    }

    var addExceptionError: String? {
        get { locked { addExceptionErrorStorage } }
        set { locked { addExceptionErrorStorage = newValue } }
    }
    func setExceptionCategory(category: String, breakWhenThrown: Bool, breakOnUserUnhandled: Bool) -> [ExceptionRule] {
        locked {
            for index in exceptionRulesStorage.indices where exceptionRulesStorage[index].category == category {
                exceptionRulesStorage[index].breakWhenThrown = breakWhenThrown
                exceptionRulesStorage[index].breakOnUserUnhandled = breakOnUserUnhandled
            }
            return exceptionRulesStorage
        }
    }

    func addCustomExceptionRule(exceptionType: String) -> (rules: [ExceptionRule], errorMessage: String?) {
        locked {
            if let error = addExceptionErrorStorage { return (exceptionRulesStorage, error) }
            addCustomExceptionRuleCallsStorage.append(exceptionType)
            if !exceptionRulesStorage.contains(where: { $0.exceptionType == exceptionType }) {
                exceptionRulesStorage.append(
                    ExceptionRule(
                        exceptionType: exceptionType,
                        breakWhenThrown: true,
                        breakOnUserUnhandled: true,
                        isCustom: true
                    )
                )
            }
            return (exceptionRulesStorage, nil)
        }
    }

    func removeCustomExceptionRule(exceptionType: String) -> [ExceptionRule] {
        locked {
            removeCustomExceptionRuleCallsStorage.append(exceptionType)
            exceptionRulesStorage.removeAll { $0.exceptionType == exceptionType && $0.isCustom }
            return exceptionRulesStorage
        }
    }

    func restoreDefaultExceptionRules() -> [ExceptionRule] {
        locked {
            restoreDefaultExceptionRulesCallsStorage += 1
            if let restored = restoreDefaultExceptionRulesResultStorage {
                exceptionRulesStorage = restored
            } else {
                exceptionRulesStorage.removeAll { $0.isCustom }
            }
            return exceptionRulesStorage
        }
    }

    // MARK: Inspection

    private var threadsResultStorage: [DebugThreadInfo] = []
    private var callStackByThreadStorage: [Int64: [DebugStackFrame]] = [:]
    private var callStackResultStorage: [DebugStackFrame] = []
    private var getCallStackHandlerStorage: ((UInt64, UInt64, Int64, Bool, Bool) -> [DebugStackFrame])?
    private var variablesByFrameStorage: [Int64: DebugVariablesSnapshot] = [:]
    private var variablesResultStorage: DebugVariablesSnapshot?
    private var variablesHandlerStorage: (@Sendable (VariablesCall) -> DebugVariablesSnapshot?)?
    private var expandResultsStorage: [UInt64: [DebugVariableNode]] = [:]
    private var setVariableHandlerStorage: ((UInt64, UInt64, UInt64, String, String) -> DebugVariableNode)?
    private var exceptionHelperResultStorage: ExceptionHelperInfo?
    private var getThreadsCallsStorage: [(UInt64, UInt64)] = []
    private var getCallStackCallsStorage: [CallStackCall] = []
    private var getVariablesCallsStorage: [VariablesCall] = []
    private var getExceptionHelperCallsStorage: [(UInt64, UInt64)] = []

    var getThreadsCalls: [(UInt64, UInt64)] { locked { getThreadsCallsStorage } }
    var getCallStackCalls: [CallStackCall] { locked { getCallStackCallsStorage } }
    var getVariablesCalls: [VariablesCall] { locked { getVariablesCallsStorage } }
    var getExceptionHelperCalls: [(UInt64, UInt64)] { locked { getExceptionHelperCallsStorage } }

    func setThreads(_ threads: [DebugThreadInfo]) {
        locked { threadsResultStorage = threads }
    }

    func setCallStack(_ frames: [DebugStackFrame], forThread threadID: Int64? = nil) {
        locked {
            if let threadID {
                callStackByThreadStorage[threadID] = frames
            } else {
                callStackResultStorage = frames
            }
        }
    }

    func setGetCallStackHandler(
        _ handler: @escaping (UInt64, UInt64, Int64, Bool, Bool) -> [DebugStackFrame]
    ) {
        locked { getCallStackHandlerStorage = handler }
    }

    func setVariables(_ snapshot: DebugVariablesSnapshot?, forFrame frameID: Int64? = nil) {
        locked {
            if let frameID {
                variablesByFrameStorage[frameID] = snapshot
            } else if let snapshot {
                variablesByFrameStorage[snapshot.frameID] = snapshot
            } else {
                variablesResultStorage = nil
            }
        }
    }

    func setVariablesHandler(_ handler: @escaping @Sendable (VariablesCall) -> DebugVariablesSnapshot?) {
        locked { variablesHandlerStorage = handler }
    }

    func setExpandResult(_ nodes: [DebugVariableNode], forReference reference: UInt64) {
        locked { expandResultsStorage[reference] = nodes }
    }

    private var expandHandlerStorage: ((UInt64, UInt64, UInt64, [UInt64]) -> [DebugVariableNode])?
    func setExpandHandler(_ handler: @escaping (UInt64, UInt64, UInt64, [UInt64]) -> [DebugVariableNode]) {
        locked { expandHandlerStorage = handler }
    }

    func setSetVariableHandler(
        _ handler: @escaping (UInt64, UInt64, UInt64, String, String) -> DebugVariableNode
    ) {
        locked { setVariableHandlerStorage = handler }
    }

    func setExceptionHelper(_ helper: ExceptionHelperInfo?) {
        locked { exceptionHelperResultStorage = helper }
    }

    func getThreads(sessionID: UInt64, stopGeneration: UInt64) -> [DebugThreadInfo] {
        locked {
            getThreadsCallsStorage.append((sessionID, stopGeneration))
            return threadsResultStorage
        }
    }

    func getCallStack(
        sessionID: UInt64,
        stopGeneration: UInt64,
        threadID: Int64,
        justMyCode: Bool,
        showExternalCode: Bool
    ) -> [DebugStackFrame] {
        let handler = locked {
            getCallStackCallsStorage.append(
                CallStackCall(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    threadID: threadID,
                    justMyCode: justMyCode,
                    showExternalCode: showExternalCode
                )
            )
            return getCallStackHandlerStorage
        }
        if let handler {
            return handler(sessionID, stopGeneration, threadID, justMyCode, showExternalCode)
        }
        return locked { callStackByThreadStorage[threadID] ?? callStackResultStorage }
    }

    func getVariables(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        sourceFile: String?,
        pausedLine: UInt32?,
        sourceText: String?
    ) -> DebugVariablesSnapshot? {
        let call = VariablesCall(sessionID: sessionID, stopGeneration: stopGeneration, frameID: frameID,
                                 sourceFile: sourceFile, pausedLine: pausedLine, sourceText: sourceText)
        let (handler, result) = locked {
            getVariablesCallsStorage.append(call)
            return (variablesHandlerStorage, variablesByFrameStorage[frameID] ?? variablesResultStorage)
        }
        if let handler { return handler(call) }
        return result
    }

    private var expandCallsStorage: [ExpandCall] = []
    var expandCalls: [ExpandCall] { locked { expandCallsStorage } }

    func expandVariable(
        sessionID: UInt64,
        stopGeneration: UInt64,
        variablesReference: UInt64,
        ancestorRefs: [UInt64]
    ) -> [DebugVariableNode] {
        let handler = locked { () -> ((UInt64, UInt64, UInt64, [UInt64]) -> [DebugVariableNode])? in
            expandCallsStorage.append(
                ExpandCall(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    reference: variablesReference,
                    ancestors: ancestorRefs
                )
            )
            return expandHandlerStorage
        }
        if let handler {
            return handler(sessionID, stopGeneration, variablesReference, ancestorRefs)
        }
        return locked {
            if ancestorRefs.contains(variablesReference) {
                return [DebugVariableNode(id: "cycle", name: "<cycle>", value: "", errorMessage: "Cycle detected")]
            }
            return expandResultsStorage[variablesReference] ?? []
        }
    }

    private var setVariableCallsStorage: [SetVariableCall] = []
    var setVariableCalls: [SetVariableCall] { locked { setVariableCallsStorage } }

    func setVariable(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        parentVariablesReference: UInt64,
        name: String,
        value: String
    ) -> DebugVariableNode {
        let handler = locked { () -> ((UInt64, UInt64, UInt64, String, String) -> DebugVariableNode)? in
            setVariableCallsStorage.append(
                SetVariableCall(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    frameID: frameID,
                    parentReference: parentVariablesReference,
                    name: name,
                    value: value
                )
            )
            return setVariableHandlerStorage
        }
        if let handler {
            return handler(sessionID, stopGeneration, parentVariablesReference, name, value)
        }
        return DebugVariableNode(
            id: "set:\(parentVariablesReference):\(name)",
            name: name,
            value: value,
            typeName: "string",
            evaluateName: name,
            variablesReference: 0,
            hasChildren: false,
            changed: false,
            errorMessage: nil,
            canSetValue: true
        )
    }

    func getExceptionHelper(sessionID: UInt64, stopGeneration: UInt64) -> ExceptionHelperInfo? {
        locked {
            getExceptionHelperCallsStorage.append((sessionID, stopGeneration))
            return exceptionHelperResultStorage
        }
    }

    // MARK: Watches & evaluation

    private var watchesStorage: [DebugWatchEntry] = []
    private var nextWatchID: UInt64 = 1
    private var listWatchesCallsStorage: [WatchListCall] = []
    private var addWatchCallsStorage: [String] = []
    private var updateWatchCallsStorage: [(String, String)] = []
    private var removeWatchCallsStorage: [String] = []
    private var clearWatchesCallsStorage = 0
    private var quickWatchCallsStorage: [EvaluateCall] = []
    private var hoverCallsStorage: [EvaluateCall] = []
    private var quickWatchHandlerStorage: ((UInt64, UInt64, Int64, String) -> DebugEvaluateResult)?
    private var hoverHandlerStorage: ((UInt64, UInt64, Int64, String) -> DebugEvaluateResult?)?

    var listWatchesCalls: [WatchListCall] { locked { listWatchesCallsStorage } }
    var addWatchCalls: [String] { locked { addWatchCallsStorage } }
    var updateWatchCalls: [(String, String)] { locked { updateWatchCallsStorage } }
    var removeWatchCalls: [String] { locked { removeWatchCallsStorage } }
    var clearWatchesCalls: Int { locked { clearWatchesCallsStorage } }
    var quickWatchCalls: [EvaluateCall] { locked { quickWatchCallsStorage } }
    var hoverCalls: [EvaluateCall] { locked { hoverCallsStorage } }

    func setWatches(_ watches: [DebugWatchEntry]) {
        locked { watchesStorage = watches }
    }

    func setQuickWatchHandler(
        _ handler: @escaping (UInt64, UInt64, Int64, String) -> DebugEvaluateResult
    ) {
        locked { quickWatchHandlerStorage = handler }
    }

    func setHoverHandler(
        _ handler: @escaping (UInt64, UInt64, Int64, String) -> DebugEvaluateResult?
    ) {
        locked { hoverHandlerStorage = handler }
    }

    func listWatches(
        sessionID: UInt64?,
        stopGeneration: UInt64?,
        frameID: Int64?
    ) -> [DebugWatchEntry] {
        locked {
            listWatchesCallsStorage.append(
                WatchListCall(sessionID: sessionID, stopGeneration: stopGeneration, frameID: frameID)
            )
            return watchesStorage
        }
    }

    func addWatch(expression: String) -> [DebugWatchEntry] {
        locked {
            addWatchCallsStorage.append(expression)
            let id = "watch-\(nextWatchID)"
            nextWatchID += 1
            watchesStorage.append(
                DebugWatchEntry(
                    id: id,
                    expression: expression,
                    value: "value(\(expression))",
                    typeName: "string",
                    isStale: false
                )
            )
            return watchesStorage
        }
    }

    func updateWatch(id: String, expression: String) -> [DebugWatchEntry] {
        locked {
            updateWatchCallsStorage.append((id, expression))
            if let index = watchesStorage.firstIndex(where: { $0.id == id }) {
                watchesStorage[index].expression = expression
                watchesStorage[index].value = "value(\(expression))"
                watchesStorage[index].isStale = false
            }
            return watchesStorage
        }
    }

    func removeWatch(id: String) -> [DebugWatchEntry] {
        locked {
            removeWatchCallsStorage.append(id)
            watchesStorage.removeAll { $0.id == id }
            return watchesStorage
        }
    }

    func clearWatches() -> [DebugWatchEntry] {
        locked {
            clearWatchesCallsStorage += 1
            watchesStorage.removeAll()
            return watchesStorage
        }
    }

    func evaluateQuickWatch(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugEvaluateResult {
        let handler = locked { () -> ((UInt64, UInt64, Int64, String) -> DebugEvaluateResult)? in
            quickWatchCallsStorage.append(
                EvaluateCall(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    frameID: frameID,
                    expression: expression
                )
            )
            return quickWatchHandlerStorage
        }
        if let handler {
            return handler(sessionID, stopGeneration, frameID, expression)
        }
        return DebugEvaluateResult(
            sessionID: sessionID,
            stopGeneration: stopGeneration,
            frameID: frameID,
            expression: expression,
            value: "value(\(expression))",
            typeName: "string"
        )
    }

    func evaluateHoverDatatip(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugEvaluateResult? {
        let handler = locked { () -> ((UInt64, UInt64, Int64, String) -> DebugEvaluateResult?)? in
            hoverCallsStorage.append(
                EvaluateCall(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    frameID: frameID,
                    expression: expression
                )
            )
            return hoverHandlerStorage
        }
        if let handler {
            return handler(sessionID, stopGeneration, frameID, expression)
        }
        return DebugEvaluateResult(
            sessionID: sessionID,
            stopGeneration: stopGeneration,
            frameID: frameID,
            expression: expression,
            value: "hover(\(expression))",
            typeName: "string"
        )
    }

    // MARK: Pinned DataTips

    private var pinnedDataTipsStorage: [PinnedDataTipRecord] = []
    private var pinDatatipMethodsStorage: [String?] = []
    var pinDatatipMethods: [String?] { locked { pinDatatipMethodsStorage } }
    private var addExceptionErrorStorage: String?
    private var listPinnedCallsStorage: [PinnedListCall] = []
    private var pinDatatipCallsStorage: [(String, UInt32, String)] = []
    private var unpinDatatipCallsStorage: [String] = []
    private var clearPinnedDatatipsCallsStorage = 0
    private var updatePinnedCallsStorage: [PinnedUpdateCall] = []
    private var nextPinnedID: UInt64 = 1

    var listPinnedCalls: [PinnedListCall] { locked { listPinnedCallsStorage } }
    var pinDatatipCalls: [(String, UInt32, String)] { locked { pinDatatipCallsStorage } }
    var unpinDatatipCalls: [String] { locked { unpinDatatipCallsStorage } }
    var clearPinnedDatatipsCalls: Int { locked { clearPinnedDatatipsCallsStorage } }
    var updatePinnedCalls: [PinnedUpdateCall] { locked { updatePinnedCallsStorage } }

    func setPinnedDataTips(_ records: [PinnedDataTipRecord]) {
        locked { pinnedDataTipsStorage = records }
    }

    func listPinnedDatatips(
        sessionID: UInt64?,
        stopGeneration: UInt64?,
        frameID: Int64?,
        currentFile: String?,
        currentMethod: String?
    ) -> [PinnedDataTipRecord] {
        locked {
            listPinnedCallsStorage.append(
                PinnedListCall(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    frameID: frameID,
                    currentFile: currentFile,
                    currentMethod: currentMethod
                )
            )
            return pinnedDataTipsStorage
        }
    }

    func pinDatatip(
        canonicalPath: String,
        line: UInt32,
        expression: String,
        method: String?
    ) -> [PinnedDataTipRecord] {
        locked {
            pinDatatipCallsStorage.append((canonicalPath, line, expression))
            pinDatatipMethodsStorage.append(method)
            let record = PinnedDataTipRecord(
                id: "pin-\(nextPinnedID)",
                canonicalPath: canonicalPath,
                line: line,
                expression: expression,
                value: "value(\(expression))",
                isAvailable: true
            )
            nextPinnedID += 1
            pinnedDataTipsStorage.append(record)
            return pinnedDataTipsStorage
        }
    }

    func unpinDatatip(id: String) -> [PinnedDataTipRecord] {
        locked {
            unpinDatatipCallsStorage.append(id)
            pinnedDataTipsStorage.removeAll { $0.id == id }
            return pinnedDataTipsStorage
        }
    }

    func clearPinnedDatatips() -> [PinnedDataTipRecord] {
        locked {
            clearPinnedDatatipsCallsStorage += 1
            pinnedDataTipsStorage.removeAll()
            return pinnedDataTipsStorage
        }
    }

    func updatePinnedDatatip(
        id: String,
        note: String?,
        offsetX: Double?,
        offsetY: Double?,
        collapsed: Bool?
    ) -> [PinnedDataTipRecord] {
        locked {
            updatePinnedCallsStorage.append(
                PinnedUpdateCall(
                    id: id,
                    note: note,
                    offsetX: offsetX,
                    offsetY: offsetY,
                    collapsed: collapsed
                )
            )
            if let index = pinnedDataTipsStorage.firstIndex(where: { $0.id == id }) {
                var record = pinnedDataTipsStorage[index]
                if let note { record.note = note }
                if let offsetX { record.offsetX = offsetX }
                if let offsetY { record.offsetY = offsetY }
                if let collapsed { record.collapsed = collapsed }
                pinnedDataTipsStorage[index] = record
            }
            return pinnedDataTipsStorage
        }
    }

    // MARK: Console & Immediate

    private var consoleStorage: [UInt64: [DebugConsoleEntry]] = [:]
    private var consoleHistoryStorage: [UInt64: [String]] = [:]
    private var queryConsoleCallsStorage: [ConsoleQueryCall] = []
    private var clearConsoleCallsStorage: [UInt64] = []
    private var evaluateImmediateCallsStorage: [EvaluateCall] = []
    private var immediateHandlerStorage: ((UInt64, UInt64, Int64, String) -> DebugConsoleEntry)?
    private var nextConsoleSeq: [UInt64: UInt64] = [:]

    var queryConsoleCalls: [ConsoleQueryCall] { locked { queryConsoleCallsStorage } }
    var clearConsoleCalls: [UInt64] { locked { clearConsoleCallsStorage } }
    var evaluateImmediateCalls: [EvaluateCall] { locked { evaluateImmediateCallsStorage } }

    func setConsoleEntries(_ entries: [DebugConsoleEntry], for sessionID: UInt64) {
        locked { consoleStorage[sessionID] = entries }
    }

    func setConsoleHistory(_ history: [String], for sessionID: UInt64) {
        locked { consoleHistoryStorage[sessionID] = history }
    }

    func setImmediateHandler(
        _ handler: @escaping (UInt64, UInt64, Int64, String) -> DebugConsoleEntry
    ) {
        locked { immediateHandlerStorage = handler }
    }

    func queryConsole(
        sessionID: UInt64,
        categories: [DebugConsoleCategory],
        search: String?
    ) -> [DebugConsoleEntry] {
        locked {
            queryConsoleCallsStorage.append(
                ConsoleQueryCall(sessionID: sessionID, categories: categories, search: search)
            )
            let entries = consoleStorage[sessionID] ?? []
            let trimmed = search?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return entries.filter {
                (categories.isEmpty || categories.contains($0.category))
                    && (trimmed.isEmpty || $0.message.localizedCaseInsensitiveContains(trimmed))
            }
        }
    }

    var clearedConsoleSeqStorage: UInt64 = 0

    func clearConsole(sessionID: UInt64) -> UInt64 {
        return locked {
            clearConsoleCallsStorage.append(sessionID)
            consoleStorage[sessionID] = []
            return clearedConsoleSeqStorage
        }
    }

    func evaluateImmediate(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugConsoleEntry {
        let handler = locked { () -> ((UInt64, UInt64, Int64, String) -> DebugConsoleEntry)? in
            evaluateImmediateCallsStorage.append(
                EvaluateCall(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    frameID: frameID,
                    expression: expression
                )
            )
            return immediateHandlerStorage
        }
        if let handler {
            return handler(sessionID, stopGeneration, frameID, expression)
        }
        return locked {
            let seq = (nextConsoleSeq[sessionID] ?? 0) + 1
            nextConsoleSeq[sessionID] = seq
            let entry = DebugConsoleEntry(
                sessionId: sessionID,
                seq: seq,
                timestampMs: UInt64(seq),
                category: .replOutput,
                message: "value(\(expression))",
                variablesReference: 0,
                hasChildren: false,
                typeName: "string"
            )
            consoleStorage[sessionID, default: []].append(entry)
            return entry
        }
    }

    func consoleHistory(sessionID: UInt64) -> [String] {
        locked { consoleHistoryStorage[sessionID] ?? [] }
    }

    // MARK: Historical

    private var navigationStateBySessionStorage: [UInt64: HistoricalNavigationState] = [:]
    private var snapshotsBySessionStorage: [UInt64: [DebugHistoricalSnapshot]] = [:]
    private var historicalNavigationCallsStorage: [UInt64] = []
    private var listHistoricalSnapshotsCallsStorage: [UInt64] = []
    private var stepBackwardCallsStorage: [UInt64] = []
    private var stepForwardCallsStorage: [UInt64] = []
    private var selectHistoricalSnapshotCallsStorage: [(UInt64, UInt64)] = []
    private var returnToLiveCallsStorage: [UInt64] = []
    private var setHistoricalBudgetCallsStorage: [UInt32] = []
    private var stepBackwardHandlerStorage: ((UInt64) -> DebugHistoricalSnapshot?)?
    private var stepForwardHandlerStorage: ((UInt64) -> DebugHistoricalSnapshot?)?
    private var returnToLiveStateStorage: HistoricalNavigationState?

    var historicalNavigationCalls: [UInt64] { locked { historicalNavigationCallsStorage } }
    var listHistoricalSnapshotsCalls: [UInt64] { locked { listHistoricalSnapshotsCallsStorage } }
    var stepBackwardCalls: [UInt64] { locked { stepBackwardCallsStorage } }
    var stepForwardCalls: [UInt64] { locked { stepForwardCallsStorage } }
    var selectHistoricalSnapshotCalls: [(UInt64, UInt64)] { locked { selectHistoricalSnapshotCallsStorage } }
    var returnToLiveCalls: [UInt64] { locked { returnToLiveCallsStorage } }
    var setHistoricalBudgetCalls: [UInt32] { locked { setHistoricalBudgetCallsStorage } }

    func setHistoricalNavigationState(_ state: HistoricalNavigationState, for sessionID: UInt64) {
        locked { navigationStateBySessionStorage[sessionID] = state }
    }

    func setHistoricalSnapshots(_ snapshots: [DebugHistoricalSnapshot], for sessionID: UInt64) {
        locked { snapshotsBySessionStorage[sessionID] = snapshots }
    }

    func setStepBackwardHandler(_ handler: @escaping (UInt64) -> DebugHistoricalSnapshot?) {
        locked { stepBackwardHandlerStorage = handler }
    }

    func setStepForwardHandler(_ handler: @escaping (UInt64) -> DebugHistoricalSnapshot?) {
        locked { stepForwardHandlerStorage = handler }
    }

    func setReturnToLiveState(_ state: HistoricalNavigationState?) {
        locked { returnToLiveStateStorage = state }
    }

    func historicalNavigationState(sessionID: UInt64) -> HistoricalNavigationState {
        locked {
            historicalNavigationCallsStorage.append(sessionID)
            if let configured = navigationStateBySessionStorage[sessionID] {
                return configured
            }
            return HistoricalNavigationState(
                activeSnapshotIndex: nil,
                totalSnapshots: UInt32(snapshotsBySessionStorage[sessionID]?.count ?? 0),
                evictedCount: 0,
                liveReverseExecutionSupported: false,
                liveReverseExplanation: "Read-only historical snapshots."
            )
        }
    }

    func listHistoricalSnapshots(sessionID: UInt64) -> [DebugHistoricalSnapshot] {
        locked {
            listHistoricalSnapshotsCallsStorage.append(sessionID)
            return snapshotsBySessionStorage[sessionID] ?? []
        }
    }

    func stepBackward(sessionID: UInt64) -> DebugHistoricalSnapshot? {
        let handler = locked { () -> ((UInt64) -> DebugHistoricalSnapshot?)? in
            stepBackwardCallsStorage.append(sessionID)
            return stepBackwardHandlerStorage
        }
        return handler?(sessionID)
    }

    func stepForward(sessionID: UInt64) -> DebugHistoricalSnapshot? {
        let handler = locked { () -> ((UInt64) -> DebugHistoricalSnapshot?)? in
            stepForwardCallsStorage.append(sessionID)
            return stepForwardHandlerStorage
        }
        return handler?(sessionID)
    }

    func selectHistoricalSnapshot(
        sessionID: UInt64,
        snapshotID: UInt64
    ) -> DebugHistoricalSnapshot? {
        locked {
            selectHistoricalSnapshotCallsStorage.append((sessionID, snapshotID))
            return snapshotsBySessionStorage[sessionID]?.first { $0.snapshotID == snapshotID }
        }
    }

    func returnToLive(sessionID: UInt64) -> HistoricalNavigationState {
        locked {
            returnToLiveCallsStorage.append(sessionID)
            if let configured = returnToLiveStateStorage { return configured }
            return HistoricalNavigationState(
                activeSnapshotIndex: nil,
                totalSnapshots: UInt32(snapshotsBySessionStorage[sessionID]?.count ?? 0),
                evictedCount: 0,
                liveReverseExecutionSupported: false,
                liveReverseExplanation: "Read-only historical snapshots."
            )
        }
    }

    func setHistoricalBudget(limit: UInt32) {
        locked { setHistoricalBudgetCallsStorage.append(limit) }
    }

    // MARK: Diagnostic Tools

    private var timelineEventsBySessionStorage: [UInt64: [DiagnosticTimelineEvent]] = [:]
    private var timelineEvictionInfoStorage: [UInt64: DebugTimelineEvictionInfo] = [:]
    private var timelineQueryCallsStorage: [TimelineQueryCall] = []
    private var telemetryBySessionStorage: [UInt64: [DiagnosticTelemetrySample]] = [:]
    private var telemetryQueryCallsStorage: [TelemetryQueryCall] = []
    private var telemetryRecordingCallsStorage: [(UInt64, Bool)] = []
    private var cpuProfilingCallsStorage: [(UInt64, Bool)] = []
    private var cpuProfilingResultStorage: ((UInt64, Bool) -> Bool)?
    private var cpuRecordingBySessionStorage: [UInt64: Bool] = [:]
    private var cpuProfileCallsStorage: [CpuProfileCall] = []
    private var cpuProfileHandlerStorage: ((UInt64, UInt64?, UInt64?, Bool, Bool) -> CpuProfileSnapshot)?
    private var memorySnapshotsBySessionStorage: [UInt64: [MemorySnapshotSummary]] = [:]
    private var takeMemorySnapshotHandlerStorage: ((UInt64) -> MemorySnapshotSummary)?
    private var compareMemoryHandlerStorage: ((UInt64, UInt64, UInt64?, String?, Bool) -> MemorySnapshotComparison)?
    private var memoryCompareCallsStorage: [MemoryCompareCall] = []
    private var applicationInputStorage: [UInt64: ApplicationInputStatus] = [:]
    private var sentInputStorage: [String] = []
    var sentInput: [String] { locked { sentInputStorage } }
    func setApplicationInput(_ status: ApplicationInputStatus) {
        locked { applicationInputStorage[status.sessionId] = status }
    }
    func applicationInput(sessionID: UInt64) -> ApplicationInputStatus {
        locked {
            applicationInputStorage[sessionID] ?? ApplicationInputStatus(
                sessionId: sessionID, state: .unsupported, processGeneration: 0,
                processId: nil, message: "Application input is not available."
            )
        }
    }
    func sendApplicationInput(
        sessionID: UInt64, processGeneration: UInt64, line: String
    ) -> ApplicationInputResult {
        locked {
            sentInputStorage.append("\(sessionID):\(processGeneration):\(line)")
            return ApplicationInputResult(accepted: true, state: .available, message: "Sent.")
        }
    }
    private var webLaunchStorage: [UInt64: DebugWebLaunchSnapshot] = [:]
    private var webRechecksStorage: [UInt64] = []
    var webRechecks: [UInt64] { locked { webRechecksStorage } }
    func setWebLaunch(_ state: DebugWebLaunchSnapshot) {
        locked { webLaunchStorage[state.sessionId] = state }
    }
    func webLaunchState(sessionID: UInt64) -> DebugWebLaunchSnapshot? {
        locked { webLaunchStorage[sessionID] }
    }
    func recheckWebLaunchCertificate(sessionID: UInt64) -> DebugWebLaunchSnapshot? {
        locked {
            webRechecksStorage.append(sessionID)
            return webLaunchStorage[sessionID]
        }
    }
    func objectIDLimitation() -> String { "Object IDs are not supported by this debugger." }
    private var cpuFrameResolutionStorage: CpuFrameSourceResolution?
    func setCPUFrameResolution(_ resolution: CpuFrameSourceResolution) {
        locked { cpuFrameResolutionStorage = resolution }
    }
    func resolveCPUFrameSource(
        sessionID: UInt64,
        identity: CpuFrameSourceIdentity?,
        isExternalCode: Bool,
        isUnresolved: Bool
    ) -> CpuFrameSourceResolution {
        locked {
            cpuFrameResolutionStorage ?? CpuFrameSourceResolution(
                sessionId: sessionID, resolved: false, location: nil,
                unavailableReason: .externalCode, message: "This frame is external code."
            )
        }
    }
    private var nextMemorySnapshotID: UInt64 = 1

    var timelineQueryCalls: [TimelineQueryCall] { locked { timelineQueryCallsStorage } }
    var telemetryQueryCalls: [TelemetryQueryCall] { locked { telemetryQueryCallsStorage } }
    var telemetryRecordingCalls: [(UInt64, Bool)] { locked { telemetryRecordingCallsStorage } }
    var cpuProfilingCalls: [(UInt64, Bool)] { locked { cpuProfilingCallsStorage } }
    var cpuProfileCalls: [CpuProfileCall] { locked { cpuProfileCallsStorage } }
    var memoryCompareCalls: [MemoryCompareCall] { locked { memoryCompareCallsStorage } }

    func setTimelineEvents(
        _ events: [DiagnosticTimelineEvent],
        eviction: DebugTimelineEvictionInfo = DebugTimelineEvictionInfo(),
        for sessionID: UInt64
    ) {
        locked {
            timelineEventsBySessionStorage[sessionID] = events
            timelineEvictionInfoStorage[sessionID] = eviction
        }
    }

    func setTelemetrySamples(_ samples: [DiagnosticTelemetrySample], for sessionID: UInt64) {
        locked { telemetryBySessionStorage[sessionID] = samples }
    }

    func setCPUProfilingResult(_ handler: @escaping (UInt64, Bool) -> Bool) {
        locked { cpuProfilingResultStorage = handler }
    }

    func setCPUProfileHandler(
        _ handler: @escaping (UInt64, UInt64?, UInt64?, Bool, Bool) -> CpuProfileSnapshot
    ) {
        locked { cpuProfileHandlerStorage = handler }
    }

    func setMemorySnapshots(_ snapshots: [MemorySnapshotSummary], for sessionID: UInt64) {
        locked { memorySnapshotsBySessionStorage[sessionID] = snapshots }
    }

    func setTakeMemorySnapshotHandler(_ handler: @escaping (UInt64) -> MemorySnapshotSummary) {
        locked { takeMemorySnapshotHandlerStorage = handler }
    }

    func setCompareMemoryHandler(
        _ handler: @escaping (UInt64, UInt64, UInt64?, String?, Bool) -> MemorySnapshotComparison
    ) {
        locked { compareMemoryHandlerStorage = handler }
    }

    func queryTimelineEvents(
        sessionID: UInt64,
        categories: [DiagnosticEventCategory],
        search: String?,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?
    ) -> [DiagnosticTimelineEvent] {
        locked {
            timelineQueryCallsStorage.append(
                TimelineQueryCall(
                    sessionID: sessionID,
                    categories: categories,
                    search: search,
                    rangeStartMs: rangeStartMs,
                    rangeEndMs: rangeEndMs
                )
            )
            let events = timelineEventsBySessionStorage[sessionID] ?? []
            let trimmed = search?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return events.filter { event in
                if !categories.isEmpty && !categories.contains(event.category) { return false }
                if !trimmed.isEmpty
                    && !event.title.localizedCaseInsensitiveContains(trimmed)
                    && !event.detail.localizedCaseInsensitiveContains(trimmed) {
                    return false
                }
                if let rangeStartMs, event.relativeMs < rangeStartMs { return false }
                if let rangeEndMs, event.relativeMs > rangeEndMs { return false }
                return true
            }
        }
    }

    func timelineEvictionInfo(sessionID: UInt64) -> DebugTimelineEvictionInfo {
        locked { timelineEvictionInfoStorage[sessionID] ?? DebugTimelineEvictionInfo() }
    }

    func telemetrySamples(
        sessionID: UInt64,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?
    ) -> [DiagnosticTelemetrySample] {
        locked {
            telemetryQueryCallsStorage.append(
                TelemetryQueryCall(
                    sessionID: sessionID,
                    rangeStartMs: rangeStartMs,
                    rangeEndMs: rangeEndMs
                )
            )
            let samples = telemetryBySessionStorage[sessionID] ?? []
            return samples.filter { sample in
                if let rangeStartMs, sample.relativeMs < rangeStartMs { return false }
                if let rangeEndMs, sample.relativeMs > rangeEndMs { return false }
                return true
            }
        }
    }

    func setTelemetryRecording(sessionID: UInt64, recording: Bool) {
        locked { telemetryRecordingCallsStorage.append((sessionID, recording)) }
    }

    func setCPUProfiling(sessionID: UInt64, enabled: Bool) -> Bool {
        locked {
            cpuProfilingCallsStorage.append((sessionID, enabled))
            if let handler = cpuProfilingResultStorage {
                return handler(sessionID, enabled)
            }
            cpuRecordingBySessionStorage[sessionID] = enabled
            return true
        }
    }

    func getCPUProfile(
        sessionID: UInt64,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?,
        justMyCode: Bool,
        showExternalCode: Bool
    ) -> CpuProfileSnapshot {
        let handler = locked { () -> ((UInt64, UInt64?, UInt64?, Bool, Bool) -> CpuProfileSnapshot)? in
            cpuProfileCallsStorage.append(
                CpuProfileCall(
                    sessionID: sessionID,
                    rangeStartMs: rangeStartMs,
                    rangeEndMs: rangeEndMs,
                    justMyCode: justMyCode,
                    showExternalCode: showExternalCode
                )
            )
            return cpuProfileHandlerStorage
        }
        if let handler {
            return handler(sessionID, rangeStartMs, rangeEndMs, justMyCode, showExternalCode)
        }
        return locked {
            CpuProfileSnapshot(
                sessionID: sessionID,
                isRecording: cpuRecordingBySessionStorage[sessionID] ?? false
            )
        }
    }

    func takeMemorySnapshot(sessionID: UInt64) -> MemorySnapshotSummary {
        let handler = locked { takeMemorySnapshotHandlerStorage }
        if let handler { return handler(sessionID) }
        return locked {
            let id = nextMemorySnapshotID
            nextMemorySnapshotID += 1
            let summary = MemorySnapshotSummary(
                snapshotID: id,
                sessionID: sessionID,
                timestampMs: id,
                relativeMs: id,
                totalObjects: 100,
                totalHeapBytes: 4096,
                status: "complete"
            )
            memorySnapshotsBySessionStorage[sessionID, default: []].append(summary)
            return summary
        }
    }

    func listMemorySnapshots(sessionID: UInt64) -> [MemorySnapshotSummary] {
        locked { memorySnapshotsBySessionStorage[sessionID] ?? [] }
    }

    func compareMemorySnapshots(
        sessionID: UInt64,
        snapshotID: UInt64,
        baselineSnapshotID: UInt64?,
        search: String?,
        hideSystemTypes: Bool
    ) -> MemorySnapshotComparison {
        let handler = locked { () -> ((UInt64, UInt64, UInt64?, String?, Bool) -> MemorySnapshotComparison)? in
            memoryCompareCallsStorage.append(
                MemoryCompareCall(
                    sessionID: sessionID,
                    snapshotID: snapshotID,
                    baselineSnapshotID: baselineSnapshotID,
                    search: search,
                    hideSystemTypes: hideSystemTypes
                )
            )
            return compareMemoryHandlerStorage
        }
        if let handler {
            return handler(sessionID, snapshotID, baselineSnapshotID, search, hideSystemTypes)
        }
        return MemorySnapshotComparison(
            sessionID: sessionID,
            snapshotID: snapshotID,
            baselineSnapshotID: baselineSnapshotID,
            rows: []
        )
    }

    // MARK: Hot Reload

    private var hotReloadResultsQueue: [HotReloadApplyResult] = []
    private var hotReloadHandlerStorage: ((UInt64, [DebugEnvVar]) -> HotReloadApplyResult)?
    private var hotReloadCallsStorage: [HotReloadCall] = []

    var hotReloadCalls: [HotReloadCall] { locked { hotReloadCallsStorage } }

    func queueHotReloadResult(_ result: HotReloadApplyResult) {
        locked { hotReloadResultsQueue.append(result) }
    }

    func setHotReloadHandler(
        _ handler: @escaping (UInt64, [DebugEnvVar]) -> HotReloadApplyResult
    ) {
        locked { hotReloadHandlerStorage = handler }
    }

    func applyHotReload(
        sessionID: UInt64,
        updatedFiles: [DebugEnvVar]
    ) -> HotReloadApplyResult {
        let handler = locked { () -> ((UInt64, [DebugEnvVar]) -> HotReloadApplyResult)? in
            hotReloadCallsStorage.append(HotReloadCall(sessionID: sessionID, updatedFiles: updatedFiles))
            return hotReloadHandlerStorage
        }
        if let handler {
            return handler(sessionID, updatedFiles)
        }
        return locked {
            if !hotReloadResultsQueue.isEmpty { return hotReloadResultsQueue.removeFirst() }
            return HotReloadApplyResult(
                sessionId: sessionID,
                applied: true,
                appliedFileCount: UInt32(updatedFiles.count),
                outcome: .applied,
                summary: "Applied \(updatedFiles.count) file(s).",
                rudeEdits: [],
                requiresRebuildAndRestart: false,
                errorMessage: nil
            )
        }
    }
}

// MARK: - Fixtures

private func makeSnapshot(
    sessionID: UInt64 = 1,
    workspacePath: String = "/work",
    projectName: String = "Harbor.Api",
    processName: String = "Harbor.Api",
    pid: UInt32? = 1234,
    ownership: DebugSessionOwnership = .launched,
    stage: DebugSessionStage = .paused,
    stopGeneration: UInt64 = 1,
    stopReason: DebugStopReason? = .breakpoint,
    activeThreadID: Int64? = 10,
    activeFrameID: Int64? = 100,
    currentFile: String? = "/work/OrderService.cs",
    currentLine: UInt32? = 25,
    currentColumn: UInt32? = 9,
    elapsedSinceResumeMs: UInt64? = 420,
    inFlightCommand: String? = nil,
    activeStep: String? = nil,
    hotReloadSupported: Bool = true,
    functionBreakpointsSupported: Bool = true,
    exceptionFiltersSupported: Bool = true,
    setVariableSupported: Bool = true,
    summaryMessage: String = "Paused.",
    errorMessage: String? = nil,
    hasUnseenBackgroundStop: Bool = false
) -> DebugSessionSnapshot {
    DebugSessionSnapshot(
        workspacePath: workspacePath,
        sessionId: sessionID,
        projectName: projectName,
        processName: processName,
        pid: pid,
        ownership: ownership,
        stage: stage,
        stopGeneration: stopGeneration,
        stopReason: stopReason,
        activeThreadId: activeThreadID,
        activeFrameId: activeFrameID,
        currentFile: currentFile,
        currentLine: currentLine,
        currentColumn: currentColumn,
        elapsedSinceResumeMs: elapsedSinceResumeMs,
        inFlightCommand: inFlightCommand,
        activeStep: activeStep,
        hotReloadSupported: hotReloadSupported,
        functionBreakpointsSupported: functionBreakpointsSupported,
        exceptionFiltersSupported: exceptionFiltersSupported,
        setVariableSupported: setVariableSupported,
        summaryMessage: summaryMessage,
        errorMessage: errorMessage,
        hasUnseenBackgroundStop: hasUnseenBackgroundStop
    )
}

private func makeFrame(
    stopGeneration: UInt64 = 1,
    threadID: Int64 = 10,
    frameID: Int64 = 100,
    moduleName: String = "Harbor.Api",
    methodSignature: String = "OrderService.CreateAsync()",
    sourceFile: String? = "/work/OrderService.cs",
    sourceLine: UInt32? = 25,
    sourceColumn: UInt32? = 9,
    isExternalCode: Bool = false,
    hasSource: Bool = true
) -> DebugStackFrame {
    DebugStackFrame(
        stopGeneration: stopGeneration,
        threadID: threadID,
        frameID: frameID,
        moduleName: moduleName,
        methodSignature: methodSignature,
        sourceFile: sourceFile,
        sourceLine: sourceLine,
        sourceColumn: sourceColumn,
        isExternalCode: isExternalCode,
        hasSource: hasSource
    )
}

private func makeBreakpoint(
    id: String = "bp-1",
    kind: BreakpointKind = .source,
    canonicalPath: String? = "/work/OrderService.cs",
    requestedLine: UInt32? = 25,
    boundLine: UInt32? = 25,
    functionName: String? = nil,
    enabled: Bool = true,
    condition: String? = nil,
    hitCountOperator: DebugHitCountOperator? = nil,
    hitCountValue: UInt32? = nil,
    verificationState: DebugBreakpointVerificationState = .verified,
    verificationMessage: String? = nil,
    sessionID: UInt64? = nil,
    resolvedSourcePath: String? = nil
) -> SessionBreakpoint {
    SessionBreakpoint(
        id: id,
        kind: kind,
        canonicalPath: canonicalPath,
        requestedLine: requestedLine,
        boundLine: boundLine,
        functionName: functionName,
        enabled: enabled,
        condition: condition,
        hitCountOperator: hitCountOperator,
        hitCountValue: hitCountValue,
        verificationState: verificationState,
        verificationMessage: verificationMessage,
        sessionId: sessionID,
        resolvedSourcePath: resolvedSourcePath
    )
}


private func makeWatch(
    id: String = "watch-1",
    expression: String = "order.Total",
    value: String = "10",
    typeName: String = "decimal"
) -> DebugWatchEntry {
    DebugWatchEntry(
        id: id,
        expression: expression,
        value: value,
        typeName: typeName,
        isStale: false
    )
}

private func makePinned(
    id: String = "pin-1",
    canonicalPath: String = "/work/OrderService.cs",
    line: UInt32 = 25,
    expression: String = "order",
    note: String = "",
    offsetX: Double = 0,
    offsetY: Double = 0,
    collapsed: Bool = false,
    value: String = "Order #1",
    isAvailable: Bool = true
) -> PinnedDataTipRecord {
    PinnedDataTipRecord(
        id: id,
        canonicalPath: canonicalPath,
        line: line,
        expression: expression,
        note: note,
        offsetX: offsetX,
        offsetY: offsetY,
        collapsed: collapsed,
        value: value,
        isAvailable: isAvailable
    )
}

private func makeExceptionHelper(
    sessionID: UInt64 = 1,
    stopGeneration: UInt64 = 1,
    exceptionType: String = "System.NullReferenceException",
    message: String = "Object reference not set to an instance of an object.",
    breakWhenThrown: Bool = false,
    sourceFile: String = "/work/OrderService.cs",
    sourceLine: UInt32 = 25
) -> ExceptionHelperInfo {
    ExceptionHelperInfo(
        sessionId: sessionID,
        stopGeneration: stopGeneration,
        threadId: 10,
        breakStatus: "thrown",
        exceptionType: exceptionType,
        message: message,
        failureDetail: "at OrderService.CreateAsync() in OrderService.cs:line 25",
        sourceFile: sourceFile,
        sourceLine: sourceLine,
        innerExceptions: [
            InnerExceptionSummary(
                exceptionType: "System.InvalidOperationException",
                message: "Inner failure",
                stackTrace: nil,
                variablesReference: 0
            )
        ],
        exceptionVariablesRef: 77,
        breakWhenThrownEnabled: breakWhenThrown
    )
}

private func makeTimelineEvent(
    id: UInt64 = 1,
    sessionID: UInt64 = 1,
    relativeMs: UInt64 = 100,
    category: DiagnosticEventCategory = .breakpoint,
    title: String = "Breakpoint hit",
    detail: String = "OrderService.cs:25"
) -> DiagnosticTimelineEvent {
    DiagnosticTimelineEvent(
        id: id,
        sessionId: sessionID,
        timestampMs: 1_700_000_000_000 + relativeMs,
        relativeMs: relativeMs,
        elapsedMs: relativeMs,
        category: category,
        title: title,
        detail: detail,
        sourceFile: "/work/OrderService.cs",
        sourceLine: 25,
        snapshotId: nil
    )
}

private func makeTelemetrySample(
    sessionID: UInt64 = 1,
    relativeMs: UInt64 = 100,
    cpuPercentHundredths: UInt32 = 1250,
    processMemoryBytes: UInt64 = 104_857_600
) -> DiagnosticTelemetrySample {
    DiagnosticTelemetrySample(
        sessionId: sessionID,
        timestampMs: 1_700_000_000_000 + relativeMs,
        relativeMs: relativeMs,
        processMemoryBytes: processMemoryBytes,
        gcHeapBytes: 52_428_800,
        cpuPercentHundredths: cpuPercentHundredths,
        isGap: false,
        gcGeneration: 0
    )
}

private func makeMemorySnapshot(
    snapshotID: UInt64 = 1,
    sessionID: UInt64 = 1,
    relativeMs: UInt64? = nil,
    status: String = "complete"
) -> MemorySnapshotSummary {
    let offset = relativeMs ?? snapshotID
    return MemorySnapshotSummary(
        snapshotID: snapshotID,
        sessionID: sessionID,
        timestampMs: offset,
        relativeMs: offset,
        totalObjects: 100,
        totalHeapBytes: 4096,
        status: status
    )
}

private func makeHistoricalSnapshot(
    snapshotID: UInt64 = 1,
    sessionID: UInt64 = 1,
    stopGeneration: UInt64 = 1,
    reason: DebugStopReason = .breakpoint,
    elapsedMs: UInt64? = 420,
    frames: [DebugStackFrame] = [makeFrame()],
    locals: [DebugVariableNode] = [
        DebugVariableNode(id: "local:1", name: "order", value: "Order #1", typeName: "Order")
    ],
    autos: [DebugVariableNode] = [
        DebugVariableNode(id: "auto:1", name: "total", value: "149.90", typeName: "decimal")
    ]
) -> DebugHistoricalSnapshot {
    DebugHistoricalSnapshot(
        snapshotID: snapshotID,
        sessionID: sessionID,
        stopGeneration: stopGeneration,
        timestampMs: 1_700_000_000_000 + snapshotID,
        reason: reason,
        sourceFile: "/work/OrderService.cs",
        sourceLine: 25,
        elapsedMs: elapsedMs,
        activeThreadID: 10,
        frames: frames,
        locals: locals,
        autos: autos
    )
}

private func makeHotReloadResult(
    sessionID: UInt64 = 1,
    applied: Bool = true,
    appliedFileCount: UInt32 = 1,
    summary: String = "Applied 1 change.",
    rudeEdits: [HotReloadRudeEdit] = [],
    requiresRebuildAndRestart: Bool = false,
    errorMessage: String? = nil
) -> HotReloadApplyResult {
    HotReloadApplyResult(
        sessionId: sessionID,
        applied: applied,
        appliedFileCount: appliedFileCount,
        outcome: applied ? .applied : .rejected,
        summary: summary,
        rudeEdits: rudeEdits,
        requiresRebuildAndRestart: requiresRebuildAndRestart,
        errorMessage: errorMessage
    )
}

@MainActor
private func settleMainActor() async {
    for _ in 0..<10 {
        await Task.yield()
    }
}

// MARK: - Lifecycle, toolbar, sessions & isolation

extension DesktopAppKitTestSuite {
// Keep timed MainActor handshakes separate from shared AppKit run-loop drains.
@Suite(.serialized)
@MainActor
struct DebugAutosBufferTests {
    @Test("Delayed Autos replies cannot replace a newer session, stop, frame or frame revision",
          .bug("https://github.com/starrybloom/mink/issues/838"), .timeLimit(.minutes(1)),
          arguments: ["session", "stop", "frame", "frameRevision", "attachment"])
    func delayedAutosReply(change: String) async throws {
        let backend = MockDebugBackend()
        let controller = DebugController()
        backend.setCallStack([makeFrame(), makeFrame(frameID: 101, sourceFile: "/work/Caller.cs")])
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(makeSnapshot()))
        await settleMainActor()
        try #require(controller.selectedFrameID == 100)

        var requestedFiles: [String] = []
        controller.sourceTextForFile = { path in
            MainActor.assertIsolated()
            requestedFiles.append(path)
            return "old buffer"
        }
        let started = AsyncStream<Void>.makeStream()
        let returned = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        backend.setVariablesHandler { call in
            #expect(Thread.isMainThread == false)
            let delayed = call.sourceText == "old buffer"
            if delayed {
                started.continuation.yield(())
                #expect(release.wait(timeout: .now() + 10) == .success)
                returned.continuation.yield(())
            }
            return DebugVariablesSnapshot(
                sessionID: call.sessionID, stopGeneration: call.stopGeneration, frameID: call.frameID,
                locals: [DebugVariableNode(id: "local", name: delayed ? "stale" : "fresh", value: "1")],
                autos: [DebugVariableNode(id: "auto", name: delayed ? "stale" : "fresh", value: "1")]
            )
        }
        backend.useUnorderedCallExecutor()
        controller.selectFrame(100, navigateToSource: false)
        var startIterator = started.stream.makeAsyncIterator()
        try #require(await startIterator.next() != nil)
        #expect(requestedFiles == ["/work/OrderService.cs"])
        #expect(backend.getVariablesCalls.last?.sourceText == "old buffer")
        controller.sourceTextForFile = { _ in "new buffer" }

        switch change {
        case "session":
            backend.setSession(makeSnapshot(sessionID: 2))
            controller.selectSession(sessionID: 2)
        case "stop":
            backend.setCallStack([makeFrame(stopGeneration: 2)])
            backend.emit(.sessionUpdated(makeSnapshot(stopGeneration: 2)))
        case "frame":
            controller.selectFrame(101, navigateToSource: false)
        case "frameRevision":
            controller.selectFrame(101, navigateToSource: false)
            controller.selectFrame(100, navigateToSource: false)
        default:
            controller.detachBackend()
            controller.attachBackend(backend, workspaceRoot: "/work")
            backend.emit(.sessionUpdated(makeSnapshot()))
        }
        for _ in 0..<200 {
            if controller.autos.map(\.name) == ["fresh"] { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.autos.map(\.name) == ["fresh"])
        #expect(backend.getVariablesCalls.last?.sourceText == "new buffer")
        release.signal()
        var returnIterator = returned.stream.makeAsyncIterator()
        try #require(await returnIterator.next() != nil)
        try await Task.sleep(for: .milliseconds(30))
        await settleMainActor()
        #expect(controller.autos.map(\.name) == ["fresh"])
        #expect(controller.locals.map(\.name) == ["fresh"])
    }
}

}

extension DesktopAppKitTestSuite {
@Suite(.serialized)
@MainActor
struct DebugPinnedDataTipReloadTests {
    @Test("An expanded pinned DataTip reloads its members when its frame is shown again (#1086)",
          arguments: [false, true])
    func expandedPinReloadsAfterFrameSwitch(collapsedMeanwhile: Bool) async throws {
        _ = NSApplication.shared
        let file = "/workspace/Program.cs"
        let backend = MockDebugBackend()
        let controller = DebugController()
        backend.setCallStack([
            makeFrame(frameID: 100, sourceFile: file),
            makeFrame(frameID: 101, sourceFile: file),
        ])
        controller.attachBackend(backend, workspaceRoot: "/workspace")
        defer { controller.detachBackend() }
        func pin(available: Bool, collapsed: Bool = false) -> PinnedDataTipRecord {
            PinnedDataTipRecord(
                id: "pin-list", canonicalPath: file, line: 2, expression: "orders", collapsed: collapsed,
                value: "Count = 1", variablesReference: available ? 7 : 0,
                hasChildren: available, isAvailable: available
            )
        }
        backend.setPinnedDataTips([pin(available: true)])
        backend.setExpandResult(
            [DebugVariableNode(id: "first", name: "[0]", value: "first-order")], forReference: 7
        )
        backend.emit(.sessionUpdated(makeSnapshot()))
        await settleMainActor()
        try #require(controller.selectedFrameID == 100)

        let helper = AccessibilityAuditHelper(
            rootView: DebugEditorOverlayHostView(
                controller: controller, filePath: file, lineYPosition: { _ in 20 }, showModalSheets: false
            ),
            size: CGSize(width: 800, height: 600)
        )
        defer {
            helper.window.close()
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }
        func element(_ identifier: String, in object: NSObject) -> NSObject? {
            var visited = Set<ObjectIdentifier>()
            var pending: [NSObject] = [object]
            while let next = pending.popLast() {
                guard visited.insert(ObjectIdentifier(next)).inserted else { continue }
                let selector = NSSelectorFromString("accessibilityIdentifier")
                if next.responds(to: selector),
                   next.perform(selector)?.takeUnretainedValue() as? String == identifier {
                    return next
                }
                let children = NSSelectorFromString("accessibilityChildren")
                if next.responds(to: children),
                   let found = next.perform(children)?.takeUnretainedValue() as? [NSObject] {
                    pending += found
                }
                if let view = next as? NSView { pending += view.subviews }
            }
            return nil
        }
        func refresh() {
            for _ in 0..<5 {
                AccessibilityAuditHelper.drainMainRunLoopStop()
                helper.hostingView.layoutSubtreeIfNeeded()
            }
        }
        func shownText() -> String {
            helper.snapshotElements()
                .flatMap { [$0.label, $0.title, $0.value] }
                .compactMap { $0 }
                .joined(separator: "\n")
        }
        func press(_ identifier: String) throws {
            _ = helper.snapshotElements()
            let control = try #require(element(identifier, in: helper.hostingView))
            control.perform(NSSelectorFromString("accessibilityPerformPress"))
            refresh()
        }

        try press("debug.pinnedTip.expandChildren.pin-list")
        #expect(shownText().contains("first-order"))

        backend.setPinnedDataTips([pin(available: false)])
        controller.selectFrame(101, navigateToSource: false)
        refresh()
        #expect(!shownText().contains("first-order"))
        if collapsedMeanwhile {
            controller.togglePinnedDataTipCollapsed(id: "pin-list")
            refresh()
        }

        backend.setPinnedDataTips([pin(available: true, collapsed: collapsedMeanwhile)])
        controller.selectFrame(100, navigateToSource: false)
        refresh()
        if collapsedMeanwhile {
            controller.togglePinnedDataTipCollapsed(id: "pin-list")
            refresh()
        }
        #expect(shownText().contains("first-order"))
    }
}

@Suite(.serialized)
@MainActor
struct DebugPinnedDataTipStackingTests {
    @Test("Pinned DataTip cards on the same or nearby lines do not cover each other (#1087)",
          arguments: [(UInt32(8), UInt32(8)), (8, 12), (24, 24)])
    func pinnedCardsDoNotOverlap(first: UInt32, second: UInt32) throws {
        _ = NSApplication.shared
        let file = "/workspace/Program.cs"
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/workspace")
        defer { controller.detachBackend() }
        controller.pinDataTip(filePath: file, line: first, expression: "subtotal")
        controller.pinDataTip(filePath: file, line: second, expression: "tax")
        try #require(controller.pinnedDataTips.count == 2)

        // Line 24 sits at the bottom of the viewport, so its cards can only stack upwards.
        let helper = AccessibilityAuditHelper(
            rootView: DebugEditorOverlayHostView(
                controller: controller, filePath: file,
                lineYPosition: { CGFloat($0 - 1) * 21 }, showModalSheets: false
            ),
            size: CGSize(width: 800, height: 520)
        )
        defer {
            helper.window.close()
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }
        for _ in 0..<5 {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            helper.hostingView.layoutSubtreeIfNeeded()
        }
        let elements = helper.snapshotElements()
        let frames = try controller.pinnedDataTips.map { tip in
            try #require(elements.first { $0.identifier == "debug.pinnedTip.card.\(tip.id)" }).frame
        }
        #expect(!frames[0].intersects(frames[1]), "\(frames)")
        let window = helper.window.frame
        #expect(window.contains(frames[0]) && window.contains(frames[1]), "\(frames) in \(window)")
    }

    @Test("A dragged card keeps its place and a new pin stacks clear of it (#1087)")
    func draggedCardIsAnObstacle() {
        typealias Card = DebugEditorOverlayHostLayout.PinnedDataTipCard
        let anchor = CGPoint(x: 400, y: 100)
        let viewport = CGSize(width: 800, height: 600)
        func origins(_ cards: [Card]) -> [String: CGPoint] {
            DebugEditorOverlayHostLayout.pinnedDataTipOrigins(cards, width: 292, viewportSize: viewport)
        }
        let dragged = Card(id: "a", anchor: anchor, height: 96, savedOffset: CGPoint(x: -10, y: 20))
        let placed = origins([dragged, Card(id: "b", anchor: anchor, height: 96)])
        #expect(placed["a"] == CGPoint(x: 390, y: 120))
        #expect(placed["b"] == CGPoint(x: 400, y: 222))
        // With nothing in the way a card stays on its line.
        #expect(origins([Card(id: "b", anchor: anchor, height: 96)])["b"] == anchor)
    }
}

@Suite(.serialized)
@MainActor
struct DebugDiagnosticColumnTests {
    @Test("CPU figures stay on one line in a narrow panel (#1095)")
    func cpuFiguresStayOnOneLine() async throws {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(paused)
        backend.setCPUProfileHandler { session, _, _, _, _ in
            CpuProfileSnapshot(
                sessionID: session, isRecording: false, rangeStartMs: 0, rangeEndMs: 45_000,
                totalSamples: 19_000, hotPaths: [],
                callTree: [CpuProfileNode(
                    id: "root", functionName: "Program.<Main>$", totalCpuMs: 45_000, totalCpuPercent: 100,
                    selfCpuMs: 12_345, selfCpuPercent: 27.4
                )]
            )
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        controller.activeDiagnosticTab = .cpuUsage
        controller.refreshCPUProfile()
        await settleMainActor()
        try #require(controller.cpuProfileSnapshot != nil)

        let elements = AccessibilityAuditHelper.audit(
            DebugDiagnosticToolsView(controller: controller), size: CGSize(width: 470, height: 600)
        )
        for figure in ["100.0% · 45000 ms", "27.4% · 12345 ms"] {
            let cell = try #require(elements.first { ($0.value ?? $0.label) == figure },
                                    "\(elements.compactMap { $0.value ?? $0.label })")
            #expect(cell.frame.height < 20, "\(figure) is \(cell.frame.height) pt tall")
        }
        let name = try #require(elements.first { ($0.value ?? $0.label) == "Program.<Main>$" })
        #expect(name.frame.width >= 90, "\(name.frame.width)")
    }

    @Test("Memory Usage type names stay readable in a narrow panel (#1096)")
    func memoryTypeNamesAreReadable() async throws {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(paused)
        backend.setMemorySnapshots([makeMemorySnapshot(snapshotID: 1)], for: 1)
        backend.setCompareMemoryHandler { session, snapshotID, baselineID, _, _ in
            MemorySnapshotComparison(sessionID: session, snapshotID: snapshotID, baselineSnapshotID: baselineID,
                rows: ["System.Byte[]", "System.String", "System.Reflection.RuntimeParameterInfo"].map {
                    MemoryHeapTypeRow(typeName: $0, count: 10, shallowSizeBytes: 1000, isSystemType: true)
                })
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        controller.refreshMemorySnapshots()
        controller.compareMemorySnapshots(snapshotID: 1, baselineID: nil)
        controller.activeDiagnosticTab = .memoryUsage

        let elements = AccessibilityAuditHelper.audit(
            DebugDiagnosticToolsView(controller: controller), size: CGSize(width: 470, height: 600)
        )
        let shown = elements.compactMap { $0.value ?? $0.label }
        #expect(shown.contains("byte[]"), "\(shown)")
        #expect(shown.contains("string"), "\(shown)")
        let long = try #require(elements.first { ($0.value ?? $0.label) == "RuntimeParameterInfo" }, "\(shown)")
        #expect(long.frame.height > 20, "a long name wraps instead of being cut: \(long.frame.height)")
    }
}
}

@Suite("Debug controller lifecycle, toolbar and sessions (#116, #117, #126)")
@MainActor
struct DebugControllerLifecycleTests {
    @Test("attach loads persisted state, subscribes and detach releases the backend")
    func attachAndDetach() async {
        let backend = MockDebugBackend()
        let breakpoint = makeBreakpoint()
        backend.setBreakpoints([breakpoint])
        backend.setExceptionRules([
            ExceptionRule(exceptionType: "System.Exception", breakWhenThrown: true)
        ])
        backend.setWatches([makeWatch()])
        backend.setPinnedDataTips([makePinned()])
        backend.setHistoricalNavigationState(
            HistoricalNavigationState(totalSnapshots: 2, evictedCount: 1),
            for: 1
        )

        let controller = DebugController()
        #expect(controller.activeSession == nil)
        #expect(controller.toolbarDisplayState == .unavailable)

        controller.attachBackend(backend, workspaceRoot: "/work")
        #expect(backend.subscriberCount == 1)
        #expect(controller.breakpoints.map(\.definition) == [breakpoint.definition])
        #expect(controller.breakpoints.map(\.verificationState) == [.pending])
        #expect(controller.exceptionRules.count == 1)
        #expect(controller.exceptionCapabilities != nil)
        #expect(controller.watches.count == 1)
        #expect(controller.pinnedDataTips.count == 1)
        #expect(backend.setHistoricalBudgetCalls == [64])
        #expect(backend.listBreakpointsCalls == [nil])
        #expect(backend.listExceptionRulesCalls == [nil])
        #expect(backend.listWatchesCalls.count == 1)
        #expect(backend.listPinnedCalls.count == 1)
        #expect(controller.historicalSnapshotLimit == 64)

        controller.attachBackend(backend, workspaceRoot: "/work")
        #expect(backend.unsubscribeCalls == 1)
        #expect(backend.subscriberCount == 1)

        controller.detachBackend()
        #expect(backend.unsubscribeCalls == 2)
        #expect(backend.subscriberCount == 0)
        #expect(controller.sessions.isEmpty)
        #expect(controller.activeSessionID == nil)
        #expect(controller.breakpoints.isEmpty)
        #expect(controller.exceptionRules.isEmpty)
        #expect(controller.watches.isEmpty)
        #expect(controller.pinnedDataTips.isEmpty)
        #expect(controller.consoleEntries.isEmpty)

        await settleMainActor()
        controller.detachBackend()
        #expect(backend.unsubscribeCalls == 2)
    }

    @Test("events hop onto the main actor and ignore detached generations")
    func eventsHopToMainActorAndIgnoreStaleGeneration() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        let snapshot = makeSnapshot()
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()
        #expect(controller.activeSessionID == 1)
        #expect(controller.activeSession?.stage == .paused)

        backend.emit(.breakpointsUpdated(makeBreakpointEvent(
            workspacePath: "/work",
            sessionId: nil,
            breakpoints: [makeBreakpoint(id: "bp-live")],
            warningMessage: "Unbound breakpoint"
        )))
        await settleMainActor()
        #expect(controller.breakpoints.map(\.id) == ["bp-live"])
        #expect(controller.breakpointWarningMessage == "Unbound breakpoint")

        controller.detachBackend()
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 9, stopGeneration: 3)))
        await settleMainActor()
        #expect(controller.sessions.isEmpty)
        #expect(controller.activeSessionID == nil)
    }

    @Test("resolveAdapter exposes availability and missing or incompatible adapters show unavailable")
    func adapterResolutionAndUnavailable() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        let available = controller.resolveAdapter()
        #expect(available?.available == true)
        #expect(controller.adapterResolution?.state == "available")
        #expect(backend.resolveAdapterCalls == 1)

        backend.setResolution(DebugAdapterResolution(
            available: false,
            programPath: nil,
            source: "none",
            version: nil,
            hotReloadDir: nil,
            state: "missing",
            message: "netcoredbg was not found."
        ))
        let missing = controller.resolveAdapter()
        #expect(missing?.available == false)
        #expect(controller.adapterResolution?.state == "missing")
        #expect(controller.toolbarDisplayState == .unavailable)

        backend.setResolution(DebugAdapterResolution(
            available: false,
            programPath: "/opt/netcoredbg",
            source: "bundled",
            version: "2.0.0",
            hotReloadDir: nil,
            state: "incompatible",
            message: "Too old."
        ))
        controller.resolveAdapter()
        #expect(controller.adapterResolution?.state == "incompatible")
        #expect(controller.toolbarDisplayState == .unavailable)

        let detached = DebugController()
        #expect(detached.resolveAdapter() == nil)
        #expect(detached.adapterResolution == nil)
        #expect(detached.toolbarDisplayState == .unavailable)
    }

    @Test("Retry refreshes a replaced adapter without starting a debug session")
    func retryAdapterReplacement() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        for state in ["missing", "incompatible", "failed", "available"] {
            backend.setResolution(DebugAdapterResolution(
                available: state == "available",
                programPath: state == "missing" ? nil : "/opt/netcoredbg",
                source: state == "missing" ? "none" : "env",
                state: state
            ))
            await controller.retryAdapterCheck()
            #expect(controller.adapterResolution?.state == state)
            #expect(backend.resolutionWasOnMainThread == false)
            #expect(controller.adapterResolution?.source == (state == "missing" ? "none" : "env"))
            #expect(controller.adapterResolution?.programPath == (state == "missing" ? nil : "/opt/netcoredbg"))
            #expect(controller.isCheckingAdapter == false)
            #expect(controller.sessions.isEmpty)
        }
        #expect(backend.resolveAdapterCalls == 4)
    }

    @Test("Recovery guidance targets Apple silicon and names the debugger override")
    func recoveryGuidance() {
        #expect(DebugAdapterRecovery.guidance.contains("Apple silicon"))
        #expect(DebugAdapterRecovery.guidance.contains("NETCOREDBG_PATH"))
        #expect(DebugAdapterRecovery.guidance.contains("Intel") == false)
    }

    @Test("toolbar display state covers all eight Pencil variants")
    func toolbarStates() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        #expect(controller.toolbarDisplayState == .unavailable)

        backend.emit(.sessionUpdated(makeSnapshot(stage: .starting, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil)))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .starting)

        backend.emit(.sessionUpdated(makeSnapshot(stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .running)

        backend.emit(.sessionUpdated(makeSnapshot(
            stage: .running,
            stopGeneration: 2,
            activeThreadID: nil,
            activeFrameID: nil,
            inFlightCommand: "stepOver"
        )))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .stepping)

        backend.emit(.sessionUpdated(makeSnapshot(stage: .paused, stopGeneration: 3)))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .paused)
        #expect(controller.toolbarDisplayState.allowsContinue)
        #expect(controller.toolbarDisplayState.allowsStepping)
        #expect(!controller.toolbarDisplayState.allowsPause)

        backend.emit(.sessionUpdated(makeSnapshot(stage: .stopping, stopGeneration: 3)))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .stopping)

        backend.emit(.sessionUpdated(makeSnapshot(
            ownership: .attached,
            stage: .running,
            stopGeneration: 4,
            activeThreadID: nil,
            activeFrameID: nil
        )))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .attached)
        #expect(controller.toolbarDisplayState.allowsPause)
        #expect(controller.toolbarDisplayState.allowsContinue)

        backend.emit(.sessionUpdated(makeSnapshot(
            ownership: .attached,
            stage: .paused,
            stopGeneration: 5
        )))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .paused)

        backend.emit(.sessionUpdated(makeSnapshot(
            ownership: .attached,
            stage: .running,
            stopGeneration: 6,
            activeThreadID: nil,
            activeFrameID: nil,
            inFlightCommand: "stepIn"
        )))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .stepping)

        backend.setHistoricalSnapshots([makeHistoricalSnapshot()], for: 1)
        controller.activateHistoricalSnapshot(snapshotID: 1)
        #expect(controller.toolbarDisplayState == .historical)

        backend.emit(.sessionUpdated(makeSnapshot(stage: .exited, stopGeneration: 7)))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .unavailable)
    }

    @Test("Break All stays available while an accepted step runs (#840)", arguments: ["stepOver", "stepIn", "stepOut", "runToLocation"])
    func pauseDuringStep(step: String) async {
        let backend = MockDebugBackend()
        backend.setSession(makeSnapshot(sessionID: 1, stage: .paused))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.selectSession(sessionID: 1)

        backend.emit(.sessionUpdated(makeSnapshot(
            stage: .running, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil, activeStep: step
        )))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .stepping)
        #expect(controller.canPause)
        controller.pauseExecution()
        controller.pauseExecution()
        #expect(backend.pauseCalls == [1])
        #expect(controller.canPause == false)
    }

    @Test("A source-less pause never sends the folded external row as a frame (#840)")
    func sourcelessPause() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(sessionID: 1, activeFrameID: 900, currentFile: nil, currentLine: nil, currentColumn: nil)
        backend.setSession(paused)
        backend.setCallStack([
            makeFrame(frameID: -1, moduleName: "", methodSignature: "[External Code]",
                      sourceFile: nil, sourceLine: nil, sourceColumn: nil, isExternalCode: true),
            makeFrame(frameID: 901),
        ], forThread: 10)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        var opened = 0
        controller.onOpenLocation = { _, _, _ in opened += 1 }
        controller.selectSession(sessionID: 1)
        await settleMainActor()

        #expect(controller.selectedFrameID == 900)
        #expect(opened == 0)
        controller.selectFrame(-1)
        #expect(controller.selectedFrameID == 900)
        let rows = DebugCallStackSupport.buildDisplayItems(
            frames: controller.callStack, activeFrame: controller.activeExecutionFrame,
            selectedCallerFrame: controller.selectedCallerFrame, showExternalCode: false
        )
        guard case .collapsedExternal = rows.first else {
            Issue.record("The folded row must stay folded")
            return
        }
        controller.selectFrame(901)
        #expect(controller.selectedFrameID == 901)
    }

    @Test("launch passes controller preferences and activates the launched session")
    func launchAppliesPreferences() async {
        let backend = MockDebugBackend()
        backend.setLaunchResult(DebugStartResult(started: true, sessionID: 42, message: "Started."))
        let launched = makeSnapshot(sessionID: 42, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(launched)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.justMyCode = false
        controller.stepOverPropertiesAndOperators = false
        controller.hotReloadOnFileSave = true
        controller.diagnosticToolsEnabled = false
        var runStates: [DebugSessionStage?] = []
        controller.onRunStateChanged = { runStates.append($0) }

        let request = DebugLaunchRequest(
            projectPath: "/work/Harbor.Api.csproj",
            targetPath: "/work/Harbor.Api.csproj",
            programPath: "/work/bin/Harbor.Api",
            workingDir: "/work",
            args: ["--port", "5000"],
            env: [DebugEnvVar(key: "DOTNET_ENVIRONMENT", value: "Development")],
            configuration: "Debug",
            framework: "net9.0",
            profileName: "Harbor.Api",
            stopAtEntry: false,
            justMyCode: true,
            stepOverPropertiesAndOperators: true,
            hotReloadEnabled: false,
            diagnosticToolsEnabled: true
        )

        let started = controller.startDebugging(request: request)
        #expect(started)
        #expect(backend.launchCalls.count == 1)
        let sent = backend.launchCalls[0]
        #expect(sent.projectPath == request.projectPath)
        #expect(sent.targetPath == request.targetPath)
        #expect(sent.programPath == request.programPath)
        #expect(sent.workingDir == request.workingDir)
        #expect(sent.args == request.args)
        #expect(sent.env == request.env)
        #expect(sent.configuration == "Debug")
        #expect(sent.framework == "net9.0")
        #expect(sent.profileName == "Harbor.Api")
        #expect(!sent.stopAtEntry)
        #expect(!sent.justMyCode)
        #expect(!sent.stepOverPropertiesAndOperators)
        #expect(sent.hotReloadEnabled)
        #expect(!sent.diagnosticToolsEnabled)
        #expect(controller.activeSessionID == 42)
        #expect(controller.activeSession?.stage == .running)
        #expect(controller.lastErrorMessage == nil)
        #expect(runStates.last == .running)

        backend.setLaunchResult(DebugStartResult(
            started: false,
            sessionID: nil,
            errorState: "failed",
            message: "Launch was rejected."
        ))
        let failed = controller.startDebugging(request: request)
        #expect(!failed)
        #expect(controller.lastErrorMessage == "Launch was rejected.")
        #expect(controller.activeSessionID == 42)
    }

    @Test("startDebugging(stopAtEntry:) reuses the last launch request and reports missing requests")
    func stopAtEntryOverload() {
        let backend = MockDebugBackend()
        backend.setSession(makeSnapshot(sessionID: 7, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil))
        backend.setLaunchResult(DebugStartResult(started: true, sessionID: 7, message: "Started."))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        #expect(!controller.startDebugging(stopAtEntry: true))
        #expect(controller.lastErrorMessage != nil)
        #expect(backend.launchCalls.isEmpty)

        let request = DebugLaunchRequest(
            projectPath: "/work/Harbor.Api.csproj",
            targetPath: "/work/Harbor.Api.csproj",
            programPath: "/work/bin/Harbor.Api",
            workingDir: "/work"
        )
        controller.defaultLaunchRequest = request
        #expect(controller.startDebugging(stopAtEntry: true))
        #expect(backend.launchCalls.count == 1)
        #expect(backend.launchCalls[0].stopAtEntry)

        controller.startDebugging(request: request)
        controller.startDebugging(stopAtEntry: false)
        #expect(backend.launchCalls.count == 3)
        #expect(!backend.launchCalls[1].stopAtEntry)
        #expect(!backend.launchCalls[2].stopAtEntry)
    }

    @Test("pre-launch build hook falls back to direct launch and gates duplicates")
    func buildLaunchHook() {
        let backend = MockDebugBackend()
        backend.setSession(makeSnapshot(sessionID: 5, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil))
        backend.setLaunchResult(DebugStartResult(started: true, sessionID: 5, message: "Started."))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        let request = DebugLaunchRequest(
            projectPath: "/work/Harbor.Api.csproj",
            targetPath: "/work/Harbor.Api.csproj",
            programPath: "/work/bin/Harbor.Api",
            workingDir: "/work",
            framework: "net9.0"
        )

        var hookCalls: [(String, String, String?)] = []
        var completion: (@MainActor (Bool, String?) -> Void)?
        controller.onRequestBuildForLaunch = { projectPath, targetPath, framework, done in
            hookCalls.append((projectPath, targetPath, framework))
            completion = done
        }

        #expect(controller.startDebugging(request: request))
        #expect(backend.launchCalls.isEmpty)
        #expect(hookCalls.count == 1)
        #expect(hookCalls[0].0 == "/work/Harbor.Api.csproj")
        #expect(hookCalls[0].1 == "/work/Harbor.Api.csproj")
        #expect(hookCalls[0].2 == "net9.0")

        // Duplicate launch requests while the pre-launch hook is pending are ignored.
        #expect(!controller.startDebugging(request: request))
        #expect(hookCalls.count == 1)

        completion?(false, "Build failed.")
        #expect(backend.launchCalls.isEmpty)
        #expect(controller.lastErrorMessage == "Build failed.")

        #expect(controller.startDebugging(request: request))
        #expect(hookCalls.count == 2)
        completion?(true, nil)
        #expect(backend.launchCalls.count == 1)
        #expect(controller.activeSessionID == 5)

        controller.onRequestBuildForLaunch = nil
        #expect(controller.startDebugging(request: request))
        #expect(backend.launchCalls.count == 2)
    }

    @Test("Attached active session retains Detach while a launch build is pending")
    func attachedPendingLaunchStopPolicy() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(ownership: .attached))
        controller.selectSession(sessionID: 1)
        controller.onRequestBuildForLaunch = { _, _, _, _ in }
        #expect(controller.startDebugging(request: DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")))
        #expect(controller.canStopDebugging == false)
        controller.stopActiveSession()
        controller.detachActiveSession()
        #expect(backend.stopCalls.isEmpty)
        #expect(backend.detachCalls == [1])
    }

    @Test("Stopping an existing session preserves an unrelated pending launch")
    func stopExistingSessionDuringPendingLaunch() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot())
        backend.setSession(makeSnapshot(sessionID: 2))
        controller.selectSession(sessionID: 2)
        controller.selectSession(sessionID: 1)
        controller.onRequestBuildForLaunch = { _, _, _, _ in }
        var cancelled = false
        controller.onCancelBuildForLaunch = { cancelled = true }
        #expect(controller.startDebugging(request: DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")))
        controller.stopSession(sessionID: 2)
        #expect(controller.activeSessionID == 1)
        #expect(controller.canStopDebugging)
        controller.stopActiveSession()
        #expect(backend.stopCalls == [2, 1])
        #expect(cancelled == false)
    }

    @Test("Detach is single-shot and disabled for stopping and terminal sessions")
    func repeatedDetachGuard() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(ownership: .attached))
        backend.setSession(makeSnapshot(sessionID: 2, ownership: .attached, stage: .stopping))
        controller.selectSession(sessionID: 1)
        controller.detachActiveSession()
        controller.detachActiveSession()
        controller.selectSession(sessionID: 2)
        controller.detachActiveSession()
        #expect(controller.canDetachSession(sessionID: 1) == false)
        #expect(controller.canDetachSession(sessionID: 2) == false)
        #expect(backend.detachCalls == [1])
    }

    @Test("Pending launch disables Continue and Restart through the shared command policy")
    func pendingLaunchExecutionPolicy() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot())
        controller.selectSession(sessionID: 1)
        #expect(controller.canContinueDebugging)
        #expect(controller.canRestartDebugging)
        controller.onRequestBuildForLaunch = { _, _, _, _ in }
        #expect(controller.startDebugging(request: DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")))
        #expect(controller.canContinueDebugging == false)
        #expect(controller.canRestartDebugging == false)
        controller.continueExecution()
        controller.restartActiveSession()
        #expect(backend.continueCalls.isEmpty)
        #expect(backend.restartCalls.isEmpty)
    }

    @Test("Existing session Stop stays independent while another backend launch is blocked")
    func stopExistingSessionDuringBackendLaunch() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot())
        backend.setSession(makeSnapshot(sessionID: 2))
        backend.setSession(makeSnapshot(sessionID: 77, stage: .running))
        controller.selectSession(sessionID: 2)
        controller.selectSession(sessionID: 1)
        backend.useQueuedCallExecutor()
        backend.setLaunchResult(DebugStartResult(started: true, sessionID: 77, message: "Started"))
        let gate = DispatchSemaphore(value: 0)
        await withCheckedContinuation { started in
            backend.setLaunchHandler { started.resume(); gate.wait() }
            #expect(controller.startDebugging(request: DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")))
        }
        controller.stopSession(sessionID: 2)
        #expect(controller.activeSessionID == 1)
        #expect(controller.canStopDebugging)
        #expect(controller.canRestartDebugging == false)
        #expect(controller.canContinueDebugging == false)
        controller.stopActiveSession()
        gate.signal()
        for _ in 0..<100 {
            if !controller.isLaunchingSession && backend.stopCalls.count == 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(Set(backend.stopCalls) == Set([UInt64(1), UInt64(2)]))
        #expect(controller.activeSessionID == 77)
    }

    @Test("Stop cancels a pre-session build and invalidates its late completion")
    func stopPendingLaunchBuild() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        let request = DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")
        var completions: [@MainActor (Bool, String?) -> Void] = []
        var cancellations = 0
        controller.onRequestBuildForLaunch = { _, _, _, done in completions.append(done) }
        controller.onCancelBuildForLaunch = { cancellations += 1 }
        #expect(controller.startDebugging(request: request))
        #expect(controller.canStopDebugging)
        #expect(controller.toolbarDisplayState == .starting)
        controller.stopActiveSession()
        controller.stopActiveSession()
        #expect(cancellations == 1)
        #expect(controller.hasLiveSession == false)
        #expect(controller.startDebugging(request: request))
        completions[0](true, nil)
        #expect(backend.launchCalls.isEmpty)
        completions[1](true, nil)
        #expect(backend.launchCalls.count == 1)
    }

    @Test("A failed first start shows the unavailable card when the debugger is missing (#1077)", arguments: [false, true])
    func firstLaunchWithoutDebugger(debuggerAvailable: Bool) {
        let backend = MockDebugBackend()
        backend.setResolution(DebugAdapterResolution(
            available: debuggerAvailable,
            programPath: nil,
            source: "none",
            version: nil,
            hotReloadDir: nil,
            state: debuggerAvailable ? "ready" : "missing",
            message: "netcoredbg was not found."
        ))
        backend.setLaunchResult(DebugStartResult(started: false, sessionID: nil, message: "Could not start."))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        // The build finishes after trust is granted; nothing has checked the adapter.
        var completions: [@MainActor (Bool, String?) -> Void] = []
        controller.onRequestBuildForLaunch = { _, _, _, done in completions.append(done) }
        let request = DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")
        #expect(controller.startDebugging(request: request))
        #expect(!controller.isUnavailableDiagnosticOpen)
        completions[0](true, nil)
        #expect(controller.isUnavailableDiagnosticOpen == !debuggerAvailable)
    }

    @Test("Break All in a framework call shows the nearest user frame (#1084)")
    func breakAllInFrameworkCode() async {
        let backend = MockDebugBackend()
        backend.setCallStack([
            makeFrame(frameID: -1, methodSignature: "[External Code]", sourceFile: nil, sourceLine: nil, isExternalCode: true, hasSource: false),
            makeFrame(frameID: 101, sourceFile: "/work/Program.cs", sourceLine: 15),
        ])
        let controller = DebugController()
        var opened: [String] = []
        controller.onOpenLocation = { path, line, _ in opened.append("\(path):\(line)") }
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(
            stopReason: .pause, activeFrameID: 1000, currentFile: nil, currentLine: nil, currentColumn: nil
        )))
        await settleMainActor()

        #expect(controller.selectedFrameID == 101)
        #expect(controller.selectedCallerFrame?.frameID == 101)
        #expect(opened == ["/work/Program.cs:15"])
        controller.showNextStatement()
        #expect(opened == ["/work/Program.cs:15", "/work/Program.cs:15"])
    }

    @Test("The toolbar shows no PID while the next session is starting (#1078)")
    func noStalePIDWhileStarting() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, pid: 4321, stage: .running)))
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, pid: 4321, stage: .exited)))
        await settleMainActor()
        #expect(controller.toolbarSessionPID == 4321)
        controller.onRequestBuildForLaunch = { _, _, _, _ in }
        let request = DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")
        #expect(controller.startDebugging(request: request))
        #expect(controller.toolbarDisplayState == .starting)
        #expect(controller.toolbarSessionPID == nil)
    }

    @Test("Stop during adapter connection stops a late created session exactly once")
    func stopLateLaunch() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        backend.setSession(makeSnapshot(sessionID: 77, stage: .starting))
        backend.setLaunchResult(DebugStartResult(started: true, sessionID: 77, message: "Started"))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        let gate = DispatchSemaphore(value: 0)
        await withCheckedContinuation { started in
            backend.setLaunchHandler { started.resume(); gate.wait() }
            #expect(controller.startDebugging(request: DebugLaunchRequest(projectPath: "/work/App.csproj", targetPath: "/work/App.csproj", programPath: "/work/App.dll", workingDir: "/work")))
        }
        controller.stopActiveSession()
        #expect(controller.canStopDebugging == false)
        #expect(controller.toolbarDisplayState == .stopping)
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 77, stage: .starting)))
        await settleMainActor()
        controller.stopActiveSession()
        gate.signal()
        for _ in 0..<100 {
            if !controller.isLaunchingSession && backend.stopCalls == [77] { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isLaunchingSession == false)
        #expect(backend.stopCalls == [77])
        #expect(controller.activeSessionID != 77)
    }

    @Test("Stop policy preserves attached, stopping and terminal guards", arguments: [DebugSessionStage.starting, .running, .paused, .stopping, .exited, .failed])
    func stopPolicy(stage: DebugSessionStage) {
        for ownership in [DebugSessionOwnership.launched, .attached] {
            let backend = MockDebugBackend()
            backend.setSession(makeSnapshot(ownership: ownership, stage: stage))
            let controller = DebugController()
            controller.attachBackend(backend, workspaceRoot: "/work")
            controller.selectSession(sessionID: 1)
            let enabled = ownership == .launched && stage != .stopping && !stage.isTerminal
            #expect(controller.canStopDebugging == enabled)
            controller.stopActiveSession()
            controller.stopActiveSession()
            #expect(backend.stopCalls.count == (enabled ? 1 : 0))
        }
    }

    @Test("restart rejects attached sessions and restarts launched sessions")
    func restartAndStop() async {
        let backend = MockDebugBackend()
        let attached = makeSnapshot(sessionID: 1, ownership: .attached, stage: .paused)
        backend.setSession(attached)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(attached))
        await settleMainActor()
        #expect(controller.activeSessionID == 1)

        controller.restartActiveSession()
        #expect(backend.restartCalls.isEmpty)
        #expect(controller.lastErrorMessage?.localizedCaseInsensitiveContains("attached") == true)

        backend.setRestartResult(DebugStartResult(started: true, sessionID: 8, message: "Restarted."))
        let launched = makeSnapshot(sessionID: 2, ownership: .launched, stage: .paused)
        let restarted = makeSnapshot(sessionID: 8, ownership: .launched, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(launched)
        backend.setSession(restarted)
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, ownership: .attached, stage: .exited, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil)))
        await settleMainActor()
        backend.emit(.sessionUpdated(launched))
        await settleMainActor()
        #expect(controller.activeSessionID == 2)

        controller.restartActiveSession()
        #expect(backend.restartCalls == [2])
        #expect(controller.activeSessionID == 8)
        #expect(controller.activeSession?.stage == .running)
        #expect(controller.lastErrorMessage == nil)

        controller.stopActiveSession()
        #expect(backend.stopCalls == [8])
        controller.detachActiveSession()
        #expect(backend.detachCalls.isEmpty)
    }

    @Test("attach to process dialog filters, validates failures and attaches with preferences")
    func attachProcessDialog() async {
        let backend = MockDebugBackend()
        backend.setProcesses([
            LocalProcessInfo(pid: 10, name: "Harbor.Api", commandLine: "dotnet Harbor.Api.dll", architecture: "arm64", isDotnet: true, user: "islam"),
            LocalProcessInfo(pid: 11, name: "node", commandLine: "node server.js", architecture: "arm64", isDotnet: false, user: "islam"),
            LocalProcessInfo(pid: 12, name: "Worker", commandLine: "dotnet Worker.dll", architecture: "x64", isDotnet: true, user: "islam"),
        ])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.justMyCode = false
        controller.stepOverPropertiesAndOperators = false
        controller.diagnosticToolsEnabled = false

        controller.openAttachProcessDialog()
        #expect(controller.isAttachDialogOpen)
        #expect(backend.listProcessCalls.count == 1)
        #expect(backend.listProcessCalls[0].dotnetOnly == true)
        #expect(controller.processList.map(\.pid) == [10, 12])
        #expect(controller.filteredProcesses.map(\.pid) == [10, 12])

        controller.processFilterDotNetOnly = false
        controller.refreshProcesses()
        #expect(backend.listProcessCalls.count == 2)
        #expect(backend.listProcessCalls[1].dotnetOnly == false)
        #expect(controller.processList.map(\.pid) == [10, 11, 12])
        #expect(controller.filteredProcesses.map(\.pid) == [10, 11, 12])

        controller.processSearchQuery = "WORKER"
        controller.refreshProcesses()
        #expect(backend.listProcessCalls[2].searchQuery == nil, "search filters the scanned list locally")
        #expect(controller.filteredProcesses.map(\.pid) == [12])
        controller.processSearchQuery = ""
        #expect(controller.filteredProcesses.map(\.pid) == [10, 11, 12], "clearing search shows the full cached list")

        backend.setAttachResult(DebugStartResult(started: false, sessionID: nil, errorState: "failed", message: "Cannot attach to process."))
        controller.attachToProcess(pid: 12, processName: "Worker")
        #expect(controller.attachErrorMessage == "Cannot attach to process.")
        #expect(controller.isAttachDialogOpen)
        #expect(backend.attachCalls.count == 1)
        #expect(backend.attachCalls[0].pid == 12)
        #expect(backend.attachCalls[0].processName == "Worker")
        #expect(backend.attachCalls[0].justMyCode == false)
        #expect(backend.attachCalls[0].stepOverPropertiesAndOperators == false)
        #expect(backend.attachCalls[0].diagnosticToolsEnabled == false)

        let attached = makeSnapshot(sessionID: 20, ownership: .attached, stage: .paused)
        backend.setSession(attached)
        backend.setAttachResult(DebugStartResult(started: true, sessionID: 20, message: "Attached."))
        controller.attachToProcess(pid: 10, processName: "Harbor.Api")
        #expect(controller.attachErrorMessage == nil)
        #expect(!controller.isAttachDialogOpen)
        #expect(controller.activeSessionID == 20)
        #expect(controller.activeSession?.ownership == .attached)

        controller.processSearchQuery = "WORKER"
        controller.openAttachProcessDialog()
        #expect(controller.isAttachDialogOpen)
        #expect(controller.processSearchQuery.isEmpty, "reopening resets search")
        #expect(controller.filteredProcesses.map(\.pid) == [10, 11, 12])
        controller.dismissAttachProcessDialog()
        #expect(!controller.isAttachDialogOpen)
        #expect(controller.attachErrorMessage == nil)
    }

    @Test("selectSession switches all state and clears the unseen stop badge")
    func selectSessionRestoresState() async {
        let backend = MockDebugBackend()
        let sessionA = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1, currentFile: "/work/OrderService.cs", currentLine: 25)
        let sessionB = makeSnapshot(
            sessionID: 2,
            projectName: "Worker",
            processName: "Worker",
            stage: .paused,
            stopGeneration: 4,
            activeThreadID: 20,
            activeFrameID: 200,
            currentFile: "/work/Worker.cs",
            currentLine: 40,
            hasUnseenBackgroundStop: true
        )
        backend.setSessions([sessionA, sessionB])
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true), DebugThreadInfo(id: 20, name: "WorkerMain", isActive: true)])
        backend.setCallStack([makeFrame(threadID: 10, frameID: 100)], forThread: 10)
        backend.setCallStack([makeFrame(stopGeneration: 4, threadID: 20, frameID: 200, methodSignature: "Worker.Run()", sourceFile: "/work/Worker.cs", sourceLine: 40)], forThread: 20)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        let consoleA = DebugConsoleEntry(sessionId: 1, seq: 1, timestampMs: 1, category: .stdout, message: "A output", variablesReference: 0, hasChildren: false, typeName: nil)
        let consoleB = DebugConsoleEntry(sessionId: 2, seq: 1, timestampMs: 2, category: .stdout, message: "B output", variablesReference: 0, hasChildren: false, typeName: nil)
        backend.setConsoleEntries([consoleA], for: 1)
        backend.setConsoleEntries([consoleB], for: 2)
        backend.setConsoleHistory(["a1", "a2"], for: 1)
        backend.setConsoleHistory(["b1"], for: 2)
        backend.setTimelineEvents([makeTimelineEvent(id: 1, sessionID: 1)], for: 1)
        backend.setTimelineEvents([makeTimelineEvent(id: 2, sessionID: 2, title: "Worker event")], for: 2)
        backend.setHistoricalNavigationState(HistoricalNavigationState(totalSnapshots: 2), for: 2)

        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(sessionA))
        await settleMainActor()
        backend.emit(.consoleAppended(consoleA))
        await settleMainActor()
        #expect(controller.activeSessionID == 1)
        #expect(controller.consoleEntries.map(\.message) == ["A output"])
        #expect(controller.immediateHistory == ["a1", "a2"])

        // Switching sessions clears Session B's unseen badge and restores its state.
        backend.emit(.sessionUpdated(sessionB))
        await settleMainActor()
        #expect(controller.activeSessionID == 1)
        #expect(controller.sessions.first(where: { $0.sessionId == 2 })?.hasUnseenBackgroundStop == true)

        var runStates: [DebugSessionStage?] = []
        controller.onRunStateChanged = { runStates.append($0) }
        controller.selectSession(sessionID: 2)
        #expect(controller.activeSessionID == 2)
        #expect(controller.activeSession?.sessionId == 2)
        #expect(controller.activeSession?.hasUnseenBackgroundStop == false)
        #expect(controller.sessions.first(where: { $0.sessionId == 2 })?.hasUnseenBackgroundStop == false)
        #expect(backend.selectSessionCalls == [2])
        #expect(controller.threads.count == 2)
        #expect(controller.callStack.map(\.frameID) == [200])
        #expect(controller.selectedFrameID == 200)
        #expect(controller.consoleEntries.map(\.message) == ["B output"])
        #expect(controller.immediateHistory == ["b1"])
        #expect(controller.timelineEvents.map(\.id) == [2])
        #expect(controller.historicalNavigationState?.totalSnapshots == 2)
        #expect(runStates.last == .paused)

        // Returning to Session A restores A's separate console and timeline.
        controller.selectSession(sessionID: 1)
        #expect(controller.activeSessionID == 1)
        #expect(controller.consoleEntries.map(\.message) == ["A output"])
        #expect(controller.immediateHistory == ["a1", "a2"])
        #expect(controller.timelineEvents.map(\.id) == [1])
        #expect(controller.callStack.map(\.frameID) == [100])
        #expect(controller.selectedFrameID == 100)

        // Unknown sessions leave the active session untouched.
        controller.selectSession(sessionID: 999)
        #expect(controller.activeSessionID == 1)
    }

    @Test("background session events never disturb the active session views or badges")
    func backgroundSessionIsolation() async {
        let backend = MockDebugBackend()
        let sessionA = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1, activeThreadID: 10, activeFrameID: 100, currentFile: "/work/OrderService.cs", currentLine: 25)
        let sessionB = makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil, currentFile: nil, currentLine: nil)
        backend.setSessions([sessionA, sessionB])
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(threadID: 10, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            locals: [DebugVariableNode(id: "local:1", name: "order", value: "Order #1")],
            autos: []
        ))
        backend.setWatches([makeWatch()])
        backend.setPinnedDataTips([makePinned()])

        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(sessionA))
        await settleMainActor()
        #expect(controller.activeSessionID == 1)
        #expect(controller.selectedFrameID == 100)
        let activeLog = DebugConsoleEntry(sessionId: 1, seq: 1, timestampMs: 1, category: .stdout, message: "A only", variablesReference: 0, hasChildren: false, typeName: nil)
        backend.emit(.consoleAppended(activeLog))
        await settleMainActor()
        #expect(controller.consoleEntries.map(\.message) == ["A only"])

        controller.prepareAIContextForFrame()
        #expect(controller.activeAIContextPreview != nil)
        let previewBefore = controller.activeAIContextPreview
        let staleBefore = controller.isAIContextPreviewStale

        // Background Session B stops with an exception and writes output/timeline.
        let pausedB = makeSnapshot(
            sessionID: 2,
            projectName: "Worker",
            processName: "Worker",
            stage: .paused,
            stopGeneration: 2,
            stopReason: .exception,
            activeThreadID: 20,
            activeFrameID: 200,
            currentFile: "/work/Worker.cs",
            currentLine: 10,
            hasUnseenBackgroundStop: true
        )
        backend.emit(.sessionUpdated(pausedB))
        let backgroundLog = DebugConsoleEntry(sessionId: 2, seq: 1, timestampMs: 2, category: .stderr, message: "B boom", variablesReference: 0, hasChildren: false, typeName: nil)
        backend.emit(.consoleAppended(backgroundLog))
        backend.emit(.exceptionPaused(makeExceptionHelper(sessionID: 2, stopGeneration: 2)))
        backend.emit(.timelineEventAppended(makeTimelineEvent(id: 9, sessionID: 2, title: "B timeline")))
        await settleMainActor()

        #expect(controller.activeSessionID == 1)
        #expect(controller.activeSession?.sessionId == 1)
        #expect(controller.selectedFrameID == 100)
        #expect(controller.consoleEntries.map(\.message) == ["A only"])
        #expect(controller.activeExceptionHelper == nil)
        #expect(controller.activeAIContextPreview == previewBefore)
        #expect(controller.isAIContextPreviewStale == staleBefore)
        #expect(controller.activeHoverDataTip == nil)
        #expect(controller.sessions.first(where: { $0.sessionId == 2 })?.hasUnseenBackgroundStop == true)
        #expect(controller.sessions.first(where: { $0.sessionId == 2 })?.stage == .paused)

        // Selecting B reveals its buffered console, exception helper and timeline.
        backend.setTimelineEvents([makeTimelineEvent(id: 9, sessionID: 2, title: "B timeline")], for: 2)
        controller.selectSession(sessionID: 2)
        #expect(controller.activeSessionID == 2)
        #expect(controller.consoleEntries.map(\.message) == ["B boom"])
        #expect(controller.activeExceptionHelper?.sessionId == 2)
        #expect(controller.timelineEvents.contains(where: { $0.id == 9 }))
        #expect(controller.activeSession?.hasUnseenBackgroundStop == false)

        // Background B exits while A remains active and untouched.
        controller.selectSession(sessionID: 1)
        #expect(controller.activeSessionID == 1)
        #expect(controller.consoleEntries.map(\.message) == ["A only"])
        let exitedB = makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", stage: .exited, stopGeneration: 3, activeThreadID: nil, activeFrameID: nil)
        backend.emit(.sessionUpdated(exitedB))
        await settleMainActor()
        #expect(controller.activeSessionID == 1)
        #expect(controller.activeSession?.stage == .paused)
        #expect(controller.selectedFrameID == 100)
        #expect(controller.consoleEntries.map(\.message) == ["A only"])
        #expect(controller.locals.map(\.name) == ["order"])
        #expect(controller.sessions.first(where: { $0.sessionId == 2 })?.stage == .exited)
    }

    @Test("execution commands gate duplicates, verify stage, clear transients and navigate")
    func executionControlGating() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1, stopReason: .exception, elapsedSinceResumeMs: 430)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1, threadID: 10, frameID: 100, sourceFile: "/work/OrderService.cs", sourceLine: 25, sourceColumn: 9)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        backend.setExceptionHelper(makeExceptionHelper(sessionID: 1, stopGeneration: 1))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        // Commands are ignored when no session is paused.
        controller.continueExecution()
        controller.stepOver()
        controller.pauseExecution()
        #expect(backend.continueCalls.isEmpty)
        #expect(backend.stepOverCalls.isEmpty)
        #expect(backend.pauseCalls.isEmpty)

        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        #expect(controller.activePerfTipElapsedMs == 430)
        #expect(controller.activeExceptionHelper != nil)
        controller.requestHoverDataTip(expression: "order", filePath: "/work/OrderService.cs", line: 25)
        #expect(controller.activeHoverDataTip != nil)
        controller.prepareAIContextForFrame()
        #expect(controller.activeAIContextPreview != nil)
        #expect(!controller.isAIContextPreviewStale)

        controller.stepOver()
        controller.stepOver()
        controller.stepInto()
        controller.continueExecution()
        #expect(backend.stepOverCalls == [1])
        #expect(backend.stepIntoCalls.isEmpty)
        #expect(backend.continueCalls.isEmpty)
        #expect(controller.activePerfTipElapsedMs == nil)
        #expect(controller.activeExceptionHelper == nil)
        #expect(controller.activeHoverDataTip == nil)
        #expect(controller.isAIContextPreviewStale)

        // The backend reports stepping in flight while running.
        let stepping = makeSnapshot(sessionID: 1, stage: .running, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil, inFlightCommand: "stepOver")
        backend.emit(.sessionUpdated(stepping))
        await settleMainActor()
        #expect(controller.toolbarDisplayState == .stepping)
        controller.pauseExecution()
        controller.stepOut()
        #expect(backend.pauseCalls.isEmpty)
        #expect(backend.stepOutCalls.isEmpty)

        // Running snapshot without in-flight allows Pause.
        let running = makeSnapshot(sessionID: 1, stage: .running, stopGeneration: 3, activeThreadID: nil, activeFrameID: nil, inFlightCommand: nil)
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        controller.pauseExecution()
        controller.pauseExecution()
        #expect(backend.pauseCalls == [1])

        // Pausing again allows stepping.
        let pausedAgain = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 4)
        backend.emit(.sessionUpdated(pausedAgain))
        await settleMainActor()
        controller.stepInto()
        #expect(backend.stepIntoCalls == [1])
        let steppingInto = makeSnapshot(sessionID: 1, stage: .running, stopGeneration: 5, activeThreadID: nil, activeFrameID: nil, inFlightCommand: "stepIn")
        backend.emit(.sessionUpdated(steppingInto))
        await settleMainActor()
        let pausedAgain2 = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 6)
        backend.emit(.sessionUpdated(pausedAgain2))
        await settleMainActor()
        controller.stepOut()
        #expect(backend.stepOutCalls == [1])
        let steppingOut = makeSnapshot(sessionID: 1, stage: .running, stopGeneration: 7, activeThreadID: nil, activeFrameID: nil, inFlightCommand: "stepOut")
        backend.emit(.sessionUpdated(steppingOut))
        await settleMainActor()
        let pausedAgain3 = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 8)
        backend.emit(.sessionUpdated(pausedAgain3))
        await settleMainActor()
        controller.continueExecution()
        #expect(backend.continueCalls == [1])
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running, stopGeneration: 9, activeThreadID: nil, activeFrameID: nil)))
        await settleMainActor()

        // Show next statement navigates to the active execution frame location.
        var opened: [(String, UInt32, UInt32?)] = []
        controller.onOpenLocation = { opened.append(($0, $1, $2)) }
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([
            makeFrame(stopGeneration: 10, threadID: 10, frameID: 800, sourceLine: 28, sourceColumn: 5),
            makeFrame(stopGeneration: 10, threadID: 10, frameID: 801, sourceLine: 12, sourceColumn: 3)
        ], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 10, frameID: 800))
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 10, activeFrameID: 800)))
        await settleMainActor()
        // Auto-navigation opens the newly paused location immediately.
        #expect(opened.count == 1)
        #expect(opened[0].0 == "/work/OrderService.cs")
        #expect(opened[0].1 == 28)
        #expect(opened[0].2 == 5)
        opened.removeAll()
        controller.showNextStatement()
        #expect(opened.count == 1)
        #expect(opened[0].0 == "/work/OrderService.cs")
        #expect(opened[0].1 == 28)
        #expect(opened[0].2 == 5)
    }

    @Test("run to click reuses paused runToLocation and launches from idle with a pending transient stop")
    func runToClickAndCursor() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1, elapsedSinceResumeMs: 100)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1)], forThread: 10)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()

        controller.runToClick(filePath: "/work/./OrderService.cs", line: 42)
        #expect(backend.runToLocationCalls.count == 1)
        let canonical = "/work/OrderService.cs"
        #expect(backend.runToLocationCalls[0].sessionID == 1)
        #expect(backend.runToLocationCalls[0].canonicalPath == URL(fileURLWithPath: canonical).standardizedFileURL.path)
        #expect(backend.runToLocationCalls[0].line == 42)

        let running = makeSnapshot(sessionID: 1, stage: .running, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil, inFlightCommand: "runToLocation")
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        controller.runToCursor(filePath: "/work/OrderService.cs", line: 50)
        #expect(backend.runToLocationCalls.count == 1)

        // Failed run-to-location surfaces the backend message.
        let paused2 = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 3)
        backend.emit(.sessionUpdated(paused2))
        await settleMainActor()
        backend.setRunToLocationResult(DebugStartResult(started: false, errorState: "failed", message: "No symbol at line."))
        controller.runToCursor(filePath: "/work/OrderService.cs", line: 70)
        #expect(controller.lastErrorMessage == "No symbol at line.")

        // Idle run-to-click launches the default request with entry stop and then runs to the line once paused.
        let idleBackend = MockDebugBackend()
        let launched = makeSnapshot(sessionID: 30, stage: .paused, stopGeneration: 0, elapsedSinceResumeMs: nil)
        idleBackend.setSession(launched)
        idleBackend.setLaunchResult(DebugStartResult(started: true, sessionID: 30, message: "Started."))
        let idleController = DebugController()
        idleController.attachBackend(idleBackend, workspaceRoot: "/work")
        idleController.defaultLaunchRequest = DebugLaunchRequest(
            projectPath: "/work/Harbor.Api.csproj",
            targetPath: "/work/Harbor.Api.csproj",
            programPath: "/work/bin/Harbor.Api",
            workingDir: "/work"
        )
        idleController.runToClick(filePath: "/work/OrderService.cs", line: 55)
        #expect(idleBackend.launchCalls.count == 1)
        #expect(idleBackend.launchCalls[0].stopAtEntry)
        #expect(idleBackend.runToLocationCalls.count == 1)
        #expect(idleBackend.runToLocationCalls[0].line == 55)
        #expect(idleController.activeSessionID == 30)
    }

    @Test("Run to Cursor on a caller frame runs to the frame; on the top frame, to its line (#1055)")
    func runToCursorFromCallStack() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        let top = makeFrame(stopGeneration: 1, frameID: 100)
        let caller = makeFrame(stopGeneration: 1, frameID: 101)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([top, caller], forThread: 10)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()
        #expect(controller.callStack.map(\.frameID) == [100, 101])

        controller.runToCursor(frame: caller)
        await settleMainActor()
        #expect(backend.runToFrameCalls == [101])
        #expect(backend.runToLocationCalls.isEmpty)
    }

    @Test("Run to Cursor on the top frame keeps using its line (#1055)")
    func runToCursorOnTopFrame() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        let top = makeFrame(stopGeneration: 1, frameID: 100)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([top], forThread: 10)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.runToCursor(frame: top)
        await settleMainActor()
        #expect(backend.runToFrameCalls.isEmpty)
        #expect(backend.runToLocationCalls.map(\.line) == [top.sourceLine])
    }

    @Test("A frame without source names no file, line 0 or the stopped thread's place (#1073)")
    func pausedLocationWithoutSource() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.setThreads([
            DebugThreadInfo(id: 10, name: "Main", isActive: true),
            DebugThreadInfo(id: 11, name: "Worker", isActive: false),
        ])
        backend.setCallStack([makeFrame(stopGeneration: 1)], forThread: 10)
        var external = makeFrame(stopGeneration: 1, threadID: 11, frameID: 200, sourceFile: nil)
        external.sourceLine = 0
        backend.setCallStack([external], forThread: 11)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()
        #expect(controller.pausedLocation?.hasPrefix("OrderService.cs:") == true)

        controller.selectThread(11)
        #expect(controller.pausedLocation == nil)
        await settleMainActor()
        #expect(controller.callStack.map(\.frameID) == [200])
        #expect(controller.pausedLocation == nil)
    }

    @Test("run to cursor works after an ended session and pending transient stops are owned and cleared (#847)")
    func runToCursorPendingStopOwnership() async {
        func launchRequest() -> DebugLaunchRequest {
            DebugLaunchRequest(
                projectPath: "/work/Harbor.Api.csproj",
                targetPath: "/work/Harbor.Api.csproj",
                programPath: "/work/bin/Harbor.Api",
                workingDir: "/work"
            )
        }

        // A terminal active session is idle for Run to Cursor, while the ended session stays viewable.
        let endedBackend = MockDebugBackend()
        let initial = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1)
        endedBackend.setSession(initial)
        let endedController = DebugController()
        endedController.attachBackend(endedBackend, workspaceRoot: "/work")
        endedBackend.emit(.sessionUpdated(initial))
        await settleMainActor()
        let ended = makeSnapshot(sessionID: 1, stage: .exited, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        endedBackend.emit(.sessionUpdated(ended))
        await settleMainActor()
        #expect(endedController.activeSessionID == 1)
        #expect(endedController.activeSession?.stage == .exited)
        endedController.defaultLaunchRequest = launchRequest()
        let launched = makeSnapshot(sessionID: 2, stage: .paused, stopGeneration: 0, elapsedSinceResumeMs: nil)
        endedBackend.setSession(launched)
        endedBackend.setLaunchResult(DebugStartResult(started: true, sessionID: 2, message: "Started."))
        endedController.runToCursor(filePath: "/work/OrderService.cs", line: 55)
        #expect(endedController.lastErrorMessage == nil)
        #expect(endedBackend.launchCalls.count == 1)
        #expect(endedBackend.launchCalls[0].stopAtEntry)
        #expect(endedBackend.runToLocationCalls.count == 1)
        #expect(endedBackend.runToLocationCalls[0].sessionID == 2)
        #expect(endedBackend.runToLocationCalls[0].line == 55)

        // Launch failure clears the pending stop so a later session does not run to it.
        let failBackend = MockDebugBackend()
        let failController = DebugController()
        failController.attachBackend(failBackend, workspaceRoot: "/work")
        failController.defaultLaunchRequest = launchRequest()
        failBackend.setLaunchResult(DebugStartResult(started: false, errorState: "failed", message: "Launch failed."))
        failController.runToCursor(filePath: "/work/OrderService.cs", line: 66)
        #expect(failBackend.launchCalls.count == 1)
        #expect(failBackend.runToLocationCalls.isEmpty)
        #expect(failController.lastErrorMessage == "Launch failed.")
        let later = makeSnapshot(sessionID: 4, stage: .paused, stopGeneration: 0, elapsedSinceResumeMs: nil)
        failBackend.setSession(later)
        failBackend.emit(.sessionUpdated(later))
        await settleMainActor()
        #expect(failBackend.runToLocationCalls.isEmpty)

        // Stopping the launched session before its first pause clears the pending stop.
        let stopBackend = MockDebugBackend()
        let running = makeSnapshot(sessionID: 5, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil, elapsedSinceResumeMs: nil)
        stopBackend.setSession(running)
        stopBackend.setLaunchResult(DebugStartResult(started: true, sessionID: 5, message: "Started."))
        let stopController = DebugController()
        stopController.attachBackend(stopBackend, workspaceRoot: "/work")
        stopController.defaultLaunchRequest = launchRequest()
        stopController.runToCursor(filePath: "/work/OrderService.cs", line: 77)
        #expect(stopBackend.runToLocationCalls.isEmpty)
        stopController.stopActiveSession()
        #expect(stopBackend.stopCalls.contains(5))
        let otherPaused = makeSnapshot(sessionID: 6, stage: .paused, stopGeneration: 1)
        stopBackend.setSession(otherPaused)
        stopBackend.emit(.sessionUpdated(otherPaused))
        await settleMainActor()
        #expect(stopBackend.runToLocationCalls.isEmpty)

        // A second session pausing first must not consume the pending stop owned by another session.
        let ownerBackend = MockDebugBackend()
        let ownerRunning = makeSnapshot(sessionID: 7, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil, elapsedSinceResumeMs: nil)
        ownerBackend.setSession(ownerRunning)
        ownerBackend.setLaunchResult(DebugStartResult(started: true, sessionID: 7, message: "Started."))
        let ownerController = DebugController()
        ownerController.attachBackend(ownerBackend, workspaceRoot: "/work")
        ownerController.defaultLaunchRequest = launchRequest()
        ownerController.runToCursor(filePath: "/work/OrderService.cs", line: 88)
        #expect(ownerBackend.runToLocationCalls.isEmpty)
        let secondPaused = makeSnapshot(sessionID: 8, stage: .paused, stopGeneration: 1)
        ownerBackend.setSession(secondPaused)
        ownerBackend.emit(.sessionUpdated(secondPaused))
        await settleMainActor()
        ownerController.selectSession(sessionID: 8)
        #expect(ownerBackend.runToLocationCalls.isEmpty)
        let ownerPaused = makeSnapshot(sessionID: 7, stage: .paused, stopGeneration: 1)
        ownerBackend.setSession(ownerPaused)
        ownerController.selectSession(sessionID: 7)
        #expect(ownerBackend.runToLocationCalls.count == 1)
        #expect(ownerBackend.runToLocationCalls[0].sessionID == 7)
        #expect(ownerBackend.runToLocationCalls[0].line == 88)
    }
}

// MARK: - Breakpoints, exceptions, inspection, watches & DataTips

@Suite("Debug controller breakpoints, exceptions and inspection (#118–#125, #819, #821–#823)")
@MainActor
struct DebugControllerInspectionTests {
    @Test("breakpoint toggling, filtering, navigation and batch mutations")
    func breakpointsAndNavigation() {
        let backend = MockDebugBackend()
        let first = makeBreakpoint(id: "bp-1", canonicalPath: "/work/OrderService.cs", requestedLine: 25, boundLine: 27, condition: "order != null")
        let second = makeBreakpoint(
            id: "bp-2",
            kind: .function,
            canonicalPath: nil,
            requestedLine: nil,
            boundLine: nil,
            functionName: "Worker.Run",
            condition: "ready"
        )
        backend.setBreakpoints([first, second])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        #expect(controller.breakpoints.count == 2)
        #expect(controller.filteredBreakpoints.count == 2)
        controller.breakpointsSearchQuery = "WORKER"
        #expect(controller.filteredBreakpoints.map(\.id) == ["bp-2"])
        controller.breakpointsSearchQuery = "order"
        #expect(controller.filteredBreakpoints.map(\.id) == ["bp-1"])
        controller.breakpointsSearchQuery = "25"
        #expect(controller.filteredBreakpoints.map(\.id) == ["bp-1"])
        controller.breakpointsSearchQuery = ""

        #expect(controller.breakpointsForFile("/work/./OrderService.cs").map(\.id) == ["bp-1"])
        #expect(controller.breakpointsForFile("/work/Other.cs").isEmpty)

        controller.toggleSourceBreakpoint(filePath: "/work/./OrderService.cs", line: 30)
        #expect(backend.toggleBreakpointCalls.count == 1)
        #expect(backend.toggleBreakpointCalls[0].0 == URL(fileURLWithPath: "/work/OrderService.cs").standardizedFileURL.path)
        #expect(backend.toggleBreakpointCalls[0].1 == 30)
        #expect(controller.breakpoints.contains(where: { $0.requestedLine == 30 }))

        var opened: [(String, UInt32, UInt32?)] = []
        controller.onOpenLocation = { opened.append(($0, $1, $2)) }
        controller.navigateToBreakpoint(first)
        #expect(opened.count == 1)
        #expect(opened[0].0 == "/work/OrderService.cs")
        #expect(opened[0].1 == 27)
        #expect(opened[0].2 == nil)
        controller.navigateToBreakpoint(second)
        #expect(opened.count == 1)

        controller.setBreakpointEnabled(id: "bp-1", enabled: false)
        #expect(backend.setBreakpointEnabledCalls.last?.0 == "bp-1")
        #expect(backend.setBreakpointEnabledCalls.last?.1 == false)
        #expect(controller.breakpoints.first(where: { $0.id == "bp-1" })?.enabled == false)

        controller.setAllBreakpointsEnabled(false)
        #expect(backend.setAllBreakpointsEnabledCalls == [false])

        controller.deleteBreakpoint(id: "bp-2")
        #expect(backend.deleteBreakpointCalls == ["bp-2"])
        #expect(controller.breakpoints.contains(where: { $0.id == "bp-2" }) == false)

        controller.deleteAllBreakpoints()
        #expect(backend.deleteAllBreakpointsCalls == 1)
        #expect(controller.breakpoints.isEmpty)

        // Warning messages from updates are surfaced and cleared on the next update.
        backend.queueBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/work",
            sessionId: nil,
            breakpoints: [first],
            warningMessage: "Condition could not be parsed."
        ))
        controller.toggleSourceBreakpoint(filePath: "/work/OrderService.cs", line: 25)
        #expect(controller.breakpointWarningMessage == "Condition could not be parsed.")
        backend.queueBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/work",
            sessionId: nil,
            breakpoints: [first],
            warningMessage: nil
        ))
        controller.setAllBreakpointsEnabled(true)
        #expect(controller.breakpointWarningMessage == nil)
    }

    @Test("inline breakpoint settings peek validates hit counts and saves conditions")
    func inlineBreakpointSettingsPeek() {
        let backend = MockDebugBackend()
        let record = makeBreakpoint(
            id: "bp-1",
            canonicalPath: "/work/OrderService.cs",
            requestedLine: 25,
            boundLine: 27,
            condition: "order != null",
            hitCountOperator: .greaterOrEqual,
            hitCountValue: 3,
            sessionID: 1
        )
        backend.setBreakpoints([record])
        backend.setSession(makeSnapshot(sessionID: 1, stage: .running))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.selectSession(sessionID: 1)
        controller.applyBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/work", sessionId: 1, breakpoints: [record], warningMessage: nil
        ))

        controller.openBreakpointSettingsPeek(filePath: "/work/./OrderService.cs", line: 25)
        #expect(controller.editingBreakpointID == "bp-1")
        #expect(controller.editingBreakpointLocation?.filePath == URL(fileURLWithPath: "/work/OrderService.cs").standardizedFileURL.path)
        #expect(controller.editingBreakpointLocation?.line == 27)
        #expect(controller.editingCondition == "order != null")
        #expect(controller.editingHitCountOperator == .greaterOrEqual)
        #expect(controller.editingHitCountValueText == "3")
        #expect(controller.editingBreakpointError == nil)

        controller.editingHitCountValueText = "abc"
        controller.saveBreakpointSettings()
        #expect(controller.editingBreakpointError != nil)
        #expect(backend.upsertSourceSpecs.isEmpty)
        #expect(controller.editingBreakpointID == "bp-1")

        controller.editingHitCountValueText = "0"
        controller.saveBreakpointSettings()
        #expect(controller.editingBreakpointError != nil)
        #expect(backend.upsertSourceSpecs.isEmpty)

        controller.editingCondition = "  order.Items.Count > 2  "
        controller.editingHitCountOperator = .multipleOf
        controller.editingHitCountValueText = " 5 "
        controller.saveBreakpointSettings()
        #expect(controller.editingBreakpointError == nil)
        #expect(backend.upsertSourceSpecs.count == 1)
        let spec = backend.upsertSourceSpecs[0]
        #expect(spec.id == "bp-1")
        #expect(spec.canonicalPath == URL(fileURLWithPath: "/work/OrderService.cs").standardizedFileURL.path)
        #expect(spec.requestedLine == 25)
        #expect(spec.enabled == true)
        #expect(spec.condition == "order.Items.Count > 2")
        #expect(spec.hitCountOperator == .multipleOf)
        #expect(spec.hitCountValue == 5)
        #expect(controller.editingBreakpointID == nil)
        #expect(controller.editingBreakpointLocation == nil)
        #expect(controller.editingCondition.isEmpty)
        #expect(controller.editingHitCountOperator == nil)
        #expect(controller.editingHitCountValueText.isEmpty)

        // Opening an unknown location prepares a new breakpoint with an empty id.
        controller.openBreakpointSettingsPeek(filePath: "/work/Other.cs", line: 9)
        #expect(controller.editingBreakpointID == nil)
        #expect(controller.editingBreakpointLocation?.line == 9)
        controller.editingCondition = "   "
        controller.saveBreakpointSettings()
        #expect(backend.upsertSourceSpecs.count == 2)
        #expect(backend.upsertSourceSpecs[1].id == nil)
        #expect(backend.upsertSourceSpecs[1].requestedLine == 9)
        #expect(backend.upsertSourceSpecs[1].condition == nil)
        #expect(backend.upsertSourceSpecs[1].hitCountOperator == nil)
        #expect(backend.upsertSourceSpecs[1].hitCountValue == nil)

        // Opening by breakpoint ID populates the same fields and dismiss clears everything.
        controller.openBreakpointSettingsPeek(breakpointID: "bp-1")
        #expect(controller.editingBreakpointID == "bp-1")
        #expect(controller.editingCondition == "order.Items.Count > 2")
        controller.dismissBreakpointSettingsPeek()
        #expect(controller.editingBreakpointID == nil)
        #expect(controller.editingBreakpointLocation == nil)
        #expect(controller.editingBreakpointError == nil)

        // Deleting the breakpoint being edited dismisses the peek.
        controller.openBreakpointSettingsPeek(breakpointID: "bp-1")
        backend.queueBreakpointUpdate(makeBreakpointEvent(workspacePath: "/work", sessionId: nil, breakpoints: [], warningMessage: nil))
        controller.deleteBreakpoint(id: "bp-1")
        #expect(controller.editingBreakpointID == nil)
    }

    @Test("breakpoint Conditions opens the source at bound or requested line and reports missing locations (#853)")
    func breakpointSettingsPeekOpensSource() {
        let bound = makeBreakpoint(
            id: "bp-bound",
            canonicalPath: "/work/OrderService.cs",
            requestedLine: 25,
            boundLine: 27,
            condition: "x > 0",
            sessionID: 1
        )
        let requestedOnly = makeBreakpoint(
            id: "bp-requested",
            canonicalPath: "/work/OrderService.cs",
            requestedLine: 25,
            boundLine: nil,
            sessionID: 1
        )
        let missing = makeBreakpoint(
            id: "bp-missing",
            canonicalPath: "/work/DoesNotExist.cs",
            requestedLine: 10,
            boundLine: nil,
            sessionID: 1
        )
        let backend = MockDebugBackend()
        backend.setSession(makeSnapshot(sessionID: 1, stage: .running))
        backend.setBreakpoints([bound, requestedOnly, missing])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.selectSession(sessionID: 1)
        controller.applyBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/work",
            sessionId: 1,
            breakpoints: [bound, requestedOnly, missing],
            warningMessage: nil
        ))
        var opened: [(String, UInt32)] = []
        controller.onOpenLocation = { path, line, _ in opened.append((path, line)) }

        controller.openBreakpointSettingsPeek(breakpointID: "bp-bound")
        #expect(opened.last?.0 == URL(fileURLWithPath: "/work/OrderService.cs").standardizedFileURL.path)
        #expect(opened.last?.1 == 27)
        #expect(controller.editingBreakpointID == "bp-bound")
        #expect(controller.editingBreakpointLocation?.line == 27)
        #expect(controller.editingCondition == "x > 0")

        controller.openBreakpointSettingsPeek(breakpointID: "bp-requested")
        #expect(opened.last?.1 == 25)
        #expect(controller.editingBreakpointID == "bp-requested")
        #expect(controller.editingBreakpointLocation?.line == 25)

        controller.openBreakpointSettingsPeek(breakpointID: "bp-missing")
        #expect(opened.last?.1 == 10)
        #expect(controller.editingBreakpointID == "bp-missing")
        #expect(controller.editingBreakpointError?.contains("could not be found") == true)

        let noLocation = makeBreakpoint(
            id: "bp-no-location",
            canonicalPath: nil,
            requestedLine: nil,
            boundLine: nil,
            sessionID: 1
        )
        backend.setBreakpoints([noLocation])
        controller.applyBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/work", sessionId: nil, breakpoints: [noLocation], warningMessage: nil
        ))
        let openedCount = opened.count
        controller.openBreakpointSettingsPeek(breakpointID: "bp-no-location")
        #expect(opened.count == openedCount)
        #expect(controller.editingBreakpointError?.contains("no source location") == true)
    }

    @Test("new function breakpoint dialog validates and submits")
    func newFunctionBreakpointSheet() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        controller.openNewFunctionBreakpointSheet()
        #expect(controller.isNewFunctionBreakpointOpen)
        controller.newFunctionBreakpointName = "   "
        controller.submitNewFunctionBreakpoint()
        #expect(controller.newFunctionBreakpointError != nil)
        #expect(backend.upsertFunctionSpecs.isEmpty)
        #expect(controller.isNewFunctionBreakpointOpen)

        controller.newFunctionBreakpointName = "  OrderService.CreateAsync "
        controller.newFunctionBreakpointCondition = "  order != null "
        controller.submitNewFunctionBreakpoint()
        #expect(controller.newFunctionBreakpointError == nil)
        #expect(!controller.isNewFunctionBreakpointOpen)
        #expect(backend.upsertFunctionSpecs.count == 1)
        #expect(backend.upsertFunctionSpecs[0].functionName == "OrderService.CreateAsync")
        #expect(backend.upsertFunctionSpecs[0].condition == "order != null")
        #expect(backend.upsertFunctionSpecs[0].enabled)
        #expect(controller.breakpoints.contains(where: { $0.kind == .function && $0.functionName == "OrderService.CreateAsync" }))
        #expect(controller.newFunctionBreakpointName.isEmpty)
        #expect(controller.newFunctionBreakpointCondition.isEmpty)

        controller.openNewFunctionBreakpointSheet()
        controller.newFunctionBreakpointName = "Worker.Run"
        controller.newFunctionBreakpointCondition = "   "
        controller.submitNewFunctionBreakpoint()
        #expect(backend.upsertFunctionSpecs[1].condition == nil)

        controller.openNewFunctionBreakpointSheet()
        controller.newFunctionBreakpointName = "Scratch"
        controller.dismissNewFunctionBreakpointSheet()
        #expect(!controller.isNewFunctionBreakpointOpen)
        #expect(controller.newFunctionBreakpointName.isEmpty)
        #expect(controller.newFunctionBreakpointError == nil)

        // Editing keeps the same ID and resets bindings; duplicate names are rejected.
        let existing = controller.breakpoints.first { $0.functionName == "OrderService.CreateAsync" }
        #expect(existing != nil)
        controller.editFunctionBreakpoint(id: existing?.id ?? "")
        #expect(controller.isNewFunctionBreakpointOpen)
        #expect(controller.editingFunctionBreakpointID == existing?.id)
        #expect(controller.newFunctionBreakpointName == "OrderService.CreateAsync")
        controller.newFunctionBreakpointCondition = "order != null && order.Total > 0"
        controller.submitNewFunctionBreakpoint()
        #expect(!controller.isNewFunctionBreakpointOpen)
        #expect(backend.upsertFunctionSpecs.last?.id == existing?.id)
        #expect(backend.upsertFunctionSpecs.last?.condition == "order != null && order.Total > 0")
        #expect(controller.breakpoints.filter { $0.functionName == "OrderService.CreateAsync" }.count == 1)

        controller.editFunctionBreakpoint(id: existing?.id ?? "")
        controller.newFunctionBreakpointName = "Worker.Run"
        controller.submitNewFunctionBreakpoint()
        #expect(controller.isNewFunctionBreakpointOpen)
        #expect(controller.newFunctionBreakpointError?.contains("already exists") == true)
    }

    @Test("Resolved function breakpoint location follows the active session binding (#854)")
    func functionBreakpointResolvedLocationFollowsSession() async {
        let backend = MockDebugBackend()
        let session1 = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1)
        let session2 = makeSnapshot(sessionID: 2, stage: .paused, stopGeneration: 1)
        backend.setSessions([session1, session2])
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(session1))
        await settleMainActor()

        let definition = BreakpointRecord(
            id: "fn-1",
            kind: .function,
            canonicalPath: nil,
            requestedLine: nil,
            functionName: "Calculator.Add",
            enabled: true,
            condition: "x > 0",
            hitCountOperator: nil,
            hitCountValue: nil,
            validationError: nil
        )
        controller.applyBreakpointUpdate(BreakpointUpdateEvent(
            workspacePath: "/work",
            sessionId: nil,
            breakpoints: [definition],
            bindings: [
                BreakpointBinding(
                    breakpointId: "fn-1",
                    sessionId: 1,
                    state: .verified,
                    boundLine: 12,
                    message: nil,
                    sourcePath: "/work/Calculator.cs"
                ),
                BreakpointBinding(
                    breakpointId: "fn-1",
                    sessionId: 2,
                    state: .verified,
                    boundLine: 24,
                    message: nil,
                    sourcePath: "/work/Other.cs"
                ),
            ],
            warningMessage: nil
        ))
        var opened: [(String, UInt32)] = []
        controller.onOpenLocation = { path, line, _ in opened.append((path, line)) }

        #expect(controller.breakpoints.first?.boundLine == 12)
        #expect(controller.breakpoints.first?.resolvedSourcePath == "/work/Calculator.cs")
        #expect(DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: controller.breakpoints[0]) == "Calculator.cs:12")
        #expect(controller.canNavigateToBreakpoint(controller.breakpoints[0]))
        controller.navigateToBreakpoint(controller.breakpoints[0])
        #expect(opened.last?.0 == "/work/Calculator.cs")
        #expect(opened.last?.1 == 12)

        controller.selectSession(sessionID: 2)
        #expect(controller.activeSessionID == 2)
        #expect(controller.breakpoints.first?.boundLine == 24)
        #expect(controller.breakpoints.first?.resolvedSourcePath == "/work/Other.cs")
        #expect(DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: controller.breakpoints[0]) == "Other.cs:24")
        controller.navigateToBreakpoint(controller.breakpoints[0])
        #expect(opened.last?.0 == "/work/Other.cs")
        #expect(opened.last?.1 == 24)

        controller.selectSession(sessionID: 1)
        #expect(controller.breakpoints.first?.resolvedSourcePath == "/work/Calculator.cs")

        // A binding with line 0 or no source has no location to show or open.
        controller.applyBreakpointUpdate(BreakpointUpdateEvent(
            workspacePath: "/work",
            sessionId: nil,
            breakpoints: [definition],
            bindings: [
                BreakpointBinding(
                    breakpointId: "fn-1",
                    sessionId: 1,
                    state: .verified,
                    boundLine: 0,
                    message: nil,
                    sourcePath: nil
                )
            ],
            warningMessage: nil
        ))
        let unlocated = controller.breakpoints[0]
        #expect(DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: unlocated) == "Bound")
        #expect(DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: unlocated, isSessionActive: false) == "Not resolved")
        #expect(!controller.canNavigateToBreakpoint(controller.breakpoints[0]))
    }

    @Test("exception rules filter, mutate and restore defaults")
    func exceptionSettings() {
        let backend = MockDebugBackend()
        backend.setExceptionRules([
            ExceptionRule(exceptionType: "System.NullReferenceException", breakWhenThrown: false, breakOnUserUnhandled: true),
            ExceptionRule(exceptionType: "System.OperationCanceledException", breakWhenThrown: true, breakOnUserUnhandled: false, isCustom: true),
        ])
        backend.setExceptionCapabilities(ExceptionCapabilities(
            supportsThrown: true,
            supportsUserUnhandled: true,
            supportsPerTypeFilters: true,
            explanation: "Supported."
        ))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        #expect(controller.exceptionCapabilities?.supportsThrown == true)

        controller.exceptionSearchQuery = "canceled"
        #expect(controller.filteredExceptionRules.map(\.exceptionType) == ["System.OperationCanceledException"])
        controller.exceptionSearchQuery = ""

        controller.setExceptionRule(
            exceptionType: "System.NullReferenceException",
            breakWhenThrown: true,
            breakOnUserUnhandled: false
        )
        #expect(backend.setExceptionRuleCalls.count == 1)
        #expect(backend.setExceptionRuleCalls[0].breakWhenThrown)
        #expect(!backend.setExceptionRuleCalls[0].breakOnUserUnhandled)
        #expect(controller.exceptionRules.first(where: { $0.exceptionType == "System.NullReferenceException" })?.breakWhenThrown == true)

        controller.addCustomExceptionRule("  My.App.CustomException ")
        #expect(backend.addCustomExceptionRuleCalls == ["My.App.CustomException"])
        #expect(controller.exceptionRules.contains(where: { $0.exceptionType == "My.App.CustomException" }))

        controller.addCustomExceptionRule("   ")
        #expect(backend.addCustomExceptionRuleCalls.count == 1)

        controller.removeCustomExceptionRule("My.App.CustomException")
        #expect(backend.removeCustomExceptionRuleCalls == ["My.App.CustomException"])
        #expect(controller.exceptionRules.contains(where: { $0.exceptionType == "My.App.CustomException" }) == false)

        backend.setRestoreDefaultExceptionRulesResult([
            ExceptionRule(exceptionType: "System.Exception", breakWhenThrown: false, breakOnUserUnhandled: true)
        ])
        controller.restoreDefaultExceptionRules()
        #expect(backend.restoreDefaultExceptionRulesCalls == 1)
        #expect(controller.exceptionRules.map(\.exceptionType) == ["System.Exception"])
    }

    @Test("exception helper toggles break-when-thrown bidirectionally and formats details")
    func exceptionHelper() async {
        let backend = MockDebugBackend()
        backend.setExceptionRules([
            ExceptionRule(exceptionType: "System.NullReferenceException", breakWhenThrown: false, breakOnUserUnhandled: true)
        ])
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 3, stopReason: .exception)
        backend.setSession(snapshot)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        let helper = makeExceptionHelper(sessionID: 1, stopGeneration: 3, breakWhenThrown: false)
        backend.emit(.exceptionPaused(helper))
        await settleMainActor()
        #expect(controller.activeExceptionHelper == helper)
        #expect(controller.selectedInnerExceptionIndex == nil)

        // Stale generation exception events are discarded.
        backend.emit(.exceptionPaused(makeExceptionHelper(sessionID: 1, stopGeneration: 2, exceptionType: "Old.Stale")))
        await settleMainActor()
        #expect(controller.activeExceptionHelper?.exceptionType == "System.NullReferenceException")

        controller.selectedInnerExceptionIndex = 0
        let formatted = controller.formattedExceptionDetailsText()
        #expect(formatted.contains("System.NullReferenceException"))
        #expect(formatted.contains("Object reference not set"))
        #expect(formatted.contains("System.InvalidOperationException"))
        #expect(formatted.contains("Inner failure"))
        #expect(formatted.contains("OrderService.cs:25"))

        controller.toggleBreakWhenActiveExceptionThrown()
        #expect(controller.activeExceptionHelper?.breakWhenThrownEnabled == true)
        #expect(backend.setExceptionRuleCalls.count == 1)
        #expect(backend.setExceptionRuleCalls[0].exceptionType == "System.NullReferenceException")
        #expect(backend.setExceptionRuleCalls[0].breakWhenThrown == true)
        #expect(backend.setExceptionRuleCalls[0].breakOnUserUnhandled == true)
        #expect(controller.exceptionRules.first?.breakWhenThrown == true)

        // Toggling back flips both the rule and helper.
        controller.toggleBreakWhenActiveExceptionThrown()
        #expect(controller.activeExceptionHelper?.breakWhenThrownEnabled == false)
        #expect(backend.setExceptionRuleCalls[1].breakWhenThrown == false)
        #expect(controller.exceptionRules.first?.breakWhenThrown == false)

        // Direct setExceptionRule updates a matching active helper bidirectionally.
        controller.setExceptionRule(
            exceptionType: "System.NullReferenceException",
            breakWhenThrown: true,
            breakOnUserUnhandled: false
        )
        #expect(controller.activeExceptionHelper?.breakWhenThrownEnabled == true)

        controller.dismissExceptionHelper()
        #expect(controller.activeExceptionHelper == nil)
        #expect(controller.selectedInnerExceptionIndex == nil)
        controller.toggleBreakWhenActiveExceptionThrown()
        #expect(backend.setExceptionRuleCalls.count == 3)
    }

    @Test("paused inspection loads stack, variables, watches and pinned tips; frame selection refreshes scope")
    func inspectionAndFrameSelection() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 2, activeThreadID: 10, activeFrameID: 100)
        backend.setSession(snapshot)
        backend.setThreads([
            DebugThreadInfo(id: 10, name: "Main", topFrameLocation: "OrderService.cs:25", isActive: true),
            DebugThreadInfo(id: 20, name: "Worker", topFrameLocation: "Worker.cs:9", isActive: false),
        ])
        backend.setCallStack([
            makeFrame(stopGeneration: 2, threadID: 10, frameID: 100, sourceLine: 25, sourceColumn: 9),
            makeFrame(stopGeneration: 2, threadID: 10, frameID: 101, methodSignature: "OrdersController.Post()", sourceLine: 12, sourceColumn: 3),
        ], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(
            sessionID: 1,
            stopGeneration: 2,
            frameID: 100,
            locals: [DebugVariableNode(id: "local:1", name: "order", value: "Order #1", typeName: "Order", variablesReference: 500, hasChildren: true)],
            autos: [DebugVariableNode(id: "auto:1", name: "total", value: "149.90")]
        ))
        backend.setVariables(DebugVariablesSnapshot(
            sessionID: 1,
            stopGeneration: 2,
            frameID: 101,
            locals: [DebugVariableNode(id: "local:2", name: "controller", value: "OrdersController")],
            autos: []
        ))
        backend.setWatches([makeWatch(id: "watch-1", expression: "order.Total", value: "149.90")])
        backend.setPinnedDataTips([makePinned()])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        var opened: [(String, UInt32, UInt32?)] = []
        controller.onOpenLocation = { opened.append(($0, $1, $2)) }

        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()
        #expect(backend.getThreadsCalls.count == 1)
        #expect(backend.getCallStackCalls.count == 1)
        #expect(backend.getCallStackCalls[0].justMyCode)
        #expect(!backend.getCallStackCalls[0].showExternalCode)
        #expect(controller.threads.count == 2)
        #expect(controller.selectedThreadID == 10)
        #expect(controller.callStack.map(\.frameID) == [100, 101])
        #expect(controller.selectedFrameID == 100)
        #expect(controller.activeExecutionFrame?.frameID == 100)
        #expect(controller.selectedCallerFrame == nil)
        #expect(controller.locals.map(\.name) == ["order"])
        #expect(controller.autos.map(\.name) == ["total"])
        #expect(controller.watches.first?.value == "149.90")
        #expect(controller.pinnedDataTips.count == 1)
        #expect(backend.listWatchesCalls.last?.stopGeneration == 2)
        #expect(backend.listWatchesCalls.last?.frameID == 100)
        #expect(backend.listPinnedCalls.last?.stopGeneration == 2)
        // Auto-navigation opens the active paused frame on stop.
        #expect(opened.count == 1)
        #expect(opened[0].0 == "/work/OrderService.cs")
        #expect(opened[0].1 == 25)
        #expect(opened[0].2 == 9)
        opened.removeAll()

        controller.selectFrame(101, navigateToSource: false)
        #expect(controller.selectedFrameID == 101)
        #expect(controller.activeExecutionFrame?.frameID == 100)
        #expect(controller.selectedCallerFrame?.frameID == 101)
        #expect(controller.locals.map(\.name) == ["controller"])
        #expect(controller.autos.isEmpty)
        #expect(backend.getVariablesCalls.last?.frameID == 101)
        #expect(backend.continueCalls.isEmpty)
        #expect(backend.stepOverCalls.isEmpty)
        #expect(opened.isEmpty)

        _ = controller.setVariableValue(parentReference: 0, name: "controller", value: "null")
        #expect(backend.setVariableCalls.last?.frameID == 101)
        controller.selectFrame(101, navigateToSource: true)
        #expect(opened.count == 1)
        #expect(opened[0].0 == "/work/OrderService.cs")
        #expect(opened[0].1 == 12)
        #expect(opened[0].2 == 3)

        controller.selectFrame(100, navigateToSource: false)
        #expect(controller.selectedCallerFrame == nil)
        #expect(controller.locals.map(\.name) == ["order"])

        // Selecting another thread reloads its stack and refreshes variables.
        backend.setCallStack([
            makeFrame(stopGeneration: 2, threadID: 20, frameID: 200, methodSignature: "Worker.Run()", sourceFile: "/work/Worker.cs", sourceLine: 9)
        ], forThread: 20)
        backend.setVariables(DebugVariablesSnapshot(
            sessionID: 1,
            stopGeneration: 2,
            frameID: 200,
            locals: [DebugVariableNode(id: "local:3", name: "job", value: "Job #2")],
            autos: []
        ))
        controller.selectThread(20)
        #expect(controller.selectedThreadID == 20)
        #expect(controller.callStack.map(\.frameID) == [200])
        #expect(controller.selectedFrameID == 200)
        #expect(controller.locals.map(\.name) == ["job"])
        #expect(backend.getCallStackCalls.last?.threadID == 20)

        // Toggling external code reloads with the flag and preserves the selection when present.
        backend.setCallStack([
            makeFrame(stopGeneration: 2, threadID: 20, frameID: 200, methodSignature: "Worker.Run()", sourceFile: "/work/Worker.cs", sourceLine: 9),
            makeFrame(stopGeneration: 2, threadID: 20, frameID: 201, methodSignature: "[External Code]", sourceFile: nil, sourceLine: nil, sourceColumn: nil, isExternalCode: true, hasSource: false),
        ], forThread: 20)
        controller.toggleShowExternalCode()
        #expect(controller.showExternalCode)
        #expect(backend.getCallStackCalls.last?.showExternalCode == true)
        #expect(controller.callStack.count == 2)
        #expect(controller.selectedFrameID == 200)
    }

    @Test("Stepping restores expanded roots with new references and respects collapse")
    func stepRestoresExpandedRoots() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        for stop in UInt64(1)...3 {
            let ref = 500 + stop
            backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
            backend.setCallStack([makeFrame(stopGeneration: stop)], forThread: 10)
            let root = DebugVariableNode(id: "order", name: "order", value: "{Order}", variablesReference: ref, hasChildren: true)
            backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: stop, frameID: 100, locals: [root], autos: [root]))
            backend.setExpandResult([DebugVariableNode(id: "id", name: "Id", value: String(stop))], forReference: ref)
            backend.emit(.sessionUpdated(makeSnapshot(stopGeneration: stop)))
            await settleMainActor()
            if stop == 1 { controller.expandVariable(reference: ref, ancestors: []) }
            if stop == 2 {
                #expect(controller.expandedVariableChildren[ref]?.first?.value == "2")
                controller.collapseVariable(reference: ref)
            }
            backend.emit(.sessionUpdated(makeSnapshot(stage: .running, stopGeneration: stop)))
            await settleMainActor()
        }
        #expect(backend.expandCalls.map(\.reference) == [501, 502])
    }

    @Test("variable expansion captures error rows, collapses descendants and setVariable keeps previous values on rejection")
    func variableExpansionAndSetVariable() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 2, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(
            sessionID: 1,
            stopGeneration: 2,
            frameID: 100,
            locals: [
                DebugVariableNode(
                    id: "local:order",
                    name: "order",
                    value: "Order #1",
                    typeName: "Order",
                    variablesReference: 500,
                    hasChildren: true,
                    canSetValue: true
                )
            ],
            autos: []
        ))
        backend.setExpandResult([
            DebugVariableNode(id: "child:500:0:Items", name: "Items", value: "Count = 3", variablesReference: 701, hasChildren: true)
        ], forReference: 500)
        backend.setExpandResult([
            DebugVariableNode(
                id: "error:701",
                name: "<error>",
                value: "Evaluation timed out",
                variablesReference: 0,
                hasChildren: false,
                errorMessage: "Evaluation timed out"
            )
        ], forReference: 701)
        backend.setSetVariableHandler { _, _, parent, name, value in
            if name == "Rejected" {
                return DebugVariableNode(
                    id: "set:\(parent):\(name)",
                    name: name,
                    value: "",
                    errorMessage: "The previous value was kept.",
                    canSetValue: false
                )
            }
            return DebugVariableNode(
                id: "set:\(parent):\(name)",
                name: name,
                value: value,
                typeName: "string",
                variablesReference: 0,
                hasChildren: false,
                canSetValue: true
            )
        }

        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.expandVariable(reference: 500, ancestors: [])
        #expect(backend.expandCalls.count == 1)
        #expect(backend.expandCalls[0].reference == 500)
        #expect(controller.expandedVariableChildren[500]?.map(\.name) == ["Items"])
        #expect(controller.expandingVariableRefs.isEmpty)
        #expect(controller.variableExpansionErrors.isEmpty)

        controller.expandVariable(reference: 701, ancestors: [500])
        #expect(controller.variableExpansionErrors[701] == "Evaluation timed out")
        #expect(controller.expandedVariableChildren[701] == nil)
        #expect(controller.expandingVariableRefs.isEmpty)

        controller.expandVariable(reference: 702, ancestors: [702])
        #expect(controller.variableExpansionErrors[702] == "Cycle detected")

        // Collapsing the parent prunes descendant caches.
        controller.expandVariable(reference: 500, ancestors: [])
        controller.collapseVariable(reference: 500)
        #expect(controller.expandedVariableChildren[500] == nil)
        #expect(controller.variableExpansionErrors[701] == nil)

        // Set a child value successfully.
        let updated = controller.setVariableValue(parentReference: 500, name: "Items", value: "[]")
        #expect(updated?.value == "[]")
        #expect(controller.setVariableError == nil)
        #expect(backend.setVariableCalls.count == 1)
        #expect(backend.setVariableCalls[0].parentReference == 500)
        #expect(backend.setVariableCalls[0].name == "Items")
        #expect(backend.setVariableCalls[0].value == "[]")
        // Root local update when parent scope is matched by name.
        let rootUpdated = controller.setVariableValue(parentReference: 0, name: "order", value: "Order #9")
        #expect(rootUpdated?.value == "Order #9")
        #expect(controller.locals.first?.value == "Order #9")

        let rejected = controller.setVariableValue(parentReference: 500, name: "Rejected", value: "bad")
        #expect(rejected == nil)
        #expect(controller.setVariableError == "The previous value was kept.")
        #expect(controller.locals.first?.value == "Order #9")
    }

    @Test("watches and QuickWatch evaluate in the active frame and discard stale results")
    func watchesAndQuickWatch() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 2, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 2, frameID: 100))
        backend.setWatches([])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.addWatch("  order.Total  ")
        #expect(backend.addWatchCalls == ["order.Total"])
        #expect(controller.watches.map(\.expression) == ["order.Total"])
        controller.addWatch("   ")
        #expect(backend.addWatchCalls.count == 1)

        let id = controller.watches[0].id
        controller.updateWatch(id: id, expression: "order.Count")
        #expect(backend.updateWatchCalls.last?.0 == id)
        #expect(backend.updateWatchCalls.last?.1 == "order.Count")
        #expect(controller.watches.first?.expression == "order.Count")
        controller.updateWatch(id: id, expression: "  ")
        #expect(backend.updateWatchCalls.count == 1)

        let beforeRefreshCalls = backend.listWatchesCalls.count
        controller.refreshWatch(id: id)
        #expect(backend.listWatchesCalls.count == beforeRefreshCalls + 1)
        #expect(backend.listWatchesCalls.last?.sessionID == 1)
        #expect(backend.listWatchesCalls.last?.stopGeneration == 2)
        #expect(backend.listWatchesCalls.last?.frameID == 100)

        controller.openQuickWatch(expression: "  order.Total * 2 ")
        #expect(controller.isQuickWatchOpen)
        #expect(controller.quickWatchExpression == "order.Total * 2")
        #expect(backend.quickWatchCalls.count == 1)
        #expect(controller.quickWatchResult?.value == "value(order.Total * 2)")
        #expect(controller.quickWatchResult?.frameID == 100)

        controller.quickWatchExpression = "order.Count"
        controller.reevaluateQuickWatch()
        #expect(backend.quickWatchCalls.count == 2)
        #expect(controller.quickWatchResult?.expression == "order.Count")

        // A mismatched stale reply is discarded.
        backend.setQuickWatchHandler { session, stop, frame, expression in
            DebugEvaluateResult(
                sessionID: session,
                stopGeneration: stop - 1,
                frameID: frame,
                expression: expression,
                value: "stale"
            )
        }
        controller.reevaluateQuickWatch()
        #expect(controller.quickWatchResult == nil)
        backend.setQuickWatchHandler { session, stop, frame, expression in
            DebugEvaluateResult(
                sessionID: session,
                stopGeneration: stop,
                frameID: frame,
                expression: expression,
                value: "fresh"
            )
        }
        controller.reevaluateQuickWatch()
        #expect(controller.quickWatchResult?.value == "fresh")

        controller.promoteQuickWatchToWatch()
        #expect(backend.addWatchCalls.last == "order.Count")
        #expect(controller.watches.contains(where: { $0.expression == "order.Count" }))
        #expect(!controller.isQuickWatchOpen)
        #expect(controller.quickWatchResult == nil)

        controller.openQuickWatch(expression: "order")
        controller.dismissQuickWatch()
        #expect(!controller.isQuickWatchOpen)
        #expect(controller.quickWatchExpression.isEmpty)
        #expect(controller.quickWatchResult == nil)

        // QuickWatch outside a paused live session never calls the backend.
        let running = makeSnapshot(stage: .running, stopGeneration: 3, activeThreadID: nil, activeFrameID: nil)
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        let callsBefore = backend.quickWatchCalls.count
        controller.openQuickWatch(expression: "order")
        #expect(backend.quickWatchCalls.count == callsBefore)
        #expect(controller.quickWatchResult?.errorMessage != nil)
        controller.dismissQuickWatch()

        // Removing and clearing watches delegates to the backend.
        controller.removeWatch(id: id)
        #expect(backend.removeWatchCalls == [id])
        controller.clearWatches()
        #expect(backend.clearWatchesCalls == 1)
    }

    @Test("hover and pinned DataTips gate by stop context and persist edits")
    func hoverAndPinnedDataTips() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 2, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 2, frameID: 100))
        backend.setPinnedDataTips([
            makePinned(id: "pin-1", canonicalPath: "/work/OrderService.cs", line: 25, expression: "order", collapsed: false),
            makePinned(id: "pin-2", canonicalPath: "/work/Worker.cs", line: 12, expression: "job", collapsed: false),
        ])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.requestHoverDataTip(expression: "order.Total", filePath: "/work/OrderService.cs", line: 25)
        #expect(backend.hoverCalls.count == 1)
        #expect(backend.hoverCalls[0].sessionID == 1)
        #expect(backend.hoverCalls[0].stopGeneration == 2)
        #expect(backend.hoverCalls[0].frameID == 100)
        #expect(controller.activeHoverDataTip?.value == "hover(order.Total)")
        #expect(controller.hoverDataTipAnchor?.filePath == "/work/OrderService.cs")
        #expect(controller.hoverDataTipAnchor?.line == 25)

        // Stale responses with mismatched context are discarded.
        backend.setHoverHandler { session, stop, frame, expression in
            DebugEvaluateResult(
                sessionID: session,
                stopGeneration: stop - 1,
                frameID: frame,
                expression: expression,
                value: "stale"
            )
        }
        controller.requestHoverDataTip(expression: "order.Count", filePath: "/work/OrderService.cs", line: 25)
        #expect(controller.activeHoverDataTip == nil)
        #expect(controller.hoverDataTipAnchor?.line == 25)

        // A nil hover result clears the active tip.
        backend.setHoverHandler { _, _, _, _ in nil }
        controller.requestHoverDataTip(expression: "order", filePath: "/work/OrderService.cs", line: 25)
        #expect(controller.activeHoverDataTip == nil)

        backend.setHoverHandler { session, stop, frame, expression in
            DebugEvaluateResult(
                sessionID: session,
                stopGeneration: stop,
                frameID: frame,
                expression: expression,
                value: "ok"
            )
        }
        controller.requestHoverDataTip(expression: "order", filePath: "/work/OrderService.cs", line: 25)
        controller.dismissHoverDataTip()
        #expect(controller.activeHoverDataTip == nil)
        #expect(controller.hoverDataTipAnchor == nil)

        // Hover requests outside paused live stops are not evaluated.
        let running = makeSnapshot(stage: .running, stopGeneration: 3, activeThreadID: nil, activeFrameID: nil)
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        let hoverCallsBefore = backend.hoverCalls.count
        controller.requestHoverDataTip(expression: "order", filePath: "/work/OrderService.cs", line: 25)
        #expect(backend.hoverCalls.count == hoverCallsBefore)
        #expect(controller.activeHoverDataTip == nil)

        // Pinned DataTip operations use canonical paths and delegate edits.
        #expect(controller.pinnedDataTipsForFile("/work/./OrderService.cs").map(\.id) == ["pin-1"])
        #expect(controller.pinnedDataTipsForFile("/work/Worker.cs").map(\.id) == ["pin-2"])

        controller.pinDataTip(filePath: "/work/./OrderService.cs", line: 30, expression: "  order.Items  ")
        #expect(backend.pinDatatipCalls.count == 1)
        #expect(backend.pinDatatipCalls[0].0 == URL(fileURLWithPath: "/work/OrderService.cs").standardizedFileURL.path)
        #expect(backend.pinDatatipCalls[0].1 == 30)
        #expect(backend.pinDatatipCalls[0].2 == "order.Items")
        #expect(controller.pinnedDataTips.count == 3)

        controller.pinDataTip(filePath: "/work/OrderService.cs", line: 31, expression: "   ")
        #expect(backend.pinDatatipCalls.count == 1)

        controller.updatePinnedDataTipNote(id: "pin-1", note: "Check order total")
        #expect(backend.updatePinnedCalls.last?.id == "pin-1")
        #expect(backend.updatePinnedCalls.last?.note == "Check order total")
        #expect(backend.updatePinnedCalls.last?.offsetX == nil)
        #expect(backend.updatePinnedCalls.last?.offsetY == nil)
        #expect(controller.pinnedDataTips.first(where: { $0.id == "pin-1" })?.note == "Check order total")

        controller.updatePinnedDataTipPosition(id: "pin-1", offsetX: 12.5, offsetY: -4)
        #expect(backend.updatePinnedCalls.last?.offsetX == 12.5)
        #expect(backend.updatePinnedCalls.last?.offsetY == -4)
        #expect(backend.updatePinnedCalls.last?.note == nil)

        controller.togglePinnedDataTipCollapsed(id: "pin-1")
        #expect(backend.updatePinnedCalls.last?.collapsed == true)
        #expect(controller.pinnedDataTips.first(where: { $0.id == "pin-1" })?.collapsed == true)
        controller.togglePinnedDataTipCollapsed(id: "pin-1")
        #expect(backend.updatePinnedCalls.last?.collapsed == false)

        controller.unpinDataTip(id: "pin-2")
        #expect(backend.unpinDatatipCalls == ["pin-2"])
        #expect(controller.pinnedDataTips.count == 2)

        controller.clearAllPinnedDataTips()
        #expect(backend.clearPinnedDatatipsCalls == 1)
        #expect(controller.pinnedDataTips.isEmpty)
    }
}

// MARK: - Console, PerfTips, Diagnostic Tools, Hot Reload, Historical & AI

@Suite("Debug controller console, diagnostics, Hot Reload, history and AI (#142, #248–#259, #490, #819, #824)")
@MainActor
struct DebugControllerAdvancedTests {
    @Test("debug console filters active entries and keeps per-session buffers isolated")
    func consoleFiltersAndBuffers() async {
        let backend = MockDebugBackend()
        let snapshotA = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1)
        let snapshotB = makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(snapshotA)
        backend.setSession(snapshotB)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshotA))
        await settleMainActor()

        let stdout = DebugConsoleEntry(sessionId: 1, seq: 1, timestampMs: 1, category: .stdout, message: "Hello world", variablesReference: 0, hasChildren: false, typeName: nil)
        let error = DebugConsoleEntry(sessionId: 1, seq: 2, timestampMs: 2, category: .stderr, message: "Boom failure", variablesReference: 0, hasChildren: false, typeName: nil)
        let repl = DebugConsoleEntry(sessionId: 1, seq: 3, timestampMs: 3, category: .replOutput, message: "42", variablesReference: 0, hasChildren: false, typeName: "int")
        let background = DebugConsoleEntry(sessionId: 2, seq: 1, timestampMs: 4, category: .stdout, message: "Background", variablesReference: 0, hasChildren: false, typeName: nil)
        backend.emit(.consoleAppended(stdout))
        backend.emit(.consoleAppended(error))
        backend.emit(.consoleAppended(repl))
        backend.emit(.consoleAppended(background))
        backend.emit(.consoleAppended(stdout)) // duplicate seq ignored
        await settleMainActor()
        #expect(controller.consoleEntries.map(\.seq) == [1, 2, 3])
        #expect(controller.filteredConsoleEntries.count == 3)

        controller.consoleCategoryFilters = [.stderr]
        #expect(controller.filteredConsoleEntries.map(\.message) == ["Boom failure"])
        controller.consoleCategoryFilters = []
        controller.consoleSearchQuery = "hello"
        #expect(controller.filteredConsoleEntries.map(\.message) == ["Hello world"])
        controller.consoleSearchQuery = "FAILURE"
        #expect(controller.filteredConsoleEntries.map(\.message) == ["Boom failure"])
        controller.consoleSearchQuery = ""

        controller.clearConsole()
        #expect(backend.clearConsoleCalls == [1])
        #expect(controller.consoleEntries.isEmpty)
        #expect(controller.filteredConsoleEntries.isEmpty)

        // The background session kept its own buffer.
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", stage: .paused, stopGeneration: 2, activeThreadID: 30, activeFrameID: 300)))
        await settleMainActor()
        controller.selectSession(sessionID: 2)
        #expect(controller.activeSessionID == 2)
        #expect(controller.consoleEntries.map(\.message) == ["Background"])
        #expect(backend.queryConsoleCalls.contains(where: { $0.sessionID == 2 }))
    }

    @Test("immediate prompt requires a paused live session, preserves input on errors and recalls history")
    func immediatePrompt() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 2, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 2, frameID: 100))
        backend.setConsoleHistory(["order.Total", "order.Count"], for: 1)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        #expect(!controller.isImmediatePromptEnabled)
        controller.immediateInput = "order.Total"
        controller.submitImmediateExpression()
        #expect(controller.immediatePromptError != nil)
        #expect(controller.immediateInput == "order.Total")
        #expect(backend.evaluateImmediateCalls.isEmpty)
        controller.immediateInput = ""

        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        #expect(controller.isImmediatePromptEnabled)
        #expect(controller.immediateHistory == ["order.Total", "order.Count"])

        controller.recallPreviousImmediateCommand()
        #expect(controller.immediateInput == "order.Count")
        #expect(controller.immediateHistoryIndex == 1)
        controller.recallPreviousImmediateCommand()
        #expect(controller.immediateInput == "order.Total")
        #expect(controller.immediateHistoryIndex == 0)
        controller.recallPreviousImmediateCommand()
        #expect(controller.immediateInput == "order.Total")
        #expect(controller.immediateHistoryIndex == 0)
        controller.recallNextImmediateCommand()
        #expect(controller.immediateInput == "order.Count")
        #expect(controller.immediateHistoryIndex == 1)
        controller.recallNextImmediateCommand()
        #expect(controller.immediateInput.isEmpty)
        #expect(controller.immediateHistoryIndex == nil)
        controller.recallNextImmediateCommand()
        #expect(controller.immediateInput.isEmpty)

        controller.immediateInput = "  order.Total + 1 "
        controller.submitImmediateExpression()
        #expect(backend.evaluateImmediateCalls.count == 1)
        #expect(backend.evaluateImmediateCalls[0].expression == "order.Total + 1")
        #expect(controller.immediatePromptError == nil)
        #expect(controller.immediateInput.isEmpty)
        #expect(controller.consoleEntries.last?.message == "value(order.Total + 1)")
        #expect(controller.immediateHistory.last == "order.Total + 1")

        // Backend error entries preserve the input for editing and retry.
        backend.setImmediateHandler { session, _, _, expression in
            DebugConsoleEntry(
                sessionId: session,
                seq: 99,
                timestampMs: 99,
                category: .replError,
                message: "CS0103: name '\(expression)' does not exist",
                variablesReference: 0,
                hasChildren: false,
                typeName: nil
            )
        }
        controller.immediateInput = "missingVar"
        controller.submitImmediateExpression()
        #expect(controller.immediatePromptError?.contains("CS0103") == true)
        #expect(controller.immediateInput == "missingVar")
        #expect(controller.immediateHistory.last == "missingVar")
        #expect(controller.consoleEntries.contains(where: { $0.category == .replError }))

        // A stale reply tagged for another session is discarded and keeps input.
        backend.setImmediateHandler { _, _, _, expression in
            DebugConsoleEntry(
                sessionId: 99,
                seq: 100,
                timestampMs: 100,
                category: .replOutput,
                message: "stale",
                variablesReference: 0,
                hasChildren: false,
                typeName: nil
            )
        }
        controller.immediateInput = "order"
        controller.submitImmediateExpression()
        #expect(controller.immediateInput == "order")
        #expect(controller.immediatePromptError != nil)
        #expect(controller.consoleEntries.contains(where: { $0.message == "stale" }) == false)

        // Historical mode disables the prompt and blocks evaluation.
        backend.setImmediateHandler { session, _, _, expression in
            DebugConsoleEntry(sessionId: session, seq: 101, timestampMs: 101, category: .replOutput, message: expression, variablesReference: 0, hasChildren: false, typeName: nil)
        }
        backend.setHistoricalSnapshots([makeHistoricalSnapshot(snapshotID: 7, sessionID: 1, stopGeneration: 2)], for: 1)
        controller.activateHistoricalSnapshot(snapshotID: 7)
        #expect(controller.isHistoricalMode)
        #expect(!controller.isImmediatePromptEnabled)
        let callsBefore = backend.evaluateImmediateCalls.count
        controller.immediateInput = "order"
        controller.submitImmediateExpression()
        #expect(backend.evaluateImmediateCalls.count == callsBefore)
        #expect(controller.immediateInput == "order")
        #expect(controller.immediatePromptError != nil)
    }

    @Test("Immediate prompt stays available while evaluating and keeps a next expression (#983)")
    func immediatePromptDuringEvaluation() async throws {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 2, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 2, frameID: 100))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()

        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        backend.setImmediateHandler { session, _, _, expression in
            _ = release.wait(timeout: .now() + 10)
            return DebugConsoleEntry(sessionId: session, seq: 5, timestampMs: 5, category: .replOutput, message: expression, variablesReference: 0, hasChildren: false, typeName: nil)
        }
        backend.useQueuedCallExecutor()
        controller.immediateInput = "total + 1"
        controller.submitImmediateExpression()
        #expect(controller.isImmediatePromptAvailable)
        #expect(!controller.isImmediatePromptEnabled)
        #expect(controller.isImmediateEvaluationPending)

        controller.immediateInput = "total + 2"
        controller.submitImmediateExpression()
        #expect(controller.immediatePromptError == nil)
        #expect(controller.immediateInput == "total + 2")

        release.signal()
        for _ in 0..<500 where controller.isImmediateEvaluationPending {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isImmediatePromptEnabled)
        #expect(controller.immediateInput == "total + 2")
        #expect(backend.evaluateImmediateCalls.map(\.expression) == ["total + 1"])
    }

    @Test("Immediate ordering keeps input before late result/error batches and retains failed history across sessions")
    func immediateOrderingAndHistoryAcrossSessions() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 2, activeFrameID: 100)
        let other = makeSnapshot(sessionID: 2, stage: .paused, stopGeneration: 1, activeFrameID: 200)
        backend.setSessions([paused, other])
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 2, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 2, frameID: 100))
        backend.setCallStack([makeFrame(stopGeneration: 1, frameID: 200)], forThread: 20)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 2, stopGeneration: 1, frameID: 200))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        #expect(controller.isImmediatePromptEnabled)

        backend.setImmediateHandler { session, _, _, expression in
            if expression == "bad()" {
                return DebugConsoleEntry(
                    sessionId: session,
                    seq: 4,
                    timestampMs: 4,
                    category: .replError,
                    message: "CS0103: bad",
                    variablesReference: 0,
                    hasChildren: false,
                    typeName: nil
                )
            }
            return DebugConsoleEntry(
                sessionId: session,
                seq: 2,
                timestampMs: 2,
                category: .replOutput,
                message: "42",
                variablesReference: 0,
                hasChildren: false,
                typeName: "int"
            )
        }

        // Result returns synchronously before its input batch arrives; seq ordering inserts input first.
        controller.immediateInput = "? order.Total"
        controller.submitImmediateExpression()
        #expect(controller.consoleEntries.map(\.seq) == [2])
        backend.emit(.consoleBatchAppended(sessionID: 1, entries: [
            DebugConsoleEntry(
                sessionId: 1,
                seq: 1,
                timestampMs: 1,
                category: .replInput,
                message: "? order.Total",
                variablesReference: 0,
                hasChildren: false,
                typeName: nil
            )
        ], evictedCount: 0))
        await settleMainActor()
        #expect(controller.consoleEntries.map(\.seq) == [1, 2])
        #expect(controller.consoleEntries.map(\.category) == [.replInput, .replOutput])
        #expect(controller.consoleEntries.map(\.message) == ["? order.Total", "42"])

        // Error result also stays after a late input batch, keeps typed text, and records history.
        controller.immediateInput = "bad()"
        controller.submitImmediateExpression()
        #expect(controller.immediatePromptError?.contains("CS0103") == true)
        #expect(controller.immediateInput == "bad()")
        #expect(controller.immediateHistory.last == "bad()")
        backend.emit(.consoleBatchAppended(sessionID: 1, entries: [
            DebugConsoleEntry(
                sessionId: 1,
                seq: 3,
                timestampMs: 3,
                category: .replInput,
                message: "bad()",
                variablesReference: 0,
                hasChildren: false,
                typeName: nil
            )
        ], evictedCount: 0))
        await settleMainActor()
        #expect(controller.consoleEntries.map(\.seq) == [1, 2, 3, 4])
        #expect(controller.consoleEntries.suffix(2).map(\.category) == [.replInput, .replError])

        // Failed command history survives switching to another session and back.
        controller.selectSession(sessionID: 2)
        await settleMainActor()
        #expect(controller.activeSessionID == 2)
        controller.selectSession(sessionID: 1)
        await settleMainActor()
        #expect(controller.activeSessionID == 1)
        #expect(controller.immediateHistory.contains("bad()"))
        #expect(controller.immediateHistory.contains("? order.Total"))
    }

    @Test("PerfTip selects exact execution bounds independent of paused inspection", arguments: [UInt64(8420), UInt64(20)])
    func perfTipExactBounds(end: UInt64) {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(sessionID: 1, stopGeneration: 3, elapsedSinceResumeMs: 42))
        backend.setHistoricalSnapshots([makeHistoricalSnapshot(snapshotID: 99, sessionID: 1, stopGeneration: 3)], for: 1)
        var event = makeTimelineEvent(id: 7, relativeMs: end)
        event.elapsedMs = 42
        event.stopGeneration = 3
        event.snapshotId = 99
        backend.setTimelineEvents([makeTimelineEvent(id: 8, relativeMs: end + 10000), event], for: 1)
        controller.selectSession(sessionID: 1)
        controller.timelineSearchQuery = "unrelated"
        controller.focusDiagnosticToolsForPerfTip(sessionID: 1, stopGeneration: 3)
        let start = end >= 42 ? end - 42 : 0
        #expect(controller.selectedTimeRangeMs == start...end)
        #expect(controller.selectedTimelineEventID == 7)
        #expect(controller.timelineEvents.map(\.id) == [7])
        #expect(backend.telemetryQueryCalls.allSatisfy { $0.rangeStartMs == nil })
        #expect(backend.cpuProfileCalls.last?.rangeEndMs == end)
        backend.setSession(makeSnapshot(sessionID: 2))
        controller.selectSession(sessionID: 2)
        #expect(controller.selectedTimeRangeMs == nil)
        controller.focusDiagnosticToolsForPerfTip(sessionID: 1, stopGeneration: 3)
        #expect(controller.activeSessionID == 1)
        #expect(controller.selectedTimeRangeMs == start...end)
        controller.continueExecution()
        #expect(controller.activePerfTipElapsedMs == nil)
    }

    @Test("An evicted PerfTip never substitutes a later stop")
    func perfTipEviction() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(stopGeneration: 3))
        backend.setHistoricalSnapshots([makeHistoricalSnapshot(snapshotID: 99, sessionID: 1, stopGeneration: 3)], for: 1)
        var later = makeTimelineEvent(id: 8, relativeMs: 9999)
        later.snapshotId = 100
        backend.setTimelineEvents([later], for: 1)
        controller.selectSession(sessionID: 1)
        controller.focusDiagnosticToolsForPerfTip(sessionID: 1, stopGeneration: 3)
        #expect(controller.selectedTimeRangeMs == nil)
        #expect(controller.selectedTimelineEventID == nil)
        #expect(controller.perfTipIntervalMessage?.contains("evicted") == true)
    }

    @Test("A PerfTip opens the viewed stop's interval, before its history is captured (#877)")
    func perfTipHistoricalAndUncaptured() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(stopGeneration: 3))
        backend.setHistoricalSnapshots([makeHistoricalSnapshot(snapshotID: 7, sessionID: 1, stopGeneration: 2)], for: 1)
        var earlier = makeTimelineEvent(id: 5, relativeMs: 100)
        earlier.stopGeneration = 2
        earlier.elapsedMs = 30
        earlier.snapshotId = 7
        // The latest stop's event arrives before its snapshot exists.
        var latest = makeTimelineEvent(id: 6, relativeMs: 500)
        latest.stopGeneration = 3
        latest.elapsedMs = 50
        backend.setTimelineEvents([earlier, latest], for: 1)
        controller.selectSession(sessionID: 1)

        controller.focusDiagnosticToolsForPerfTip(sessionID: 1, stopGeneration: 3)
        #expect(controller.selectedTimeRangeMs == 450...500)
        #expect(controller.selectedTimelineEventID == 6)

        controller.activateHistoricalSnapshot(snapshotID: 7)
        controller.focusDiagnosticToolsForPerfTip(sessionID: 1, stopGeneration: 3)
        #expect(controller.selectedTimeRangeMs == 70...100)
        #expect(controller.selectedTimelineEventID == 5)
    }

    @Test("The PerfTip message closes, and clears on Continue (#882)")
    func perfTipMessageClears() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(stopGeneration: 3))
        controller.selectSession(sessionID: 1)

        controller.focusDiagnosticToolsForPerfTip()
        #expect(controller.perfTipIntervalMessage != nil)
        controller.dismissPerfTipIntervalMessage()
        #expect(controller.perfTipIntervalMessage == nil)

        controller.focusDiagnosticToolsForPerfTip()
        #expect(controller.perfTipIntervalMessage != nil)
        controller.continueExecution()
        #expect(controller.perfTipIntervalMessage == nil)
    }

    @Test("A CPU profile that cannot start says so and stays off (#977)")
    func cpuProfileStartFailure() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(sessionID: 1))
        backend.setSession(makeSnapshot(sessionID: 2))
        controller.selectSession(sessionID: 1)
        backend.setCPUProfilingResult { _, _ in false }

        controller.toggleCPUProfiling()
        #expect(!controller.isCPUProfilingRecording)
        #expect(controller.cpuProfilingError != nil)

        controller.selectSession(sessionID: 2)
        #expect(controller.cpuProfilingError == nil)

        controller.toggleCPUProfiling()
        backend.setCPUProfilingResult { _, _ in true }
        controller.toggleCPUProfiling()
        #expect(controller.isCPUProfilingRecording)
        #expect(controller.cpuProfilingError == nil)
    }

    @Test("Events search matches the file, and the selected event follows filters and sessions (#849)")
    func selectedTimelineEvent() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.setSession(makeSnapshot(sessionID: 1))
        backend.setSession(makeSnapshot(sessionID: 2))
        var event = makeTimelineEvent(id: 7, relativeMs: 100)
        event.sourceFile = "/work/Invoice.cs"
        backend.setTimelineEvents([event], for: 1)
        backend.setTimelineEvents([makeTimelineEvent(id: 7, relativeMs: 5)], for: 2)
        controller.selectSession(sessionID: 1)

        controller.timelineSearchQuery = "invoice.cs"
        #expect(controller.timelineEvents.map(\.id) == [7])
        controller.selectTimelineEvent(id: 7)
        #expect(controller.selectedTimelineEvent?.id == 7)

        controller.timelineSearchQuery = "no such text"
        #expect(controller.selectedTimelineEvent == nil)
        controller.timelineSearchQuery = ""
        controller.selectTimelineEvent(id: 7)
        controller.selectSession(sessionID: 2)
        #expect(controller.selectedTimelineEvent == nil)
    }

    @Test("A past stop dims watches and pins, and Continue returns to live first (#851)")
    func historicalModeResume() async {
        let backend = MockDebugBackend()
        backend.setWatches([makeWatch()])
        backend.setPinnedDataTips([makePinned()])
        backend.setCallStack([makeFrame()])
        backend.setHistoricalNavigationState(HistoricalNavigationState(activeSnapshotIndex: nil, totalSnapshots: 1, evictedCount: 0, liveReverseExecutionSupported: false, liveReverseExplanation: ""), for: 1)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(makeSnapshot()))
        await settleMainActor()
        backend.setHistoricalSnapshots([makeHistoricalSnapshot(snapshotID: 7, sessionID: 1, stopGeneration: 1)], for: 1)
        #expect(!controller.canStepBackward)

        controller.activateHistoricalSnapshot(snapshotID: 7)
        await settleMainActor()
        #expect(controller.isHistoricalMode)
        #expect(!controller.watches.contains { !$0.isStale })
        #expect(!controller.pinnedDataTips.contains { $0.isAvailable })
        #expect(controller.canContinueDebugging)
        #expect(controller.canStepExecution)

        controller.continueExecution()
        await settleMainActor()
        #expect(!controller.isHistoricalMode)
        #expect(backend.returnToLiveCalls == [1])
        #expect(backend.continueCalls == [1])
    }

    @Test("List arrows move one row and stop at the ends (#882)")
    func diagnosticListArrows() {
        #expect(diagnosticListSelection(from: nil, in: [1, 2, 3], step: 1) == 1)
        #expect(diagnosticListSelection(from: 2, in: [1, 2, 3], step: 1) == 3)
        #expect(diagnosticListSelection(from: 3, in: [1, 2, 3], step: 1) == 3)
        #expect(diagnosticListSelection(from: 1, in: [1, 2, 3], step: -1) == 1)
        #expect(diagnosticListSelection(from: 9, in: [Int](), step: 1) == nil)
    }

    @Test("PerfTips mirror elapsed time while paused and clear on resume and step")
    func perfTipLifecycle() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1, elapsedSinceResumeMs: 420)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        #expect(controller.activePerfTipElapsedMs == 420)

        var requestedSession: UInt64?
        controller.onRequestDiagnosticTools = { requestedSession = $0 }
        controller.activeDiagnosticTab = .cpuUsage
        controller.focusDiagnosticToolsForPerfTip()
        #expect(controller.activeDiagnosticTab == .events)
        #expect(requestedSession == 1)

        let running = makeSnapshot(stage: .running, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil, elapsedSinceResumeMs: nil)
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        #expect(controller.activePerfTipElapsedMs == nil)

        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        #expect(controller.activePerfTipElapsedMs == 420)
        controller.continueExecution()
        #expect(controller.activePerfTipElapsedMs == nil)
    }

    @Test("Selected Event thread shows the name only for the current stop (#849)")
    func selectedEventThread() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        func event(_ id: UInt64, _ generation: UInt64, _ thread: Int64?) -> DiagnosticTimelineEvent {
            DiagnosticTimelineEvent(id: id, sessionId: 1, timestampMs: id, relativeMs: id, elapsedMs: nil, category: .breakpoint, title: "e\(id)", detail: "", sourceFile: nil, sourceLine: nil, snapshotId: nil, stopGeneration: generation, threadId: thread)
        }
        backend.setTimelineEvents([event(1, 1, 10), event(2, 2, 10), event(3, 2, nil)], for: 1)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        controller.refreshTimeline()

        controller.selectTimelineEvent(id: 1)
        #expect(controller.selectedTimelineEventThread == "#10")
        controller.selectTimelineEvent(id: 2)
        #expect(controller.selectedTimelineEventThread == "#10 · Main")
        controller.selectTimelineEvent(id: 3)
        #expect(controller.selectedTimelineEventThread == nil)
        controller.clearTimelineSelection()
        #expect(controller.selectedTimelineEventID == nil)
    }

    @Test("Selected Event memory skips gaps, compares with the previous stop and hides stale samples (#849)")
    func selectedEventMemory() async {
        let backend = MockDebugBackend()
        backend.setSession(makeSnapshot(stage: .paused, stopGeneration: 1, activeFrameID: 100))
        func event(_ id: UInt64, _ time: UInt64, _ category: DiagnosticEventCategory) -> DiagnosticTimelineEvent {
            DiagnosticTimelineEvent(id: id, sessionId: 1, timestampMs: time, relativeMs: time, elapsedMs: nil, category: category, title: "e\(id)", detail: "", sourceFile: nil, sourceLine: nil, snapshotId: nil, stopGeneration: 1)
        }
        func sample(_ time: UInt64, _ megabytes: UInt64, gap: Bool = false) -> DiagnosticTelemetrySample {
            DiagnosticTelemetrySample(sessionId: 1, timestampMs: time, relativeMs: time, processMemoryBytes: megabytes * 1_048_576, gcHeapBytes: 0, cpuPercentHundredths: 0, isGap: gap, gcGeneration: nil)
        }
        backend.setTimelineEvents([event(1, 1_000, .breakpoint), event(2, 3_500, .step), event(3, 9_000, .output)], for: 1)
        backend.setTelemetrySamples([sample(900, 100), sample(3_000, 103), sample(3_400, 0, gap: true)], for: 1)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(stage: .paused, stopGeneration: 1, activeFrameID: 100)))
        await settleMainActor()
        controller.refreshTimeline()
        controller.refreshTelemetry()

        controller.selectTimelineEvent(id: 1)
        #expect(controller.selectedTimelineEventMemory == "100.0 MB")
        controller.selectTimelineEvent(id: 2)
        #expect(controller.selectedTimelineEventMemory == "103.0 MB (+3.0 MB)")
        controller.selectTimelineEvent(id: 3)
        #expect(controller.selectedTimelineEventMemory == nil)
    }

    @Test("Diagnostic Tools events timeline filters, selects and merges live events")
    func diagnosticEventsTimeline() async {
        let backend = MockDebugBackend()
        let sessionA = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1)
        let sessionB = makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(sessionA)
        backend.setSession(sessionB)
        backend.setTimelineEvents(
            [
                makeTimelineEvent(id: 1, relativeMs: 100, category: .breakpoint, title: "Breakpoint hit"),
                makeTimelineEvent(id: 2, relativeMs: 200, category: .output, title: "Console output"),
            ],
            eviction: DebugTimelineEvictionInfo(evictedCount: 4, retainedFromMs: 50),
            for: 1
        )
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(sessionA))
        await settleMainActor()
        #expect(!backend.timelineQueryCalls.contains(where: { $0.sessionID == 1 }))

        controller.refreshTimeline()
        #expect(controller.timelineEvents.map(\.id) == [1, 2])
        #expect(controller.timelineEvictedCount == 4)
        #expect(controller.timelineRetainedFromMs == 50)
        #expect(backend.timelineQueryCalls.last?.sessionID == 1)
        #expect(backend.timelineQueryCalls.last?.categories == [])

        controller.timelineCategoryFilters = [.output]
        #expect(controller.timelineEvents.map(\.id) == [2])
        #expect(backend.timelineQueryCalls.last?.categories == [], "categories filter the retained events locally")
        controller.timelineCategoryFilters = []
        let queries = backend.timelineQueryCalls.count
        controller.timelineSearchQuery = "breakpoint"
        #expect(controller.timelineEvents.map(\.id) == [1])
        #expect(backend.timelineQueryCalls.count == queries, "search filters retained events")
        controller.timelineSearchQuery = ""

        controller.selectTimelineEvent(id: 2)
        #expect(controller.selectedTimelineEventID == 2)
        controller.refreshTimeline()
        #expect(controller.selectedTimelineEventID == 2)
        controller.selectTimelineEvent(id: 999)
        #expect(controller.selectedTimelineEventID == nil)

        // Live event appends to the active timeline when it matches filters.
        backend.emit(.timelineEventAppended(makeTimelineEvent(id: 3, relativeMs: 300, category: .step, title: "Step complete")))
        backend.emit(.timelineEventAppended(makeTimelineEvent(id: 4, sessionID: 2, relativeMs: 100, title: "Background")))
        await settleMainActor()
        #expect(controller.timelineEvents.map(\.id) == [1, 2, 3])

        // Selecting Session B restores its cached background timeline event.
        backend.setSession(makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", stage: .paused, stopGeneration: 2, activeThreadID: 30, activeFrameID: 300))
        backend.setHistoricalNavigationState(HistoricalNavigationState(totalSnapshots: 0), for: 2)
        backend.setTimelineEvents([makeTimelineEvent(id: 4, sessionID: 2, relativeMs: 100, title: "Background")], for: 2)
        controller.selectSession(sessionID: 2)
        #expect(controller.timelineEvents.map(\.id) == [4])
    }

    @Test("telemetry recording, time range filtering and CPU profiling delegate cleanly")
    func telemetryAndCPUProfiling() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        backend.setTelemetrySamples([
            makeTelemetrySample(relativeMs: 50),
            makeTelemetrySample(relativeMs: 150),
        ], for: 1)
        backend.setTimelineEvents([makeTimelineEvent(id: 1, relativeMs: 150)], for: 1)
        backend.setCPUProfileHandler { session, start, end, justMyCode, showExternal in
            CpuProfileSnapshot(
                sessionID: session,
                isRecording: false,
                rangeStartMs: start ?? 0,
                rangeEndMs: end ?? 0,
                totalSamples: showExternal ? 4 : (justMyCode ? 2 : 3),
                hotPaths: [],
                callTree: [
                    CpuProfileNode(
                        id: "root",
                        functionName: "Main",
                        isExternalCode: false,
                        children: showExternal ? [
                            CpuProfileNode(id: "ext", functionName: "System.Runtime", isExternalCode: true)
                        ] : []
                    )
                ]
            )
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.toggleTelemetryRecording()
        #expect(backend.telemetryRecordingCalls.last?.0 == 1)
        #expect(backend.telemetryRecordingCalls.last?.1 == false)
        #expect(!controller.isTelemetryRecording)
        controller.toggleTelemetryRecording()
        #expect(backend.telemetryRecordingCalls.last?.1 == true)
        #expect(controller.isTelemetryRecording)

        controller.refreshTelemetry()
        #expect(controller.telemetrySamples.map(\.relativeMs) == [50, 150])

        backend.emit(.telemetrySampled(makeTelemetrySample(relativeMs: 250)))
        backend.emit(.telemetrySampled(makeTelemetrySample(sessionID: 2, relativeMs: 300)))
        await settleMainActor()
        #expect(controller.telemetrySamples.map(\.relativeMs) == [50, 150, 250])

        let timelineCallsBefore = backend.timelineQueryCalls.count
        let telemetryCallsBefore = backend.telemetryQueryCalls.count
        let cpuCallsBefore = backend.cpuProfileCalls.count
        controller.setSelectedTimeRange(100...200)
        #expect(controller.selectedTimeRangeMs == 100...200)
        #expect(controller.timelineEvents.map(\.id) == [1])
        // The graphs keep the whole session (#878); only the rows and details are scoped.
        #expect(controller.telemetrySamples.map(\.relativeMs) == [50, 150, 250])
        #expect(!controller.sessionTimelineEvents.isEmpty)
        #expect(backend.timelineQueryCalls.count == timelineCallsBefore + 1)
        #expect(backend.timelineQueryCalls.last?.rangeStartMs == nil)
        #expect(backend.timelineQueryCalls.last?.rangeEndMs == nil)
        #expect(backend.telemetryQueryCalls.count == telemetryCallsBefore)

        let trackEvents = controller.sessionTimelineEvents
        controller.timelineSearchQuery = "no event has this text"
        #expect(controller.timelineEvents.isEmpty)
        #expect(controller.sessionTimelineEvents == trackEvents)
        controller.timelineSearchQuery = ""
        #expect(backend.cpuProfileCalls.count == cpuCallsBefore + 1)
        #expect(backend.cpuProfileCalls.last?.rangeStartMs == 100)
        #expect(backend.cpuProfileCalls.last?.rangeEndMs == 200)
        #expect(backend.cpuProfileCalls.last?.justMyCode == true)
        #expect(backend.cpuProfileCalls.last?.showExternalCode == false)
        #expect(controller.cpuProfileSnapshot?.totalSamples == 2)

        backend.setCPUProfilingResult { _, enabled in enabled }
        controller.toggleCPUProfiling()
        #expect(controller.isCPUProfilingRecording)
        #expect(backend.cpuProfilingCalls.last?.0 == 1)
        #expect(backend.cpuProfilingCalls.last?.1 == true)
        controller.toggleCPUShowExternalCode()
        #expect(controller.cpuShowExternalCode)
        #expect(backend.cpuProfileCalls.last?.showExternalCode == true)
        #expect(controller.cpuProfileSnapshot?.totalSamples == 4)
        controller.toggleCPUProfiling()
        #expect(!controller.isCPUProfilingRecording)
        #expect(backend.cpuProfilingCalls.last?.1 == false)
    }

    @Test("memory snapshots capture, compare, search and refresh")
    func memoryUsage() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        backend.setMemorySnapshots([makeMemorySnapshot(snapshotID: 1), makeMemorySnapshot(snapshotID: 2)], for: 1)
        backend.setCompareMemoryHandler { session, snapshotID, baselineID, search, hideSystem in
            var rows = [
                MemoryHeapTypeRow(typeName: "Order", count: 10, shallowSizeBytes: 1000, isSystemType: false),
                MemoryHeapTypeRow(typeName: "System.String", count: 5, shallowSizeBytes: 500, isSystemType: true),
            ]
            if hideSystem { rows.removeAll { $0.isSystemType } }
            if let search, !search.isEmpty {
                rows = rows.filter { $0.typeName.localizedCaseInsensitiveContains(search) }
            }
            return MemorySnapshotComparison(
                sessionID: session,
                snapshotID: snapshotID,
                baselineSnapshotID: baselineID,
                rows: rows
            )
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.refreshMemorySnapshots()
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1, 2])

        controller.selectedMemorySnapshotID = 2
        controller.baselineMemorySnapshotID = 1
        controller.compareMemorySnapshots(snapshotID: 2, baselineID: 1)
        #expect(backend.memoryCompareCalls.count == 1)
        #expect(backend.memoryCompareCalls.last?.sessionID == 1)
        #expect(backend.memoryCompareCalls.last?.snapshotID == 2)
        #expect(backend.memoryCompareCalls.last?.baselineSnapshotID == 1)
        #expect(backend.memoryCompareCalls.last?.search == nil)
        #expect(backend.memoryCompareCalls.last?.hideSystemTypes == false)
        #expect(controller.selectedMemorySnapshotID == 2)
        #expect(controller.baselineMemorySnapshotID == 1)
        #expect(controller.memoryComparison?.rows.count == 2)

        controller.memorySearchQuery = "order"
        #expect(backend.memoryCompareCalls.last?.search == "order")
        #expect(controller.memoryComparison?.rows.map(\.typeName) == ["Order"])
        controller.memoryHideSystemTypes = true
        #expect(backend.memoryCompareCalls.last?.hideSystemTypes == true)
        controller.memorySearchQuery = ""
        #expect(controller.memoryComparison?.rows.map(\.typeName) == ["Order"])

        backend.setTakeMemorySnapshotHandler { session in
            MemorySnapshotSummary(
                snapshotID: 3,
                sessionID: session,
                timestampMs: 3,
                relativeMs: 3,
                totalObjects: 200,
                totalHeapBytes: 8192,
                status: "complete"
            )
        }
        controller.takeMemorySnapshot()
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1, 2, 3])
        #expect(controller.selectedMemorySnapshotID == 3)
        // The card drawn as selected has its heap loaded against the previous one (#1115).
        #expect(controller.baselineMemorySnapshotID == 2)
        #expect(controller.memoryComparison?.snapshotID == 3)
        #expect(controller.removedMemorySnapshotID == nil)

        // At the cap Rust names the snapshot it dropped; the list and baseline follow.
        backend.setTakeMemorySnapshotHandler { session in
            MemorySnapshotSummary(snapshotID: 4, sessionID: session, status: "complete", removedSnapshotID: 1)
        }
        controller.takeMemorySnapshot()
        #expect(controller.memorySnapshots.map(\.snapshotID) == [2, 3, 4])
        #expect(controller.baselineMemorySnapshotID == 3)
        #expect(controller.removedMemorySnapshotID == 1)
        #expect(
            DiagnosticFormatting.removedSnapshotNotice(1)
                == "Removed Snapshot #1 to keep 10 snapshots. Snapshots in the comparison are never removed."
        )

        // The next capture that drops nothing clears the notice.
        backend.setTakeMemorySnapshotHandler { session in
            MemorySnapshotSummary(snapshotID: 5, sessionID: session, status: "complete")
        }
        controller.takeMemorySnapshot()
        #expect(controller.removedMemorySnapshotID == nil)
    }

    @Test("A capture banner stays inside a narrow panel when the type table shows (#835)")
    func memoryBannerWithTableStaysInside() async throws {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(paused)
        backend.setMemorySnapshots([makeMemorySnapshot(snapshotID: 1)], for: 1)
        backend.setCompareMemoryHandler { session, snapshotID, baselineID, _, _ in
            MemorySnapshotComparison(sessionID: session, snapshotID: snapshotID, baselineSnapshotID: baselineID,
                rows: [MemoryHeapTypeRow(typeName: "Order", count: 10, shallowSizeBytes: 1000, isSystemType: false)])
        }
        backend.setTakeMemorySnapshotHandler { session in
            MemorySnapshotSummary(snapshotID: 0, sessionID: session, status: "blocked",
                errorMessage: "Heap snapshots need a running app. Continue, then choose Take Snapshot.")
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        controller.refreshMemorySnapshots()
        controller.compareMemorySnapshots(snapshotID: 1, baselineID: nil)
        controller.takeMemorySnapshot()
        controller.activeDiagnosticTab = .memoryUsage
        #expect(controller.memorySnapshotFailure != nil)

        let width: CGFloat = 420
        let elements = AccessibilityAuditHelper.audit(DebugDiagnosticToolsView(controller: controller),
            size: CGSize(width: width, height: 600))
        let banner = try #require(elements.first { $0.identifier == "debug.diagnostics.memory.captureFailure" })
        let take = try #require(elements.first { $0.identifier == "debug.diagnostics.memory.takeSnapshot" })
        let left = take.frame.minX - 10
        // The table used to widen the whole view past the panel, clipping what sits above it.
        let view = try #require(elements.first { $0.identifier == "debug.diagnostics.view" })
        #expect(view.frame.width <= width + 1, "view is \(view.frame.width) pt wide")
        #expect(banner.frame.maxX <= left + width + 1, "banner ends at \(banner.frame.maxX - left)")
    }

    @Test("A recording CPU profile says when its samples appear (#1094)")
    func cpuRecordingCopy() {
        let copy = DiagnosticFormatting.emptyStateCopy(tab: .cpuUsage, state: .nothingCollectedYet)
        #expect(copy.detail == "CPU profiling is recording. Samples appear after you click Stop CPU Profile.")
    }

    @Test("The heap table leaves room for an always-visible scroll bar (#1011, #996)")
    func memoryHeapTableMakesRoomForScroller() {
        let overlay = DebugDiagnosticToolsView.memoryHeapTableWidth(scrollerStyle: .overlay)
        let legacy = DebugDiagnosticToolsView.memoryHeapTableWidth(scrollerStyle: .legacy)
        #expect(overlay == 448)
        #expect(legacy == overlay + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
        #expect(legacy <= 482, "the table must fit the narrow panel")
    }

    @Test("failed memory captures stay out of the history and keep the selection (#834, #835)")
    func memoryCaptureFailures() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(paused)
        let stored = MemorySnapshotSummary(
            snapshotID: 2, sessionID: 1, status: "failed",
            errorMessage: "Timed out after 30s waiting for managed heap snapshot events."
        )
        backend.setMemorySnapshots([makeMemorySnapshot(snapshotID: 1), stored], for: 1)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()

        controller.refreshMemorySnapshots()
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1])
        controller.selectedMemorySnapshotID = 1
        controller.baselineMemorySnapshotID = 1

        let guidance = "Heap snapshots need a running app. Continue, then choose Take Snapshot."
        backend.setTakeMemorySnapshotHandler { session in
            MemorySnapshotSummary(snapshotID: 0, sessionID: session, status: "blocked", errorMessage: guidance)
        }
        controller.takeMemorySnapshot()
        #expect(controller.memorySnapshotFailure?.requiresRunningApp == true)
        #expect(controller.memorySnapshotFailure?.title == "Heap capture requires a running app")
        #expect(controller.statusNotice == "Paused · Heap capture unavailable until the app runs")

        // The guidance goes once the app runs again.
        backend.emit(.sessionUpdated(makeSnapshot(
            stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil
        )))
        await settleMainActor()
        #expect(controller.memorySnapshotFailure == nil)

        backend.setTakeMemorySnapshotHandler { _ in stored }
        controller.takeMemorySnapshot()
        #expect(controller.memorySnapshotFailure?.title == "Snapshot timed out · no snapshot created")
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1])
        #expect(controller.selectedMemorySnapshotID == 1)
        #expect(controller.baselineMemorySnapshotID == 1)

        backend.setTakeMemorySnapshotHandler { session in
            MemorySnapshotSummary(snapshotID: 3, sessionID: session, status: "complete")
        }
        controller.takeMemorySnapshot()
        #expect(controller.memorySnapshotFailure == nil)
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1, 3])
    }

    @Test("web launch state follows its session and Check Again rechecks it (#825)")
    func webLaunchState() async {
        let backend = MockDebugBackend()
        let running = makeSnapshot(stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(running)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        #expect(controller.webLaunch == nil)

        let untrusted = DebugWebLaunchSnapshot(
            sessionId: 1, phase: .untrustedCertificate, url: "https://localhost:7281",
            message: "Trust it.", recoveryCommand: "dotnet dev-certs https --trust"
        )
        backend.emit(.webLaunchUpdated(untrusted))
        await settleMainActor()
        #expect(controller.webLaunch == untrusted)

        var opened = untrusted
        opened.phase = .opened
        opened.recoveryCommand = nil
        backend.setWebLaunch(opened)
        controller.recheckWebLaunchCertificate()
        #expect(backend.webRechecks == [1])
        #expect(controller.webLaunch == opened)
        #expect(!controller.isRecheckingWebCertificate)
    }

    @Test("Web launch status leaves output visible on a short panel and offers a retry (#1013 #1014)")
    func webLaunchOnShortPanel() async throws {
        let backend = MockDebugBackend()
        let running = makeSnapshot(stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(running)
        // The input strip is on screen for a web session too, and also takes room.
        backend.setApplicationInput(ApplicationInputStatus(
            sessionId: 1, state: .available, processGeneration: 1, processId: 1234, message: ""
        ))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        controller.refreshApplicationInput()
        let failed = DebugWebLaunchSnapshot(
            sessionId: 1, phase: .failed, url: "https://localhost:7281",
            message: "Timed out checking for the ASP.NET Core HTTPS development certificate. Retry the check.", recoveryCommand: nil
        )
        backend.emit(.webLaunchUpdated(failed))
        backend.emit(.consoleAppended(DebugConsoleEntry(
            sessionId: 1, seq: 1, timestampMs: 1000, category: .stdout, message: "Now listening",
            variablesReference: 0, hasChildren: false, typeName: nil)))
        await settleMainActor()

        #expect(DebugWebLaunchView.offersCheckAgain(failed))
        var ended = failed
        ended.message = "The debug session ended before the HTTPS development certificate check finished."
        #expect(!DebugWebLaunchView.offersCheckAgain(ended))

        let elements = AccessibilityAuditHelper.audit(DebugConsoleImmediateView(controller: controller),
            // The default 201 pt panel less its tab header.
            size: CGSize(width: 700, height: 170))
        let stream = try #require(elements.first { $0.identifier == "debug.console.stream" })
        #expect(elements.contains { $0.identifier == "debug.console.applicationInput.field" })
        #expect(stream.frame.height >= 22, "output is \(stream.frame.height) pt tall")
        #expect(elements.contains { $0.identifier == "debug.console.webLaunch.checkAgain" })
        #expect(elements.contains { $0.identifier == "debug.console.webLaunch.disclosure" })
    }

    @Test("application input goes to the viewed process only and is dropped on exit (#542)")
    func applicationInput() async {
        let backend = MockDebugBackend()
        let running = makeSnapshot(stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(running)
        backend.setApplicationInput(ApplicationInputStatus(
            sessionId: 1, state: .available, processGeneration: 3, processId: 1234, message: ""
        ))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(running))
        await settleMainActor()

        #expect(controller.statusNotice?.hasSuffix("Running · Application Input available") == true)
        controller.applicationInputDraft = "Zoë"
        controller.sendApplicationInput()
        controller.sendApplicationInput()
        #expect(backend.sentInput == ["1:3:Zoë", "1:3:"])
        #expect(controller.applicationInputDraft.isEmpty)

        controller.applicationInputDraft = "unsent"
        backend.setApplicationInput(ApplicationInputStatus(
            sessionId: 1, state: .exited, processGeneration: 3, processId: 1234, message: "The process exited."
        ))
        controller.refreshApplicationInput()
        #expect(controller.applicationInputDraft.isEmpty)
        #expect(!controller.canSendApplicationInput)
        controller.sendApplicationInput()
        #expect(backend.sentInput.count == 2)
    }

    @Test("opening a CPU frame navigates or explains beside the row (#833)")
    func cpuFrameNavigation() async {
        let backend = MockDebugBackend()
        let running = makeSnapshot(stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(running)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        var opened: [String] = []
        controller.onOpenLocation = { file, line, column in opened.append("\(file):\(line):\(column ?? 0)") }
        let node = CpuProfileNode(id: "a", functionName: "App.Run")

        controller.openCPUFrame(node, rowID: "tree-a")
        #expect(controller.cpuFrameNotice == CpuFrameNotice(rowID: "tree-a", message: "This frame is external code."))
        #expect(opened.isEmpty)

        backend.setCPUFrameResolution(CpuFrameSourceResolution(
            sessionId: 1, resolved: true,
            location: CpuFrameSourceLocation(
                filePath: "/work/App.cs", line: 7, column: 5, moduleMvid: "m", isAsyncStateMachine: false
            ),
            unavailableReason: nil, message: ""
        ))
        controller.openCPUFrame(node, rowID: "tree-a")
        #expect(opened == ["/work/App.cs:7:5"])
        #expect(controller.cpuFrameNotice == nil)
    }

    @Test("Hot Reload applies while paused, says so at that stop and turns off after a partial update (#836, #837)")
    func hotReloadWhilePausedAndPartial() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1)
        let running = makeSnapshot(stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(paused)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        controller.hotReloadOnFileSave = true
        #expect(controller.canApplyHotReload)
        #expect(controller.hotReloadBlockedReason == nil)
        #expect(!controller.showsAppliedWhilePausedNotice)

        backend.queueHotReloadResult(makeHotReloadResult(sessionID: 1, applied: true))
        controller.handleDocumentSaved(filePath: "/work/OrderService.cs", text: "class C {}")
        #expect(controller.activeSession?.stage == .paused)
        #expect(controller.showsAppliedWhilePausedNotice)
        #expect(controller.statusNotice == "Paused · Code changes applied · Next call runs the new code")

        controller.dismissAppliedWhilePausedNotice()
        #expect(!controller.showsAppliedWhilePausedNotice)
        #expect(controller.appliedWhilePausedAtCurrentStop)

        // A later update that cannot be applied takes the success wording back.
        backend.queueHotReloadResult(makeHotReloadResult(sessionID: 1, applied: true))
        controller.applyCodeChanges(updatedFiles: [])
        #expect(controller.showsAppliedWhilePausedNotice)
        var refused = makeHotReloadResult(sessionID: 1, applied: false)
        backend.queueHotReloadResult(refused)
        controller.applyCodeChanges(updatedFiles: [])
        #expect(!controller.appliedWhilePausedAtCurrentStop)
        controller.continueEditingAfterRudeEdit()

        backend.queueHotReloadResult(makeHotReloadResult(sessionID: 1, applied: true))
        controller.applyCodeChanges(updatedFiles: [])
        backend.setSession(running)
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        #expect(!controller.showsAppliedWhilePausedNotice)
        #expect(controller.canApplyHotReload)

        var partial = makeHotReloadResult(sessionID: 1, applied: false)
        partial.outcome = .partiallyApplied
        backend.queueHotReloadResult(partial)
        controller.applyCodeChanges(updatedFiles: [])
        #expect(controller.isHotReloadOff)
        #expect(controller.statusNotice?.hasPrefix("Hot Reload disabled for PID") == true)
        #expect(!controller.canApplyHotReload)
        #expect(controller.pendingRudeEditResult?.outcome == .partiallyApplied)

        controller.continueEditingAfterRudeEdit()
        let calls = backend.hotReloadCalls.count
        controller.handleDocumentSaved(filePath: "/work/OrderService.cs", text: "class C { }")
        #expect(backend.hotReloadCalls.count == calls)
    }

    @Test("types are marked New only against a baseline (#1033)")
    func newTypeNeedsABaseline() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.setMemorySnapshots([
            makeMemorySnapshot(snapshotID: 1, relativeMs: 100),
            makeMemorySnapshot(snapshotID: 2, relativeMs: 150),
        ], for: 1)
        backend.setCompareMemoryHandler { session, snapshotID, baselineID, _, _ in
            MemorySnapshotComparison(
                sessionID: session,
                snapshotID: snapshotID,
                baselineSnapshotID: baselineID,
                rows: [MemoryHeapTypeRow(typeName: "Order", count: 1, shallowSizeBytes: 100, isNewType: true)]
            )
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.refreshMemorySnapshots()
        controller.compareMemorySnapshots(snapshotID: 1, baselineID: nil)
        #expect(controller.memoryComparison?.rows.map(\.isNewType) == [false])
        controller.compareMemorySnapshots(snapshotID: 2, baselineID: 1)
        #expect(controller.memoryComparison?.rows.map(\.isNewType) == [true])
    }

    @Test("applying code changes while paused does not move the editor back to the stop (#836)")
    func hotReloadWhilePausedKeepsEditorPlace() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1)
        let refreshed = makeSnapshot(stage: .paused, stopGeneration: 2)
        backend.setSession(paused)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        var opened = 0
        controller.onOpenLocation = { _, _, _ in opened += 1 }
        backend.emit(.sessionUpdated(paused))
        for _ in 0..<500 where opened == 0 { try? await Task.sleep(for: .milliseconds(10)) }
        let openedAtStop = opened
        // Like the runtime: the renumbered stop is announced before the call returns.
        backend.setHotReloadHandler { sessionID, _ in
            backend.emit(.sessionUpdated(refreshed))
            return makeHotReloadResult(sessionID: sessionID)
        }

        controller.applyCodeChanges(updatedFiles: [])
        for _ in 0..<500 where !controller.showsAppliedWhilePausedNotice { try? await Task.sleep(for: .milliseconds(10)) }

        #expect(controller.activeSession?.stopGeneration == 2)
        #expect(controller.showsAppliedWhilePausedNotice)
        #expect(opened == openedAtStop)
    }

    @Test("memory baseline leaving the interval clears and recomputes; both filtered clears comparison")
    func memoryIntervalBaselineRecompute() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.setMemorySnapshots([
            makeMemorySnapshot(snapshotID: 1, relativeMs: 100),
            makeMemorySnapshot(snapshotID: 2, relativeMs: 150),
        ], for: 1)
        backend.setCompareMemoryHandler { session, snapshotID, baselineID, _, _ in
            MemorySnapshotComparison(
                sessionID: session,
                snapshotID: snapshotID,
                baselineSnapshotID: baselineID,
                rows: [
                    MemoryHeapTypeRow(
                        typeName: baselineID == nil ? "Order" : "Order+Baseline",
                        count: 1,
                        shallowSizeBytes: 100
                    )
                ]
            )
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()

        controller.setSelectedTimeRange(100...200)
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1, 2])
        controller.compareMemorySnapshots(snapshotID: 2, baselineID: 1)
        #expect(controller.selectedMemorySnapshotID == 2)
        #expect(controller.baselineMemorySnapshotID == 1)
        #expect(controller.memoryComparison?.baselineSnapshotID == 1)

        let callsBeforeRecompute = backend.memoryCompareCalls.count
        controller.setSelectedTimeRange(120...200)
        #expect(controller.memorySnapshots.map(\.snapshotID) == [2])
        #expect(controller.selectedMemorySnapshotID == 2)
        #expect(controller.baselineMemorySnapshotID == nil)
        #expect(controller.memoryComparison?.baselineSnapshotID == nil)
        #expect(controller.memoryComparison?.rows.map(\.typeName) == ["Order"])
        #expect(backend.memoryCompareCalls.count == callsBeforeRecompute + 1)
        #expect(backend.memoryCompareCalls.last?.baselineSnapshotID == nil)

        let callsAfterRecompute = backend.memoryCompareCalls.count
        controller.setSelectedTimeRange(300...400)
        #expect(controller.memorySnapshots.isEmpty)
        #expect(controller.selectedMemorySnapshotID == nil)
        #expect(controller.baselineMemorySnapshotID == nil)
        #expect(controller.memoryComparison == nil)
        #expect(backend.memoryCompareCalls.count == callsAfterRecompute)
        #expect(controller.memoryEmptyState == .nothingInInterval)
    }

    @Test("late memory comparison after interval change is dropped")
    func lateMemoryComparisonDropped() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.setMemorySnapshots([
            makeMemorySnapshot(snapshotID: 1, relativeMs: 100),
            makeMemorySnapshot(snapshotID: 2, relativeMs: 150),
        ], for: 1)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()
        controller.setSelectedTimeRange(100...200)

        var mutatedRange = false
        backend.setCompareMemoryHandler { session, snapshotID, baselineID, _, _ in
            if !mutatedRange, snapshotID == 2, baselineID == 1 {
                mutatedRange = true
                MainActor.assumeIsolated {
                    controller.setSelectedTimeRange(120...200)
                }
            }
            return MemorySnapshotComparison(
                sessionID: session,
                snapshotID: snapshotID,
                baselineSnapshotID: baselineID,
                rows: [
                    MemoryHeapTypeRow(
                        typeName: baselineID == nil ? "WithoutBaseline" : "WithBaseline",
                        count: 1,
                        shallowSizeBytes: 100
                    )
                ]
            )
        }

        controller.compareMemorySnapshots(snapshotID: 2, baselineID: 1)
        #expect(mutatedRange)
        #expect(controller.memorySnapshots.map(\.snapshotID) == [2])
        #expect(controller.baselineMemorySnapshotID == nil)
        #expect(controller.memoryComparison?.baselineSnapshotID == nil)
        #expect(controller.memoryComparison?.rows.map(\.typeName) == ["WithoutBaseline"])
        #expect(backend.memoryCompareCalls.last?.baselineSnapshotID == nil)
    }

    @Test("memory capture outside the interval stays in the full list and notifies")
    func memoryCaptureOutsideInterval() async {
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.setMemorySnapshots([makeMemorySnapshot(snapshotID: 1, relativeMs: 150)], for: 1)
        backend.setTakeMemorySnapshotHandler { session in
            MemorySnapshotSummary(
                snapshotID: 2,
                sessionID: session,
                timestampMs: 300,
                relativeMs: 300,
                totalObjects: 200,
                totalHeapBytes: 8192,
                status: "complete"
            )
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()
        controller.setSelectedTimeRange(100...200)
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1])
        #expect(controller.allMemorySnapshots.map(\.snapshotID) == [1])

        controller.takeMemorySnapshot()
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1])
        #expect(controller.allMemorySnapshots.map(\.snapshotID) == [1, 2])
        #expect(controller.memorySnapshotNotice?.contains("Snapshot #2") == true)
        #expect(controller.memorySnapshotNotice?.contains("outside") == true)

        backend.setMemorySnapshots([
            makeMemorySnapshot(snapshotID: 1, relativeMs: 150),
            makeMemorySnapshot(snapshotID: 2, relativeMs: 300),
        ], for: 1)
        controller.setSelectedTimeRange(nil)
        #expect(controller.memorySnapshots.map(\.snapshotID) == [1, 2])
        #expect(controller.memorySnapshotNotice == nil)
    }

    @Test("Diagnostic Tools derive all three empty states for Events, CPU and Memory")
    func diagnosticEmptyStates() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        #expect(controller.diagnosticEventsEmptyState == .notCollecting)
        #expect(controller.memoryEmptyState == .notCollecting)
        #expect(controller.cpuEmptyState == .notCollecting)

        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1)
        backend.setSession(snapshot)
        backend.emit(.sessionUpdated(snapshot))
        await settleMainActor()
        controller.refreshTimeline()
        controller.refreshMemorySnapshots()
        #expect(controller.diagnosticEventsEmptyState == .nothingCollectedYet)
        #expect(controller.memoryEmptyState == .nothingCollectedYet)
        #expect(controller.cpuEmptyState == .notCollecting)

        controller.toggleCPUProfiling()
        #expect(controller.cpuEmptyState == .nothingCollectedYet)

        backend.setTimelineEvents([makeTimelineEvent(id: 1, relativeMs: 5_000)], for: 1)
        backend.setMemorySnapshots([makeMemorySnapshot(snapshotID: 1, relativeMs: 5_000)], for: 1)
        controller.refreshTimeline()
        controller.refreshMemorySnapshots()
        controller.setSelectedTimeRange(100...200)
        #expect(controller.timelineEvents.isEmpty)
        #expect(controller.memorySnapshots.isEmpty)
        #expect(controller.diagnosticEventsEmptyState == .nothingInInterval)
        #expect(controller.memoryEmptyState == .nothingInInterval)
        backend.setCPUProfileHandler { sessionID, start, end, _, _ in
            CpuProfileSnapshot(sessionID: sessionID, rangeStartMs: start ?? 0, rangeEndMs: end ?? 0, sessionSampleCount: 12)
        }
        controller.refreshCPUProfile()
        #expect(controller.cpuEmptyState == .nothingInInterval)
    }

    @Test("Hot Reload save handling, rude edit prompts and rebuild-and-restart")
    func hotReloadFlow() async {
        let backend = MockDebugBackend()
        let running = makeSnapshot(sessionID: 1, stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(running)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        let filePath = "/work/OrderService.cs"

        // Disabled on file save by default.
        controller.handleDocumentSaved(filePath: filePath, text: "class C {}")
        #expect(backend.hotReloadCalls.isEmpty)

        controller.hotReloadOnFileSave = true
        backend.queueHotReloadResult(makeHotReloadResult(sessionID: 1, applied: true))
        controller.handleDocumentSaved(filePath: filePath, text: "class C { }")
        #expect(backend.hotReloadCalls.count == 1)
        #expect(backend.hotReloadCalls[0].sessionID == 1)
        #expect(backend.hotReloadCalls[0].updatedFiles.count == 1)
        #expect(backend.hotReloadCalls[0].updatedFiles[0].key == URL(fileURLWithPath: filePath).standardizedFileURL.path)
        #expect(backend.hotReloadCalls[0].updatedFiles[0].value == "class C { }")
        #expect(controller.lastHotReloadResult?.applied == true)
        #expect(controller.pendingRudeEditResult == nil)

        // Not live (exited) or background sessions never auto-apply on save.
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .exited, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil)))
        await settleMainActor()
        controller.handleDocumentSaved(filePath: filePath, text: "class C {}")
        #expect(backend.hotReloadCalls.count == 1)

        let live = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 3)
        backend.setSession(live)
        backend.emit(.sessionUpdated(live))
        await settleMainActor()

        let rudeEdit = HotReloadRudeEdit(code: "ENC0001", message: "Changing method signature requires restart.", filePath: filePath, line: 25)
        let rudeResult = makeHotReloadResult(
            sessionID: 1,
            applied: false,
            appliedFileCount: 0,
            summary: "Rude edit detected.",
            rudeEdits: [rudeEdit],
            requiresRebuildAndRestart: true
        )
        backend.queueHotReloadResult(rudeResult)
        controller.handleDocumentSaved(filePath: filePath, text: "public void Renamed() {}")
        #expect(controller.lastHotReloadResult == rudeResult)
        #expect(controller.pendingRudeEditResult == rudeResult)

        controller.continueEditingAfterRudeEdit()
        #expect(controller.pendingRudeEditResult == nil)
        #expect(controller.lastHotReloadResult == rudeResult)

        // Rebuild-and-restart clears the prompt and invokes the build hook before restarting.
        let rudeResult2 = makeHotReloadResult(sessionID: 1, applied: false, rudeEdits: [rudeEdit], requiresRebuildAndRestart: true)
        backend.queueHotReloadResult(rudeResult2)
        controller.handleDocumentSaved(filePath: filePath, text: "public void RenamedAgain() {}")
        #expect(controller.pendingRudeEditResult == rudeResult2)
        var hookCalled = false
        var completion: (@MainActor (Bool, String?) -> Void)?
        controller.onRequestBuildForLaunch = { _, _, _, done in
            hookCalled = true
            completion = done
        }
        controller.defaultLaunchRequest = DebugLaunchRequest(
            projectPath: "/work/Harbor.Api.csproj",
            targetPath: "/work/Harbor.Api.csproj",
            programPath: "/work/bin/Harbor.Api",
            workingDir: "/work"
        )
        backend.setRestartResult(DebugStartResult(started: true, sessionID: 9, message: "Restarted."))
        backend.setSession(makeSnapshot(sessionID: 9, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil))
        controller.rebuildAndRestartAfterRudeEdit()
        #expect(controller.pendingRudeEditResult == nil)
        #expect(hookCalled)
        completion?(true, nil)
        #expect(backend.restartCalls == [1])
        #expect(controller.activeSessionID == 9)

        // Explicit applyCodeChanges and background hotReloadUpdated events.
        backend.setHotReloadHandler { session, files in
            makeHotReloadResult(sessionID: session, applied: true, appliedFileCount: UInt32(files.count))
        }
        controller.applyCodeChanges(updatedFiles: [DebugEnvVar(key: filePath, value: "text")])
        #expect(controller.lastHotReloadResult?.applied == true)

        let backgroundResult = makeHotReloadResult(sessionID: 2, applied: false, summary: "Background rude edit", requiresRebuildAndRestart: true)
        backend.emit(.hotReloadUpdated(backgroundResult))
        await settleMainActor()
        #expect(controller.lastHotReloadResult?.sessionId == 9)
        #expect(controller.pendingRudeEditResult == nil)
    }

    @Test("historical snapshots switch views read-only, navigate and return to live")
    func historicalNavigation() async {
        let backend = MockDebugBackend()
        let livePaused = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 3, activeFrameID: 300, currentLine: 30)
        backend.setSession(livePaused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([
            makeFrame(stopGeneration: 3, threadID: 10, frameID: 300, methodSignature: "Live.Frame()", sourceLine: 30)
        ], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(
            sessionID: 1,
            stopGeneration: 3,
            frameID: 300,
            locals: [DebugVariableNode(id: "live-local", name: "liveVar", value: "live")],
            autos: []
        ))
        let historical = makeHistoricalSnapshot(
            snapshotID: 7,
            sessionID: 1,
            stopGeneration: 2,
            frames: [makeFrame(stopGeneration: 2, threadID: 10, frameID: 200, methodSignature: "History.Frame()", sourceLine: 20)],
            locals: [DebugVariableNode(id: "hist-local", name: "oldVar", value: "old")],
            autos: [DebugVariableNode(id: "hist-auto", name: "oldTotal", value: "42")]
        )
        backend.setHistoricalSnapshots([historical], for: 1)
        backend.setHistoricalNavigationState(HistoricalNavigationState(
            activeSnapshotIndex: nil,
            totalSnapshots: 1,
            evictedCount: 2,
            liveReverseExecutionSupported: false,
            liveReverseExplanation: "Read-only"
        ), for: 1)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(livePaused))
        await settleMainActor()
        #expect(controller.locals.map(\.name) == ["liveVar"])
        let runtimeCallsBefore = (
            backend.getThreadsCalls.count,
            backend.getCallStackCalls.count,
            backend.getVariablesCalls.count
        )

        backend.setStepBackwardHandler { _ in historical }
        backend.setHistoricalNavigationState(HistoricalNavigationState(
            activeSnapshotIndex: 0,
            totalSnapshots: 1,
            evictedCount: 2,
            liveReverseExecutionSupported: false,
            liveReverseExplanation: "Read-only"
        ), for: 1)
        controller.stepBackward()
        #expect(controller.isHistoricalMode)
        #expect(controller.activeHistoricalSnapshot == historical)
        #expect(controller.historicalNavigationState?.activeSnapshotIndex == 0)
        #expect(controller.callStack.map(\.frameID) == [200])
        #expect(controller.locals.map(\.name) == ["oldVar"])
        #expect(controller.autos.map(\.name) == ["oldTotal"])
        #expect(controller.toolbarDisplayState == .historical)
        #expect(backend.getThreadsCalls.count == runtimeCallsBefore.0)
        #expect(backend.getCallStackCalls.count == runtimeCallsBefore.1)
        #expect(backend.getVariablesCalls.count == runtimeCallsBefore.2)

        // Historical mode blocks runtime evaluation commands.
        controller.expandVariable(reference: 200, ancestors: [])
        controller.requestHoverDataTip(expression: "oldVar", filePath: "/work/OrderService.cs", line: 20)
        #expect(backend.expandCalls.isEmpty)
        #expect(backend.hoverCalls.isEmpty)
        #expect(controller.activeHoverDataTip == nil)

        controller.activateHistoricalSnapshot(snapshotID: 7)
        #expect(backend.selectHistoricalSnapshotCalls.last?.1 == 7)
        #expect(controller.activeHistoricalSnapshot?.snapshotID == 7)

        // Stepping forward to a snapshot updates history; stepping past the newest returns to live.
        let historical2 = makeHistoricalSnapshot(snapshotID: 8, sessionID: 1, stopGeneration: 3, frames: [makeFrame(frameID: 300)], locals: [], autos: [])
        backend.setStepForwardHandler { _ in historical2 }
        controller.stepForward()
        #expect(controller.activeHistoricalSnapshot?.snapshotID == 8)

        backend.setStepForwardHandler { _ in nil }
        backend.setReturnToLiveState(HistoricalNavigationState(activeSnapshotIndex: nil, totalSnapshots: 2))
        backend.setHistoricalNavigationState(HistoricalNavigationState(activeSnapshotIndex: nil, totalSnapshots: 2), for: 1)
        controller.stepForward()
        #expect(!controller.isHistoricalMode)
        #expect(controller.activeHistoricalSnapshot == nil)
        #expect(controller.callStack.map(\.frameID) == [300])
        #expect(controller.locals.map(\.name) == ["liveVar"])
        #expect(controller.historicalNavigationState?.activeSnapshotIndex == nil)
        #expect(controller.toolbarDisplayState == .paused)

        // returnToLiveDebugging explicitly exits historical mode.
        backend.setStepBackwardHandler { _ in historical }
        controller.stepBackward()
        #expect(controller.isHistoricalMode)
        controller.returnToLiveDebugging()
        #expect(backend.returnToLiveCalls.last == 1)
        #expect(!controller.isHistoricalMode)
        #expect(controller.locals.map(\.name) == ["liveVar"])

        // Historical budget changes clamp to the preference range and reach the backend.
        #expect(controller.historicalSnapshotLimit == 64)
        #expect(controller.setHistoricalSnapshotLimit(128))
        #expect(backend.setHistoricalBudgetCalls.last == 128)
        #expect(!controller.setHistoricalSnapshotLimit(7))
        #expect(!controller.setHistoricalSnapshotLimit(257))
        #expect(controller.historicalSnapshotLimit == 128)
    }

    @Test("continue from historical mode returns to live before resuming")
    func executionFromHistoricalReturnsToLive() async {
        let backend = MockDebugBackend()
        let livePaused = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 3, activeFrameID: 300)
        backend.setSession(livePaused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 3, frameID: 300)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 3, frameID: 300))
        let historical = makeHistoricalSnapshot(snapshotID: 7, sessionID: 1, stopGeneration: 2)
        backend.setHistoricalSnapshots([historical], for: 1)
        backend.setStepBackwardHandler { _ in historical }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(livePaused))
        await settleMainActor()
        controller.stepBackward()
        #expect(controller.isHistoricalMode)
        let returnCallsBefore = backend.returnToLiveCalls.count
        controller.continueExecution()
        #expect(backend.returnToLiveCalls.count == returnCallsBefore + 1)
        #expect(!controller.isHistoricalMode)
        #expect(backend.continueCalls == [1])

        backend.emit(.sessionUpdated(livePaused))
        await settleMainActor()
        controller.stepBackward()
        #expect(controller.isHistoricalMode)
        controller.stepOver()
        #expect(backend.stepOverCalls == [1])
        #expect(backend.returnToLiveCalls.count == returnCallsBefore + 2)
    }

    @Test("AI context preview is bounded, opt-in for Locals and Watch, and staleness-safe")
    func aiDebuggingContext() async throws {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100, currentFile: "/work/OrderService.cs", currentLine: 25)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([
            makeFrame(stopGeneration: 2, threadID: 10, frameID: 100, methodSignature: "OrderService.CreateAsync(Order order)", sourceFile: "/work/OrderService.cs", sourceLine: 25, sourceColumn: 9),
            makeFrame(stopGeneration: 2, threadID: 10, frameID: 101, methodSignature: "OrdersController.Post()", sourceLine: 12, sourceColumn: 3),
        ], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(
            sessionID: 1,
            stopGeneration: 2,
            frameID: 100,
            locals: [
                DebugVariableNode(id: "local:order", name: "order", value: "Order #1", typeName: "Order"),
                DebugVariableNode(id: "local:db", name: "db", value: "HarborDbContext", typeName: "HarborDbContext"),
            ],
            autos: [DebugVariableNode(id: "auto:total", name: "total", value: "149.90", typeName: "decimal")]
        ))
        backend.setWatches([makeWatch(id: "watch-1", expression: "order.Total", value: "149.90")])
        backend.setExceptionHelper(makeExceptionHelper(sessionID: 1, stopGeneration: 2))
        let controller = DebugController()

        #expect(controller.aiProviderStatus == .notConfigured)
        #expect(controller.aiProviderStatusReason == "AI debugging assistance is not available yet.")
        #expect(controller.activeAIContextPreview == nil)
        #expect(controller.handedOffAgentContext == nil)

        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        backend.emit(.exceptionPaused(makeExceptionHelper(sessionID: 1, stopGeneration: 2)))
        await settleMainActor()

        // Create a real source file so the preview includes a bounded snippet.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mink-debug-ai-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let sourceURL = tempDir.appendingPathComponent("OrderService.cs")
        let sourceText = (1...40).map { "line \($0): var value\($0) = \($0);" }.joined(separator: "\n")
        try sourceText.write(to: sourceURL, atomically: true, encoding: .utf8)

        let snapshotWithFile = makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100, currentFile: sourceURL.path, currentLine: 25)
        backend.emit(.sessionUpdated(snapshotWithFile))
        await settleMainActor()
        let patchedHelper = makeExceptionHelper(
            sessionID: 1,
            stopGeneration: 2,
            sourceFile: sourceURL.path,
            sourceLine: 25
        )
        backend.setExceptionHelper(patchedHelper)
        backend.emit(.exceptionPaused(patchedHelper))
        await settleMainActor()
        // Rebuild inspection with the new source file path.
        backend.setCallStack([
            makeFrame(stopGeneration: 2, threadID: 10, frameID: 100, methodSignature: "OrderService.CreateAsync(Order order)", sourceFile: sourceURL.path, sourceLine: 25, sourceColumn: 9),
            makeFrame(stopGeneration: 2, threadID: 10, frameID: 101, methodSignature: "OrdersController.Post()", sourceFile: sourceURL.path, sourceLine: 12, sourceColumn: 3)
        ], forThread: 10)
        backend.emit(.sessionUpdated(makeSnapshot(stage: .paused, stopGeneration: 2, activeFrameID: 100, currentFile: sourceURL.path, currentLine: 25)))
        await settleMainActor()
        let helper = patchedHelper

        let backendCallsBefore = (
            backend.getThreadsCalls.count,
            backend.getCallStackCalls.count,
            backend.getVariablesCalls.count,
            backend.quickWatchCalls.count,
            backend.hoverCalls.count
        )
        controller.prepareAIContextFromException()
        let preview = try #require(controller.activeAIContextPreview)
        #expect(!controller.isAIContextPreviewStale)
        #expect(preview.title.contains("NullReferenceException") || preview.summary.contains("System.NullReferenceException"))
        #expect(preview.summary.contains(helper.message))
        #expect(preview.summary.contains("System.InvalidOperationException"))
        #expect(preview.summary.contains("OrderService.CreateAsync(Order order)"))
        #expect(preview.summary.contains("line 25"))
        #expect(preview.includedSources.contains(.exception))
        #expect(preview.includedSources.contains(.activeFrame))
        #expect(preview.includedSources.contains(.callStack))
        #expect(preview.includedSources.contains(.sourceCode))
        #expect(!preview.includedSources.contains(.locals))
        #expect(preview.estimatedTokens != nil)
        #expect(controller.aiContextItems.contains(where: { $0.source == .locals && !$0.isEnabled && $0.title.contains("order") }))
        #expect(controller.aiContextItems.contains(where: { $0.title.contains("Watch") && !$0.isEnabled }))
        // Preparing a context never evaluates expressions or changes execution.
        #expect(backend.getThreadsCalls.count == backendCallsBefore.0)
        #expect(backend.getCallStackCalls.count == backendCallsBefore.1)
        #expect(backend.getVariablesCalls.count == backendCallsBefore.2)
        #expect(backend.quickWatchCalls.count == backendCallsBefore.3)
        #expect(backend.hoverCalls.count == backendCallsBefore.4)
        #expect(controller.activeSession?.stage == .paused)

        // Optional items are opt-in and update the preview when toggled.
        let localID = try #require(controller.aiContextItems.first(where: { $0.title.contains("order") })?.id)
        controller.toggleAIContextOptionalItem(id: localID)
        #expect(controller.aiContextItems.first(where: { $0.id == localID })?.isEnabled == true)
        #expect(controller.activeAIContextPreview?.includedSources.contains(.locals) == true)
        #expect(controller.activeAIContextPreview?.summary.contains("order") == true)

        // Sending fails while unconfigured and does not invoke handoff.
        var handedOff: [DebugAIContextPreview] = []
        controller.onRequestAgentHandoff = { handedOff.append($0) }
        #expect(!controller.sendReviewedAIContextToAgent())
        #expect(handedOff.isEmpty)
        #expect(controller.aiContextErrorMessage == "AI debugging assistance is not available yet.")

        controller.configureAIProvider(.available)
        #expect(controller.aiProviderStatus == .available)
        let previewID = controller.activeAIContextPreview?.id
        // Missing handoff callback fails without closing the preview (#852).
        controller.onRequestAgentHandoff = nil
        #expect(!controller.sendReviewedAIContextToAgent())
        #expect(controller.activeAIContextPreview != nil)
        #expect(controller.aiContextErrorMessage == "Agent handoff is unavailable.")
        controller.onRequestAgentHandoff = { handedOff.append($0) }
        #expect(controller.sendReviewedAIContextToAgent())
        #expect(handedOff.count == 1)
        #expect(handedOff[0].id == previewID)
        #expect(controller.activeAIContextPreview == nil)
        #expect(controller.handedOffAgentContext?.id == handedOff[0].id)
        #expect(controller.aiContextErrorMessage == nil)

        // Frame-specific preview honors an explicit frame and can be dismissed.
        controller.prepareAIContextForFrame(makeFrame(stopGeneration: 2, threadID: 10, frameID: 101, methodSignature: "OrdersController.Post()", sourceFile: sourceURL.path, sourceLine: 12))
        #expect(controller.activeAIContextPreview?.summary.contains("OrdersController.Post()") == true)
        controller.dismissAIContextPreview()
        #expect(controller.activeAIContextPreview == nil)
        #expect(controller.aiContextItems.isEmpty)
        #expect(!controller.isAIContextPreviewStale)
        #expect(controller.handedOffAgentContext?.id == handedOff[0].id)
        controller.dismissHandedOffAgentContext()
        #expect(controller.handedOffAgentContext == nil)

        // Any context change marks the preview stale so it can never be sent.
        controller.prepareAIContextForFrame()
        #expect(!controller.isAIContextPreviewStale)
        backend.emit(.sessionUpdated(makeSnapshot(stage: .paused, stopGeneration: 3, activeFrameID: 100)))
        await settleMainActor()
        #expect(controller.isAIContextPreviewStale)
        let sentBefore = handedOff.count
        #expect(!controller.sendReviewedAIContextToAgent())
        #expect(handedOff.count == sentBefore)

        controller.prepareAIContextForFrame()
        #expect(!controller.isAIContextPreviewStale)
        controller.selectFrame(101, navigateToSource: false)
        #expect(controller.isAIContextPreviewStale)

        // Provider statuses can be configured and gate sending.
        controller.configureAIProvider(.disabled)
        #expect(controller.aiProviderStatus == .disabled)
        controller.configureAIProvider(.offline)
        #expect(controller.aiProviderStatus == .offline)
        controller.configureAIProvider(.unavailable)
        #expect(controller.aiProviderStatus == .unavailable)
    }

    @Test("tool window tab selection defaults to Locals and switches deterministically")
    func toolWindowTabSelection() {
        let controller = DebugController()
        #expect(controller.activeToolWindowTab == .locals)
        controller.selectToolWindowTab(.diagnosticTools)
        #expect(controller.activeToolWindowTab == .diagnosticTools)
        controller.selectToolWindowTab(.breakpoints)
        #expect(controller.activeToolWindowTab == .breakpoints)
        #expect(DebugToolWindowTab.allCases.contains(.exceptionSettings))
        #expect(DebugController.DiagnosticToolsTab.allCases.map(\.rawValue) == ["events", "cpuUsage", "memoryUsage"])
    }

    @Test("WorkbenchViewModel attaches and detaches the debug backend and wires location navigation")
    func workbenchHookup() async throws {
        let viewModel = SampleHarborWorkspace.makeViewModel(for: .debug)
        let backend = MockDebugBackend()
        let snapshot = makeSnapshot(stage: .paused, stopGeneration: 1, activeFrameID: 100)
        backend.setSession(snapshot)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))

        // Give OrderService.cs a real file URL so navigation resolves through the existing open document path.
        let url = URL(fileURLWithPath: "/work/Harbor.Api/OrderService.cs")
        var document = try #require(viewModel.documents["OrderService.cs"])
        document.fileURL = url
        viewModel.configureWorkspace(
            solutionTree: viewModel.solutionTree,
            fileTree: viewModel.fileTree,
            documents: Dictionary(uniqueKeysWithValues: viewModel.documents.map { ($0.key, $0.key == "OrderService.cs" ? document : $0.value) })
        )
        viewModel.activateDocument("Program.cs")

        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([
            makeFrame(stopGeneration: 1, frameID: 100, sourceFile: url.path, sourceLine: 25, sourceColumn: 9)
        ], forThread: 10)
        viewModel.attachDebugBackend(backend, workspaceRoot: "/work")
        #expect(backend.subscriberCount == 1)
        backend.emit(.sessionUpdated(makeSnapshot(stage: .paused, stopGeneration: 1, activeFrameID: 100, currentFile: url.path, currentLine: 25)))
        await settleMainActor()
        #expect(viewModel.debugController.activeSessionID == 1)

        viewModel.debugController.selectFrame(100, navigateToSource: true)
        await settleMainActor()
        #expect(viewModel.activeDocumentId == "OrderService.cs")

        viewModel.detachDebugBackend()
        #expect(backend.subscriberCount == 0)
        #expect(viewModel.debugController.activeSessionID == nil)
        #expect(backend.unsubscribeCalls == 1)
    }
}

@Suite("Debug controller restoration and bounded AI context")
@MainActor
struct DebugControllerRestorationTests {
    @Test("selecting a session restores its historical snapshot without live evaluation")
    func selectRestoresHistoricalSnapshot() async {
        let backend = MockDebugBackend()
        let liveA = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1, activeFrameID: 100)
        let liveB = makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", stage: .paused, stopGeneration: 5, activeThreadID: 20, activeFrameID: 500)
        backend.setSessions([liveA, liveB])
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1, frameID: 100)], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        let historicalB = makeHistoricalSnapshot(
            snapshotID: 22,
            sessionID: 2,
            stopGeneration: 4,
            frames: [makeFrame(stopGeneration: 4, threadID: 20, frameID: 400, methodSignature: "Worker.History()")],
            locals: [DebugVariableNode(id: "hist-b", name: "oldB", value: "7")],
            autos: []
        )
        backend.setHistoricalSnapshots([historicalB], for: 2)
        backend.setHistoricalNavigationState(
            HistoricalNavigationState(activeSnapshotIndex: 0, totalSnapshots: 1, evictedCount: 1),
            for: 2
        )
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(liveA))
        await settleMainActor()
        let threadCallsBefore = backend.getThreadsCalls.count
        let stackCallsBefore = backend.getCallStackCalls.count
        let variableCallsBefore = backend.getVariablesCalls.count

        controller.selectSession(sessionID: 2)
        #expect(controller.activeSessionID == 2)
        #expect(controller.isHistoricalMode)
        #expect(controller.activeHistoricalSnapshot?.snapshotID == 22)
        #expect(controller.callStack.map(\.frameID) == [400])
        #expect(controller.locals.map(\.name) == ["oldB"])
        #expect(controller.historicalNavigationState?.activeSnapshotIndex == 0)
        #expect(controller.toolbarDisplayState == .historical)
        #expect(backend.getThreadsCalls.count == threadCallsBefore)
        #expect(backend.getCallStackCalls.count == stackCallsBefore)
        #expect(backend.getVariablesCalls.count == variableCallsBefore)

        backend.setReturnToLiveState(HistoricalNavigationState(activeSnapshotIndex: nil, totalSnapshots: 1))
        controller.returnToLiveDebugging()
        #expect(!controller.isHistoricalMode)
        #expect(controller.locals.isEmpty)
    }

    @Test("AI context bounds large locals and watch lists and marks truncation")
    func aiContextBoundsLargeState() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(stage: .paused, stopGeneration: 1, activeFrameID: 100)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 1, frameID: 100)], forThread: 10)
        let locals = (0..<40).map { index in
            DebugVariableNode(id: "local:\(index)", name: "var\(index)", value: "value\(index)", typeName: "int")
        }
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100, locals: locals, autos: []))
        backend.setWatches((0..<30).map { index in
            makeWatch(id: "watch-\(index)", expression: "expr\(index)", value: "v\(index)")
        })
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()

        controller.prepareAIContextForFrame()
        let preview = controller.activeAIContextPreview
        #expect(preview != nil)
        #expect(preview?.isTruncated == true)
        #expect(controller.aiContextItems.filter { $0.source == .locals && !$0.isEnabled }.count <= 40)
        #expect(controller.aiContextItems.allSatisfy { !$0.detail.isEmpty })
        #expect((preview?.summary.count ?? 0) <= 12_100)
    }

    @Test("breakpoint, step, and entry stops never query or show Exception Helper")
    func nonExceptionStopsDoNotQueryExceptionHelper() async {
        for reason in [DebugStopReason.breakpoint, .step, .entry] {
            let backend = MockDebugBackend()
            let paused = makeSnapshot(sessionID: 1, stage: .paused, stopGeneration: 1, stopReason: reason)
            backend.setSession(paused)
            backend.setExceptionHelper(makeExceptionHelper(sessionID: 1, stopGeneration: 1))
            let controller = DebugController()
            controller.attachBackend(backend, workspaceRoot: "/work")
            backend.emit(.sessionUpdated(paused))
            await settleMainActor()
            #expect(backend.getExceptionHelperCalls.isEmpty)
            #expect(controller.activeExceptionHelper == nil)
        }
    }

    @Test("terminal session exits cleanly, promotes remaining live session, and ready launched maps to starting")
    func terminalExitPromotionAndReadyDisplayState() async {
        let backend = MockDebugBackend()
        let ready = makeSnapshot(sessionID: 1, ownership: .launched, stage: .ready, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(ready))
        await settleMainActor()
        #expect(controller.hasLiveSession)
        #expect(controller.toolbarDisplayState == .starting)

        let runningA = makeSnapshot(sessionID: 1, ownership: .launched, stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        let runningB = makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", ownership: .launched, stage: .running, stopGeneration: 1, activeThreadID: nil, activeFrameID: nil)
        backend.setSessions([runningA, runningB])
        backend.emit(.sessionUpdated(runningA))
        backend.emit(.sessionUpdated(runningB))
        await settleMainActor()
        #expect(controller.liveSessions.map(\.sessionId) == [1, 2])

        // Active session 1 exits -> promotes live session 2
        let exitedA = makeSnapshot(sessionID: 1, ownership: .launched, stage: .exited, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(exitedA)
        backend.emit(.sessionUpdated(exitedA))
        await settleMainActor()
        #expect(controller.activeSessionID == 2)
        #expect(controller.hasLiveSession)
        #expect(controller.liveSessions.map(\.sessionId) == [2])

        // Last live session exits -> hasLiveSession becomes false
        let exitedB = makeSnapshot(sessionID: 2, projectName: "Worker", processName: "Worker", ownership: .launched, stage: .exited, stopGeneration: 2, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(exitedB)
        backend.emit(.sessionUpdated(exitedB))
        await settleMainActor()
        #expect(!controller.hasLiveSession)
        #expect(controller.liveSessions.isEmpty)
    }

    @Test("pausing and navigating historical snapshots automatically open the active source location")
    func autoNavigatesOnPauseAndHistoricalSnapshots() async {
        let backend = MockDebugBackend()
        let paused = makeSnapshot(
            sessionID: 1,
            stage: .paused,
            stopGeneration: 1,
            activeThreadID: 10,
            activeFrameID: 100,
            currentFile: "/work/Program.cs",
            currentLine: 18
        )
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([
            makeFrame(stopGeneration: 1, threadID: 10, frameID: 100, sourceFile: "/work/Program.cs", sourceLine: 18, sourceColumn: 5)
        ], forThread: 10)
        let controller = DebugController()
        var opened: [(String, UInt32, UInt32?)] = []
        controller.onOpenLocation = { file, line, column in
            opened.append((file, line, column))
        }
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))
        await settleMainActor()
        #expect(opened.last?.0 == "/work/Program.cs")
        #expect(opened.last?.1 == 18)

        let older = makeHistoricalSnapshot(
            snapshotID: 1,
            sessionID: 1,
            stopGeneration: 0,
            frames: [makeFrame(stopGeneration: 0, threadID: 10, frameID: 99, sourceFile: "/work/Older.cs", sourceLine: 9, sourceColumn: 3)]
        )
        backend.setHistoricalSnapshots([older], for: 1)
        backend.setStepBackwardHandler { _ in older }
        controller.stepBackward()
        #expect(opened.last?.0 == "/work/Older.cs")
        #expect(opened.last?.1 == 9)

        backend.setStepForwardHandler { _ in nil }
        backend.setReturnToLiveState(HistoricalNavigationState(activeSnapshotIndex: nil, totalSnapshots: 1))
        controller.stepForward()
        #expect(opened.last?.0 == "/work/Program.cs")
        #expect(opened.last?.1 == 18)
    }

    @Test("manual Hot Reload remains enabled on launch when hotReloadOnFileSave is false, and requestStartDebugging delegates")
    func hotReloadLaunchDefaultAndStartDelegation() {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.hotReloadOnFileSave = false

        var delegatedStopAtEntry: Bool?
        controller.onRequestStartDebugging = { stopAtEntry in
            delegatedStopAtEntry = stopAtEntry
        }
        controller.requestStartDebugging(stopAtEntry: true)
        #expect(delegatedStopAtEntry == true)
        #expect(backend.launchCalls.isEmpty)

        controller.onRequestStartDebugging = nil
        let request = DebugLaunchRequest(
            projectPath: "/work/App.csproj",
            targetPath: "/work/App.csproj",
            programPath: "/work/bin/Debug/net9.0/App.dll",
            workingDir: "/work",
            hotReloadEnabled: true
        )
        #expect(controller.startDebugging(request: request))
        #expect(backend.launchCalls.last?.hotReloadEnabled == true)
    }

    @Test("A queued executor launches off MainActor while exposing starting state")
    func asyncBlockingLaunchUpdatesStartingState() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        let launched = makeSnapshot(sessionID: 77, stage: .running, stopGeneration: 0, activeThreadID: nil, activeFrameID: nil)
        backend.setSession(launched)
        backend.setLaunchResult(DebugStartResult(started: true, sessionID: 77, message: "Started"))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        let request = DebugLaunchRequest(
            projectPath: "/work/App.csproj",
            targetPath: "/work/App.csproj",
            programPath: "/work/bin/Debug/net9.0/App.dll",
            workingDir: "/work"
        )
        #expect(controller.startDebugging(request: request))
        #expect(controller.isLaunchingSession)
        #expect(controller.hasLiveSession)
        #expect(controller.toolbarDisplayState == .starting)

        for _ in 0..<25 {
            if !controller.isLaunchingSession { break }
            try? await Task.sleep(for: .milliseconds(10))
            await settleMainActor()
        }
        #expect(!controller.isLaunchingSession)
        #expect(controller.activeSessionID == 77)
        #expect(controller.activeSession?.stage == .running)
    }

    @Test("A queued executor loads inspection asynchronously, deduplicates same stop, and clears visualizer on resume")
    func asyncInspectionLoadsDeduplicatesAndClearsVisualizerOnResume() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        let paused = makeSnapshot(sessionID: 88, stage: .paused, stopGeneration: 3, activeThreadID: 10, activeFrameID: 100)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 3, threadID: 10, frameID: 100)], forThread: 10)
        backend.setVariables(
            DebugVariablesSnapshot(
                sessionID: 88,
                stopGeneration: 3,
                frameID: 100,
                locals: [DebugVariableNode(id: "loc-1", name: "payload", value: "\"{\\\"ok\\\":true}\"", typeName: "string")],
                autos: [DebugVariableNode(id: "auto-1", name: "count", value: "5", typeName: "int")]
            ),
            forFrame: 100
        )
        backend.setWatches([makeWatch(id: "w-1", expression: "count", value: "5")])
        backend.setPinnedDataTips([makePinned()])

        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")

        // Emit duplicate paused events for the exact same (sessionId, stopGeneration).
        backend.emit(.sessionUpdated(paused))
        backend.emit(.sessionUpdated(paused))

        for _ in 0..<40 {
            if !controller.locals.isEmpty && !controller.watches.isEmpty && !controller.pinnedDataTips.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
            await settleMainActor()
        }

        #expect(controller.threads.count == 1)
        #expect(controller.callStack.count == 1)
        #expect(controller.locals.map(\.name) == ["payload"])
        #expect(controller.autos.map(\.name) == ["count"])
        #expect(controller.watches.map(\.expression) == ["count"])
        #expect(controller.pinnedDataTips.count == 1)
        #expect(backend.getThreadsCalls.count == 1)

        backend.setCallStack([makeFrame(stopGeneration: 3, threadID: 20, frameID: 200)], forThread: 20)
        controller.selectThread(20)
        controller.toggleShowExternalCode()
        controller.selectThread(10)
        for _ in 0..<80 {
            if controller.selectedFrameID == 100 && !controller.locals.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.selectedThreadID == 10)
        #expect(controller.selectedFrameID == 100)
        #expect(backend.getCallStackCalls.contains { $0.showExternalCode })
        guard let payload = controller.locals.first else {
            Issue.record("Missing variables after thread switch")
            return
        }

        // Open visualizer and confirm resuming clears it.
        controller.openVisualizer(for: payload)
        #expect(controller.activeVisualizerRequest != nil)

        let running = makeSnapshot(sessionID: 88, stage: .running, stopGeneration: 3, activeThreadID: nil, activeFrameID: nil)
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        #expect(controller.activeVisualizerRequest == nil)
    }
}

@MainActor
@Suite("Breakpoint bindings follow the active debug session (#841)")
struct DebugBreakpointBindingTests {
    private func record(enabled: Bool = true, validationError: String? = nil) -> BreakpointRecord {
        BreakpointRecord(
            id: "bp-1", kind: .source, canonicalPath: "/work/Program.cs", requestedLine: 22,
            functionName: nil, enabled: enabled, condition: nil, hitCountOperator: nil,
            hitCountValue: nil, validationError: validationError
        )
    }

    private func binding(session: UInt64, state: DebugBreakpointVerificationState, line: UInt32?) -> BreakpointBinding {
        BreakpointBinding(
            breakpointId: "bp-1", sessionId: session, state: state,
            boundLine: line, message: nil, sourcePath: nil
        )
    }

    private func event(_ definition: BreakpointRecord, _ bindings: [BreakpointBinding]) -> BreakpointUpdateEvent {
        BreakpointUpdateEvent(
            workspacePath: "/work", sessionId: nil, breakpoints: [definition],
            bindings: bindings, warningMessage: nil
        )
    }

    @Test("Switching sessions shows that session's binding, or unbound without one")
    func switchingSessionsSelectsBinding() {
        let backend = MockDebugBackend()
        for id: UInt64 in 1...3 {
            backend.setSession(makeSnapshot(sessionID: id, stage: .running))
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.applyBreakpointUpdate(event(record(), [
            binding(session: 1, state: .verified, line: 22),
            binding(session: 2, state: .verified, line: 24),
        ]))
        #expect(controller.breakpoints.first?.verificationState == .pending)

        controller.selectSession(sessionID: 1)
        #expect(controller.breakpoints.first?.boundLine == 22)
        controller.selectSession(sessionID: 2)
        #expect(controller.breakpoints.first?.boundLine == 24)
        controller.selectSession(sessionID: 3)
        #expect(controller.breakpoints.first?.verificationState == .unbound)
        #expect(controller.breakpoints.first?.boundLine == nil)
    }

    @Test("Without a binding, disabled and invalid definitions keep their state")
    func definitionStates() {
        let disabled = SessionBreakpoint(definition: record(enabled: false), binding: nil, sessionID: 1)
        #expect(disabled.verificationState == .disabled)
        let invalid = SessionBreakpoint(definition: record(validationError: "Bad condition"), binding: nil, sessionID: nil)
        #expect(invalid.verificationState == .rejected)
        #expect(invalid.verificationMessage == "Bad condition")
    }
}

@MainActor
@Suite("Breakpoint changes send the editor text their line counts in (#837)")
struct DebugBreakpointBufferTextTests {
    private func waitFor(_ count: Int, _ backend: MockDebugBackend) async {
        for _ in 0..<2_000 where backend.breakpointBufferTexts.count < count { await Task.yield() }
    }

    @Test("Editor lines carry the buffer; Call Stack lines do not")
    func editorLinesCarryBuffer() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.sourceTextForFile = { _ in "edited buffer" }

        controller.toggleSourceBreakpoint(filePath: "/work/Program.cs", line: 3)
        await waitFor(1, backend)
        controller.toggleSourceBreakpoint(filePath: "/work/Program.cs", line: 9, isEditorLine: false)
        await waitFor(2, backend)
        controller.openBreakpointSettingsPeek(filePath: "/work/Program.cs", line: 5)
        controller.saveBreakpointSettings()
        await waitFor(3, backend)

        #expect(backend.breakpointBufferTexts == ["edited buffer", nil, "edited buffer"])
    }
}

@MainActor
@Suite("Session eviction and saved history events (#860, #850)")
struct DebugSessionCacheTests {
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func entry(_ session: UInt64, seq: UInt64) -> DebugConsoleEntry {
        DebugConsoleEntry(sessionId: session, seq: seq, timestampMs: seq, category: .stdout, message: "line", variablesReference: 0, hasChildren: false, typeName: nil)
    }

    @Test("Evicting a session drops its rows and caches and ignores late events")
    func evictionDropsSessionCache() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        backend.emit(.consoleAppended(entry(1, seq: 1)))
        await settle()
        #expect(controller.consoleEntries.count == 1)
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .exited)))
        backend.emit(.sessionEvicted(sessionID: 1))
        backend.emit(.consoleAppended(entry(1, seq: 2)))
        await settle()

        #expect(controller.sessions.isEmpty)
        #expect(controller.activeSessionID == nil)
        #expect(controller.consoleEntries.isEmpty)
    }

    @Test("Clearing the viewed session says so and waits for the user")
    func clearedViewedSessionDoesNotSwitch() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .exited)))
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 2, stage: .running)))
        await settle()
        controller.selectSession(sessionID: 1)
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 2, stage: .exited)))
        backend.emit(.sessionEvicted(sessionID: 1))
        await settle()

        #expect(controller.activeSessionID == nil)
        #expect(controller.sessions.map(\.sessionId) == [2])
        #expect(controller.clearedSession?.cleared.sessionId == 1)
        #expect(controller.clearedSession?.kept?.sessionId == 2)
        #expect(controller.clearedSession?.message.hasSuffix("Mink keeps data for one ended session.") == true)

        controller.selectSession(sessionID: 2)
        #expect(controller.clearedSession == nil)
        #expect(controller.activeSessionID == 2)
    }

    @Test("Stops without saved history say so once they can no longer be capturing")
    func missingSnapshotMarksOnlyFinishedStops() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .paused)))
        let first = makeTimelineEvent(id: 1, relativeMs: 10, category: .breakpoint, title: "Breakpoint hit")
        let latest = makeTimelineEvent(id: 2, relativeMs: 20, category: .step, title: "Step completed")
        let output = makeTimelineEvent(id: 3, relativeMs: 30, category: .output, title: "Output")
        for event in [first, latest, output] {
            backend.emit(.timelineEventAppended(event))
        }
        await settle()

        #expect(controller.isMissingHistoricalSnapshot(first))
        #expect(!controller.isMissingHistoricalSnapshot(latest))
        #expect(!controller.isMissingHistoricalSnapshot(output))

        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        await settle()
        #expect(controller.isMissingHistoricalSnapshot(latest))
    }

    @Test("Attaching replaces the previous session's events before anything new happens (#1061)")
    func attachShowsTheNewSessionsEvents() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        let old = makeTimelineEvent(id: 1, sessionID: 1, category: .lifecycle, title: "Debug session exited")
        backend.setTimelineEvents([old], for: 1)
        backend.emit(.timelineEventAppended(old))
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .exited)))
        await settle()
        #expect(controller.timelineEvents.map(\.title) == ["Debug session exited"])

        // Rust announces the start row before the session itself.
        let started = makeTimelineEvent(id: 1, sessionID: 2, relativeMs: 0, category: .lifecycle, title: "Debug session started")
        backend.setTimelineEvents([started], for: 2)
        backend.emit(.timelineEventAppended(started))
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 2, stage: .running)))
        await settle()

        #expect(controller.activeSessionID == 2)
        #expect(controller.timelineEvents.map(\.title) == ["Debug session started"])
    }

    @Test("Attaching shows the start row even though its event was never delivered (#1061)")
    func attachQueriesTheStartRow() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        // The live backend drops events for a session it does not know yet.
        let started = makeTimelineEvent(id: 1, sessionID: 2, relativeMs: 0, category: .lifecycle, title: "Debug session started")
        backend.setTimelineEvents([started], for: 2)
        backend.setSession(makeSnapshot(sessionID: 2, stage: .running))

        controller.attachToProcess(pid: 42, processName: "App")
        for _ in 0..<2_000 where controller.timelineEvents.isEmpty { await Task.yield() }

        #expect(controller.activeSessionID == 2)
        #expect(controller.timelineEvents.map(\.title) == ["Debug session started"])
    }

    @Test("An apply while running shows its file count until the next stop (#1066)")
    func appliedFileCountInStatus() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        await settle()

        func applied(_ text: String) async {
            for _ in 0..<2_000 where controller.statusNotice != text { await Task.yield() }
        }
        controller.applyCodeChanges(updatedFiles: [DebugEnvVar(key: "/work/A.cs", value: "a")])
        await applied("Running · Hot Reload applied · 1 file")
        #expect(controller.statusNotice == "Running · Hot Reload applied · 1 file")

        // Hot Reload on File Save takes the same path.
        controller.hotReloadOnFileSave = true
        controller.handleDocumentSaved(filePath: "/work/B.cs", text: "b")
        await settle()
        #expect(controller.statusNotice == "Running · Hot Reload applied · 1 file")

        controller.applyCodeChanges(updatedFiles: [
            DebugEnvVar(key: "/work/A.cs", value: "a"), DebugEnvVar(key: "/work/B.cs", value: "b"),
        ])
        await applied("Running · Hot Reload applied · 2 files")
        #expect(controller.statusNotice == "Running · Hot Reload applied · 2 files")

        // A later Apply that finds nothing says so instead (#1117).
        backend.setHotReloadHandler { session, _ in
            HotReloadApplyResult(
                sessionId: session, applied: false, appliedFileCount: 0, outcome: .noChanges,
                summary: "No supported code changes were detected.", rudeEdits: [],
                requiresRebuildAndRestart: false, errorMessage: nil
            )
        }
        controller.applyCodeChanges(updatedFiles: [])
        await applied("Running · Hot Reload · No code changes found")
        #expect(controller.statusNotice == "Running · Hot Reload · No code changes found")

        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .paused)))
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        await settle()
        #expect(controller.statusNotice?.contains("Hot Reload applied") != true)
    }

    @Test("Unapplied lines above the stop move the marker with its statement (#1090)")
    func executionMarkerFollowsUnsavedLines() async {
        let backend = MockDebugBackend()
        backend.editorLineOffset = 2
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        var buffer = "class A {}"
        controller.sourceTextForFile = { _ in buffer }
        var opened: [UInt32] = []
        controller.onOpenLocation = { _, line, _ in opened.append(line) }
        backend.setCallStack([makeFrame(threadID: 10, frameID: 800, sourceLine: 28)], forThread: 10)
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .paused, activeFrameID: 800)))
        await settle()
        #expect(controller.shownExecutionFrame?.sourceLine == 28)

        buffer = "\n\n" + buffer
        #expect(controller.shownExecutionFrame?.sourceLine == 30)
        // The status strip names the marker's line (#1112).
        #expect(controller.pausedLocation == "OrderService.cs:30")
        // The debugger's own line is untouched: Autos and requests still use it.
        #expect(controller.activeExecutionFrame?.sourceLine == 28)
        opened.removeAll()
        controller.showNextStatement()
        #expect(opened == [30])
        // Call Stack rows and their Go to Source use it too (#1123).
        let row = controller.callStack.map(controller.shown).first
        #expect(row.map(DebugCallStackSupport.sourceLocationLabel(for:)) == "OrderService.cs:30")
        opened.removeAll()
        controller.callStack.first.map(controller.openSource(of:))
        #expect(opened == [30])
    }

    @Test("Editor lines are mapped off the main thread, and the stop opens at the mapped line")
    func editorLinesAreMappedOffTheMainThread() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        backend.editorLineOffset = 2
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.sourceTextForFile = { _ in "\n\nclass A {}" }
        var opened: [UInt32] = []
        controller.onOpenLocation = { _, line, _ in opened.append(line) }
        backend.setCallStack([makeFrame(threadID: 10, frameID: 800, sourceLine: 28)], forThread: 10)
        backend.emit(.sessionUpdated(
            makeSnapshot(sessionID: 1, stage: .paused, activeFrameID: 800, currentLine: 28)))
        for _ in 0..<2_000 {
            // Read the marker as a view would; it asks for its line again.
            if controller.shownExecutionFrame?.sourceLine == 30, opened.last == 30 { break }
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(opened.last == 30)
        #expect(!opened.contains(28))
        #expect(controller.shownExecutionFrame?.sourceLine == 30)
        #expect(backend.editorLineMainThreadCalls == 0)
    }

    @Test("A saved Break All stop in library code shows the user frame (#1126)")
    func historicalBreakInLibraryCodeShowsTheUserFrame() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        var opened: [UInt32] = []
        controller.onOpenLocation = { _, line, _ in opened.append(line) }
        backend.setSession(makeSnapshot(sessionID: 1))
        let library = makeFrame(
            frameID: 0, sourceFile: nil, sourceLine: nil, isExternalCode: true, hasSource: false)
        backend.setHistoricalSnapshots(
            [makeHistoricalSnapshot(
                reason: .pause, frames: [library, makeFrame(frameID: 3, sourceLine: 15)])],
            for: 1)
        controller.selectSession(sessionID: 1)
        opened.removeAll()
        controller.activateHistoricalSnapshot(snapshotID: 1)
        await settle()
        #expect(controller.selectedFrameID == 3)
        #expect(controller.shownCallerFrame?.sourceLine == 15)
        #expect(opened == [15])
        // The Call Stack folds the library frame as the live stop does (#1130),
        // and Show External Code still lists it.
        func rows(showExternalCode: Bool) -> String {
            DebugCallStackSupport.frameCountSummary(
                DebugCallStackSupport.buildDisplayItems(
                    frames: controller.callStack,
                    activeFrame: controller.callStackMarkedFrame,
                    selectedCallerFrame: controller.selectedCallerFrame,
                    showExternalCode: showExternalCode))
        }
        #expect(rows(showExternalCode: false) == "1 frame · 1 external hidden")
        controller.showExternalCode = true
        #expect(rows(showExternalCode: true) == "2 frames")
        #expect(controller.callStackMarkedFrame?.frameID == controller.callStack.first?.frameID)
    }

    @Test("A new session reads as recording and one press pauses it (#1009)")
    func newSessionIsRecording() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        await settle()
        #expect(controller.isTelemetryRecording)

        controller.toggleTelemetryRecording()
        for _ in 0..<200 where controller.isTelemetryRecording { await Task.yield() }
        #expect(!controller.isTelemetryRecording)
        #expect(backend.telemetryRecordingCalls.map(\.1) == [false])
    }

    @Test("A stop without a snapshot says execution resumed first, unless history was trimmed (#490)")
    func missingSnapshotSaysWhy() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        let older = makeTimelineEvent(id: 1, relativeMs: 10, category: .breakpoint, title: "Breakpoint hit")
        var saved = makeTimelineEvent(id: 2, relativeMs: 20, category: .step, title: "Step completed")
        saved.snapshotId = 2
        let newer = makeTimelineEvent(id: 3, relativeMs: 30, category: .step, title: "Step completed")
        for event in [older, saved, newer] {
            backend.emit(.timelineEventAppended(event))
        }
        await settle()
        let resumed = "No snapshot: execution resumed first"
        #expect(controller.missingSnapshotNotice(for: older) == resumed)
        #expect(controller.missingSnapshotNotice(for: saved) == nil)
        #expect(controller.missingSnapshotNotice(for: newer) == resumed)

        backend.emit(.historicalSnapshotRecorded(
            sessionID: 1,
            snapshotID: 2,
            timelineEventID: 2,
            navigation: HistoricalNavigationState(totalSnapshots: 1, evictedCount: 4)
        ))
        await settle()
        #expect(controller.missingSnapshotNotice(for: older) == "No snapshot available")
        #expect(controller.missingSnapshotNotice(for: newer) == resumed)
    }

    @Test("A saved snapshot links its timeline event and updates history navigation")
    func recordedSnapshotLinksTimelineEvent() async {
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        backend.emit(.timelineEventAppended(
            makeTimelineEvent(id: 7, relativeMs: 100, category: .breakpoint, title: "Stopped")
        ))
        await settle()
        #expect(controller.timelineEvents.first?.snapshotId == nil)

        // Rust links the stored event before it announces the snapshot.
        var linked = makeTimelineEvent(id: 7, relativeMs: 100, category: .breakpoint, title: "Stopped")
        linked.snapshotId = 3
        backend.setTimelineEvents([linked], for: 1)
        backend.emit(.historicalSnapshotRecorded(
            sessionID: 1,
            snapshotID: 3,
            timelineEventID: 7,
            navigation: HistoricalNavigationState(totalSnapshots: 1, evictedCount: 0)
        ))
        await settle()

        #expect(controller.timelineEvents.first?.snapshotId == 3)
        #expect(controller.historicalNavigationState?.totalSnapshots == 1)
    }
}

/// One-entry batches, for tests about a single line or event.
extension DebugBackendEvent {
    static func consoleAppended(_ entry: DebugConsoleEntry) -> DebugBackendEvent {
        .consoleBatchAppended(sessionID: entry.sessionId, entries: [entry], evictedCount: 0)
    }

    static func timelineEventAppended(_ event: DiagnosticTimelineEvent) -> DebugBackendEvent {
        .timelineBatchAppended(sessionID: event.sessionId, entries: [event], evictedCount: 0)
    }
}

@MainActor
@Suite("Batched debugger output stays bounded (#858)")
struct DebugOutputBatchTests {
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func lines(_ range: ClosedRange<UInt64>, session: UInt64 = 1) -> DebugBackendEvent {
        .consoleBatchAppended(sessionID: session, entries: range.map { seq in
            DebugConsoleEntry(
                sessionId: session, seq: seq, timestampMs: seq, category: .stdout, message: "line \(seq)",
                variablesReference: 0, hasChildren: false, typeName: nil
            )
        }, evictedCount: 0)
    }

    private func running(_ backend: MockDebugBackend) async -> DebugController {
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .running)))
        await settle()
        return controller
    }

    @Test("Console lines keep the newest entries up to the backend limit")
    func consoleIsBounded() async {
        let backend = MockDebugBackend()
        let controller = await running(backend)
        backend.emit(lines(1...4_000))
        backend.emit(lines(3_999...6_000))
        await settle()

        #expect(controller.consoleEntries.count == DebugController.consoleLimit)
        #expect(controller.consoleEntries.first?.seq == 1_001)
        #expect(controller.consoleEntries.last?.seq == 6_000)
    }

    @Test("A batch that arrives after Clear cannot restore cleared lines")
    func clearWinsOverLateBatch() async {
        let backend = MockDebugBackend()
        let controller = await running(backend)
        backend.emit(lines(1...3))
        await settle()
        backend.clearedConsoleSeqStorage = 5
        controller.clearConsole()
        backend.emit(lines(4...6))
        await settle()

        #expect(controller.consoleEntries.map(\.seq) == [6])
    }

    @Test("Output cannot push breakpoints out of the timeline")
    func outputHasItsOwnBudget() async {
        let backend = MockDebugBackend()
        let controller = await running(backend)
        var events = [makeTimelineEvent(id: 1, category: .breakpoint, title: "Hit")]
        events += (2...1_500).map { makeTimelineEvent(id: $0, category: .output, title: "line") }
        backend.emit(.timelineBatchAppended(sessionID: 1, entries: events, evictedCount: 499))
        await settle()

        #expect(controller.timelineEvents.count == 1 + DebugController.timelineOutputLimit)
        #expect(controller.timelineEvents.first?.id == 1)
        #expect(controller.timelineEvictedCount == 499)
    }

    @Test("Refresh replaces the cache and later batches skip what it covered")
    func refreshReplacesTimeline() async {
        let backend = MockDebugBackend()
        let controller = await running(backend)
        backend.emit(.timelineEventAppended(makeTimelineEvent(id: 1, title: "Evicted")))
        await settle()
        backend.setTimelineEvents([makeTimelineEvent(id: 5, title: "Kept")], for: 1)
        controller.refreshTimeline()
        backend.emit(.timelineBatchAppended(sessionID: 1, entries: [
            makeTimelineEvent(id: 4, title: "Old"),
            makeTimelineEvent(id: 6, title: "New"),
        ], evictedCount: 4))
        await settle()

        #expect(controller.timelineEvents.map(\.id) == [5, 6])
    }
}

@MainActor
@Suite("Debug controller calls the backend off the main thread (#857)")
struct DebugControllerOffMainTests {
    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func pausedController(_ backend: MockDebugBackend) async -> DebugController {
        backend.useQueuedCallExecutor()
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(stopGeneration: 3, threadID: 10, frameID: 100)], forThread: 10)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(
            makeSnapshot(sessionID: 88, stage: .paused, stopGeneration: 3, activeThreadID: 10, activeFrameID: 100)
        ))
        await wait { !controller.callStack.isEmpty }
        return controller
    }

    @Test("A held Continue clears the paused view at once and does not delay Stop")
    func stopDoesNotWaitBehindContinue() async {
        let backend = MockDebugBackend()
        let controller = await pausedController(backend)
        let gate = DispatchSemaphore(value: 0)
        backend.setContinueHandler { gate.wait() }

        controller.continueExecution()
        #expect(controller.callStack.isEmpty)
        #expect(controller.selectedFrameID == nil)

        controller.stopSession(sessionID: 88)
        await wait { backend.stopCalls == [88] }
        #expect(backend.stopCalls == [88])
        #expect(backend.continueCalls.isEmpty, "Continue is still held")
        gate.signal()
        await wait { backend.continueCalls == [88] }
    }

    @Test("A failed resume restores the paused view from the next snapshot")
    func failedResumeReloadsInspection() async {
        let backend = MockDebugBackend()
        let controller = await pausedController(backend)

        controller.continueExecution()
        #expect(controller.callStack.isEmpty)
        backend.emit(.sessionUpdated(
            makeSnapshot(sessionID: 88, stage: .paused, stopGeneration: 3, activeThreadID: 10, activeFrameID: 100)
        ))
        await wait { !controller.callStack.isEmpty }
        #expect(controller.selectedFrameID == 100)
    }

    @Test("Rapid breakpoint edits reach the backend in order")
    func breakpointEditsKeepOrder() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        backend.setBreakpoints([makeBreakpoint()])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        let id = makeBreakpoint().id
        let edits = (0..<20).map { $0.isMultiple(of: 2) }

        for enabled in edits {
            controller.setBreakpointEnabled(id: id, enabled: enabled)
        }
        await wait { backend.setBreakpointEnabledCalls.count == edits.count }
        #expect(backend.setBreakpointEnabledCalls.map(\.1) == edits)
    }

    @Test("Results that arrive after the workspace closes are dropped")
    func lateResultsAfterDetachAreDropped() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        backend.setBreakpoints([makeBreakpoint()])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.detachBackend()

        await wait { !backend.listBreakpointsCalls.isEmpty }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(controller.breakpoints.isEmpty)
    }
}

@MainActor
@Suite("Live debug backend threading (#857)")
struct LiveDebugBackendThreadingTests {
    @Test("Attaching, editing breakpoints and querying never calls the runtime on the main thread")
    func liveBackendStaysOffMain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("debug-\(UUID().uuidString)")
        let storage = folder.appendingPathComponent("storage")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let provider = LiveWorkspaceToolsProvider()
        let instance = provider.makeWorkspaceTools(path: folder.path, storageDir: storage.path)
        let backend = try #require(provider.makeDebugBackend(for: instance))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: folder.path)
        defer { controller.detachBackend() }

        controller.toggleSourceBreakpoint(filePath: folder.appendingPathComponent("Program.cs").path, line: 3)
        controller.openAttachProcessDialog()
        _ = controller.resolveAdapter()

        for _ in 0..<1000 where controller.breakpoints.isEmpty || controller.adapterResolution == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.breakpoints.count == 1)
        #expect(controller.adapterResolution != nil)
    }
}

@Suite("Debug watches and pinned DataTips across stops (#842, #843, #844)")
@MainActor
struct DebugLiveValueScopeTests {
    private func pausedController(_ backend: MockDebugBackend) async -> DebugController {
        backend.setWatches([makeWatch()])
        backend.setPinnedDataTips([makePinned()])
        backend.setCallStack([makeFrame(), makeFrame(frameID: 101, sourceFile: "/work/Caller.cs")])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(makeSnapshot()))
        await settleMainActor()
        return controller
    }

    @Test("Leaving a paused stop keeps the rows and marks them not current",
          arguments: [DebugSessionStage.running, .exited])
    func leavingPauseDimsValues(stage: DebugSessionStage) async {
        let backend = MockDebugBackend()
        let controller = await pausedController(backend)
        defer { controller.detachBackend() }

        backend.emit(.sessionUpdated(makeSnapshot(stage: stage)))
        await settleMainActor()

        #expect(controller.watches.map(\.id) == ["watch-1"])
        #expect(!controller.watches.contains { !$0.isStale })
        #expect(controller.pinnedDataTips.map(\.id) == ["pin-1"])
        #expect(!controller.pinnedDataTips.contains { $0.isAvailable || $0.changed || $0.variablesReference != 0 })
    }

    @Test("A watch change reads values for the selected caller frame")
    func watchChangeUsesSelectedFrame() async {
        let backend = MockDebugBackend()
        let controller = await pausedController(backend)
        defer { controller.detachBackend() }
        controller.selectFrame(101, navigateToSource: false)
        await settleMainActor()

        controller.addWatch("total")
        await settleMainActor()

        #expect(backend.listWatchesCalls.last?.frameID == 101)
        #expect(controller.watches.map(\.expression).contains("total"))
    }

    @Test("Editing a pinned DataTip keeps its value and evaluates nothing")
    func pinEditKeepsValues() async throws {
        let backend = MockDebugBackend()
        let controller = await pausedController(backend)
        defer { controller.detachBackend() }
        let before = try #require(controller.pinnedDataTips.first)
        let reads = backend.listPinnedCalls.count

        controller.updatePinnedDataTipNote(id: "pin-existing", note: "check")
        controller.togglePinnedDataTipCollapsed(id: "pin-1")
        await settleMainActor()

        let after = try #require(controller.pinnedDataTips.first)
        #expect(after.value == before.value)
        #expect(after.isAvailable == before.isAvailable)
        #expect(backend.listPinnedCalls.count == reads)
    }
}

@Suite("Pinned DataTip scope (#845)")
@MainActor
struct DebugPinScopeTests {
    @Test("A paused refresh and a new pin name the selected frame's file and method")
    func pinScope() async {
        let backend = MockDebugBackend()
        backend.setCallStack([makeFrame(), makeFrame(frameID: 101, sourceFile: "/work/Caller.cs")])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(makeSnapshot()))
        await settleMainActor()

        #expect(backend.listPinnedCalls.last?.currentFile == "/work/OrderService.cs")
        #expect(backend.listPinnedCalls.last?.currentMethod == makeFrame().methodSignature)

        controller.pinDataTip(filePath: "/work/OrderService.cs", line: 25, expression: "order")
        controller.pinDataTip(filePath: "/work/Other.cs", line: 3, expression: "x")
        await settleMainActor()
        #expect(backend.pinDatatipMethods == [makeFrame().methodSignature, nil])
    }
}

@Suite("Sidebar background session actions (#864)")
@MainActor
struct DebugSidebarSessionActionsTests {
    @Test("Background stop and detach leave the active selection and inspection untouched")
    func backgroundStopDetachKeepsActiveSelection() async {
        let backend = MockDebugBackend()
        let active = makeSnapshot(sessionID: 1, stage: .paused, activeFrameID: 100)
        let attached = makeSnapshot(sessionID: 2, ownership: .attached, stage: .paused)
        let running = makeSnapshot(sessionID: 3, stage: .running, activeThreadID: nil, activeFrameID: nil)
        backend.setSessions([active, attached, running])
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame(frameID: 100), makeFrame(frameID: 101, sourceFile: "/work/Caller.cs")], forThread: 10)
        backend.setVariables(DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100))
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(active))
        backend.emit(.sessionUpdated(attached))
        backend.emit(.sessionUpdated(running))
        await settleMainActor()
        controller.selectSession(sessionID: 1)
        await settleMainActor()
        let frameID = controller.selectedFrameID
        let callStack = controller.callStack.map(\.frameID)
        #expect(controller.activeSessionID == 1)

        controller.stopSession(sessionID: 3)
        await settleMainActor()
        #expect(backend.stopCalls == [3])
        #expect(controller.activeSessionID == 1)
        #expect(controller.selectedFrameID == frameID)
        #expect(controller.callStack.map(\.frameID) == callStack)

        controller.detachSession(sessionID: 2)
        await settleMainActor()
        #expect(backend.detachCalls == [2])
        #expect(controller.activeSessionID == 1)
        #expect(controller.selectedFrameID == frameID)
        #expect(controller.callStack.map(\.frameID) == callStack)
    }

    @Test("Removing the active session moves selection only when its terminal update arrives")
    func activeStopAndDetachMoveSelection() async {
        let backend = MockDebugBackend()
        let active = makeSnapshot(sessionID: 1, stage: .paused)
        let next = makeSnapshot(sessionID: 2, stage: .paused)
        backend.setSessions([active, next])
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", isActive: true)])
        backend.setCallStack([makeFrame()], forThread: 10)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(active))
        backend.emit(.sessionUpdated(next))
        await settleMainActor()
        controller.selectSession(sessionID: 1)
        await settleMainActor()

        controller.stopActiveSession()
        #expect(backend.stopCalls == [1])
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 1, stage: .exited, activeThreadID: nil, activeFrameID: nil)))
        await settleMainActor()
        #expect(controller.activeSessionID == 2)

        let attached = makeSnapshot(sessionID: 3, ownership: .attached, stage: .paused)
        backend.setSession(attached)
        backend.emit(.sessionUpdated(attached))
        controller.selectSession(sessionID: 3)
        await settleMainActor()
        #expect(controller.activeSessionID == 3)
        controller.detachActiveSession()
        #expect(backend.detachCalls == [3])
        backend.emit(.sessionUpdated(makeSnapshot(sessionID: 3, ownership: .attached, stage: .exited, activeThreadID: nil, activeFrameID: nil)))
        await settleMainActor()
        #expect(controller.activeSessionID == 2)
    }
}

@Suite("Pinned DataTip evaluation preference (#871)")
@MainActor
struct DebugPinnedEvaluationPreferenceTests {
    @Test("Turning off automatic pinned evaluation asks without a stop and explicit refresh evaluates")
    func pinnedAutoEvaluationPreference() async {
        let backend = MockDebugBackend()
        backend.setPinnedDataTips([makePinned(id: "pin-existing")])
        backend.setCallStack([makeFrame(), makeFrame(frameID: 101, sourceFile: "/work/Caller.cs")])
        let controller = DebugController()
        controller.autoEvaluatePinnedValues = false
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        backend.emit(.sessionUpdated(makeSnapshot()))
        await settleMainActor()

        #expect(!backend.listPinnedCalls.isEmpty)
        #expect(backend.listPinnedCalls.allSatisfy {
            $0.stopGeneration == nil && $0.frameID == nil && $0.currentFile == nil && $0.currentMethod == nil
        })
        #expect(controller.pinnedDataTips.first?.isAvailable == false)

        let readsBeforeEdit = backend.listPinnedCalls.count
        controller.updatePinnedDataTipNote(id: "pin-1", note: "check")
        await settleMainActor()
        #expect(backend.listPinnedCalls.count == readsBeforeEdit)

        controller.pinDataTip(filePath: "/work/OrderService.cs", line: 30, expression: "extra")
        await settleMainActor()
        #expect(backend.listPinnedCalls.count == readsBeforeEdit + 1)
        #expect(backend.listPinnedCalls.last?.stopGeneration == nil)

        controller.refreshPinnedDataTipValues()
        await settleMainActor()
        #expect(backend.listPinnedCalls.last?.stopGeneration == makeSnapshot().stopGeneration)
        #expect(backend.listPinnedCalls.last?.frameID == 100)
        #expect(backend.listPinnedCalls.last?.currentFile == makeFrame().sourceFile)
        #expect(backend.listPinnedCalls.last?.currentMethod == makeFrame().methodSignature)
        #expect(controller.pinnedDataTips.first(where: { $0.id == "pin-existing" })?.isAvailable == true)

        controller.autoEvaluatePinnedValues = true
        backend.emit(.sessionUpdated(makeSnapshot(stopGeneration: 2)))
        await settleMainActor()
        #expect(backend.listPinnedCalls.last?.stopGeneration == 2)
    }
}

@Suite("Exception settings and helper state (#846, #869)")
@MainActor
struct DebugExceptionStateTests {
    @Test("Unknown capabilities leave rules editable with no banner")
    func unknownCapabilities() {
        let unknown = ExceptionCapabilities(
            supportsThrown: false, supportsUserUnhandled: false, supportsPerTypeFilters: false,
            explanation: "", isKnown: false)
        #expect(DebugExceptionSettingsSupport.canToggleThrown(unknown))
        #expect(DebugExceptionSettingsSupport.canAddCustomExceptions(unknown))
        #expect(DebugExceptionSettingsSupport.capabilityBannerMessage(for: unknown) == nil)
    }

    @Test("A refused custom type reports why")
    func refusedType() async {
        let backend = MockDebugBackend()
        backend.addExceptionError = "Invalid exception type name."
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        defer { controller.detachBackend() }
        var added: Bool?
        controller.addCustomExceptionRule("My App.Bad") { added = $0 }
        await settleMainActor()
        #expect(added == false)
        #expect(controller.exceptionAddError == "Invalid exception type name.")
    }
}
