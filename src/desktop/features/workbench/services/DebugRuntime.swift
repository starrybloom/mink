import Foundation
import MinkRuntime

/// Backend contract for the .NET debugger: resolution, sessions, breakpoints,
/// exception settings, inspection, watches/DataTips, console, historical
/// snapshots, Diagnostic Tools, memory/CPU diagnostics, and Hot Reload.
public protocol DebugBackend: AnyObject, Sendable {
    func resolveAdapter(bundledDebuggerDir: String?, bundledHotReloadDir: String?) -> DebugAdapterResolution
    func listProcesses(dotnetOnly: Bool, searchQuery: String?) -> [LocalProcessInfo]

    func launch(_ request: DebugLaunchRequest) -> DebugStartResult
    func attach(_ request: DebugAttachRequest) -> DebugStartResult
    func restart(sessionID: UInt64) -> DebugStartResult
    func stop(sessionID: UInt64)
    func detach(sessionID: UInt64)
    func continueExecution(sessionID: UInt64)
    func pause(sessionID: UInt64)
    func stepInto(sessionID: UInt64)
    func stepOver(sessionID: UInt64)
    func stepOut(sessionID: UInt64)
    func runToLocation(sessionID: UInt64, canonicalPath: String, line: UInt32) -> DebugStartResult
    /// Resumes until execution returns to a caller frame (#1055).
    func runToFrame(sessionID: UInt64, frameID: Int64) -> DebugStartResult
    func listSessions() -> [DebugSessionSnapshot]
    func selectSession(sessionID: UInt64) -> DebugSessionSnapshot?

    func listBreakpoints(search: String?) -> [BreakpointRecord]
    /// `bufferText` is the editor text `line` counts in, or nil when the line
    /// is numbered for the running code (#837).
    func toggleSourceBreakpoint(path: String, line: UInt32, bufferText: String?) -> BreakpointUpdateEvent
    func upsertSourceBreakpoint(_ spec: SourceBreakpointSpec, bufferText: String?) -> BreakpointUpdateEvent
    func upsertFunctionBreakpoint(_ spec: FunctionBreakpointSpec) -> BreakpointUpdateEvent
    func setBreakpointEnabled(id: String, enabled: Bool) -> BreakpointUpdateEvent
    func setAllBreakpointsEnabled(enabled: Bool) -> BreakpointUpdateEvent
    func deleteBreakpoint(id: String) -> BreakpointUpdateEvent
    func deleteAllBreakpoints() -> BreakpointUpdateEvent

    func listExceptionRules(search: String?) -> [ExceptionRule]
    func exceptionCapabilities(sessionID: UInt64?) -> ExceptionCapabilities
    func setExceptionRule(
        exceptionType: String,
        breakWhenThrown: Bool,
        breakOnUserUnhandled: Bool
    ) -> [ExceptionRule]
    /// The rules, plus why the type was refused.
    func addCustomExceptionRule(exceptionType: String) -> (rules: [ExceptionRule], errorMessage: String?)
    func setExceptionCategory(category: String, breakWhenThrown: Bool, breakOnUserUnhandled: Bool) -> [ExceptionRule]
    func removeCustomExceptionRule(exceptionType: String) -> [ExceptionRule]
    func restoreDefaultExceptionRules() -> [ExceptionRule]

    func getThreads(sessionID: UInt64, stopGeneration: UInt64) -> [DebugThreadInfo]
    func getCallStack(
        sessionID: UInt64,
        stopGeneration: UInt64,
        threadID: Int64,
        justMyCode: Bool,
        showExternalCode: Bool
    ) -> [DebugStackFrame]
    /// The line of `bufferText` showing `line` of the running code (#1090).
    func editorLine(sessionID: UInt64, sourceFile: String, line: UInt32, bufferText: String) -> UInt32
    func getVariables(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        sourceFile: String?,
        pausedLine: UInt32?,
        sourceText: String?
    ) -> DebugVariablesSnapshot?
    func expandVariable(
        sessionID: UInt64,
        stopGeneration: UInt64,
        variablesReference: UInt64,
        ancestorRefs: [UInt64]
    ) -> [DebugVariableNode]
    func setVariable(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        parentVariablesReference: UInt64,
        name: String,
        value: String
    ) -> DebugVariableNode
    func getExceptionHelper(sessionID: UInt64, stopGeneration: UInt64) -> ExceptionHelperInfo?

    func listWatches(sessionID: UInt64?, stopGeneration: UInt64?, frameID: Int64?) -> [DebugWatchEntry]
    func addWatch(expression: String) -> [DebugWatchEntry]
    func updateWatch(id: String, expression: String) -> [DebugWatchEntry]
    func removeWatch(id: String) -> [DebugWatchEntry]
    func clearWatches() -> [DebugWatchEntry]
    func evaluateQuickWatch(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugEvaluateResult

    func evaluateHoverDatatip(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugEvaluateResult?
    func listPinnedDatatips(
        sessionID: UInt64?,
        stopGeneration: UInt64?,
        frameID: Int64?,
        currentFile: String?,
        currentMethod: String?
    ) -> [PinnedDataTipRecord]
    func pinDatatip(canonicalPath: String, line: UInt32, expression: String, method: String?) -> [PinnedDataTipRecord]
    func unpinDatatip(id: String) -> [PinnedDataTipRecord]
    func clearPinnedDatatips() -> [PinnedDataTipRecord]
    func updatePinnedDatatip(
        id: String,
        note: String?,
        offsetX: Double?,
        offsetY: Double?,
        collapsed: Bool?
    ) -> [PinnedDataTipRecord]

    func queryConsole(
        sessionID: UInt64,
        categories: [DebugConsoleCategory],
        search: String?
    ) -> [DebugConsoleEntry]
    /// Returns the last cleared sequence number, or 0 when there was nothing.
    func clearConsole(sessionID: UInt64) -> UInt64
    func evaluateImmediate(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugConsoleEntry
    func consoleHistory(sessionID: UInt64) -> [String]

    func historicalNavigationState(sessionID: UInt64) -> HistoricalNavigationState
    func listHistoricalSnapshots(sessionID: UInt64) -> [DebugHistoricalSnapshot]
    func stepBackward(sessionID: UInt64) -> DebugHistoricalSnapshot?
    func stepForward(sessionID: UInt64) -> DebugHistoricalSnapshot?
    func selectHistoricalSnapshot(sessionID: UInt64, snapshotID: UInt64) -> DebugHistoricalSnapshot?
    func returnToLive(sessionID: UInt64) -> HistoricalNavigationState
    func setHistoricalBudget(limit: UInt32)

    func queryTimelineEvents(
        sessionID: UInt64,
        categories: [DiagnosticEventCategory],
        search: String?,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?
    ) -> [DiagnosticTimelineEvent]
    func timelineEvictionInfo(sessionID: UInt64) -> DebugTimelineEvictionInfo
    func telemetrySamples(
        sessionID: UInt64,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?
    ) -> [DiagnosticTelemetrySample]
    func setTelemetryRecording(sessionID: UInt64, recording: Bool)
    func setCPUProfiling(sessionID: UInt64, enabled: Bool) -> Bool
    /// Why Make and Delete Object ID cannot be offered.
    func objectIDLimitation() -> String
    /// Nil for launches that are not web launches.
    func webLaunchState(sessionID: UInt64) -> DebugWebLaunchSnapshot?
    /// Runs the dev-certificate checks again; never call on the main thread.
    func recheckWebLaunchCertificate(sessionID: UInt64) -> DebugWebLaunchSnapshot?
    func applicationInput(sessionID: UInt64) -> ApplicationInputStatus
    /// Can wait on a full pipe; never call on the main thread.
    func sendApplicationInput(sessionID: UInt64, processGeneration: UInt64, line: String) -> ApplicationInputResult
    /// Reads the module and its PDB; never call on the main thread.
    func resolveCPUFrameSource(
        sessionID: UInt64,
        identity: CpuFrameSourceIdentity?,
        isExternalCode: Bool,
        isUnresolved: Bool
    ) -> CpuFrameSourceResolution
    func getCPUProfile(
        sessionID: UInt64,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?,
        justMyCode: Bool,
        showExternalCode: Bool
    ) -> CpuProfileSnapshot
    func takeMemorySnapshot(sessionID: UInt64) -> MemorySnapshotSummary
    func listMemorySnapshots(sessionID: UInt64) -> [MemorySnapshotSummary]
    func compareMemorySnapshots(
        sessionID: UInt64,
        snapshotID: UInt64,
        baselineSnapshotID: UInt64?,
        search: String?,
        hideSystemTypes: Bool
    ) -> MemorySnapshotComparison

    func applyHotReload(sessionID: UInt64, updatedFiles: [DebugEnvVar]) -> HotReloadApplyResult

    func subscribe(_ handler: @escaping @Sendable (DebugBackendEvent) -> Void) -> AnyObject
    func unsubscribe(_ token: AnyObject)

    /// Where every call except `subscribe`/`unsubscribe` runs.
    var callExecutor: any DebugCallExecutor { get }
}

public extension DebugBackend {
    func editorLine(sessionID: UInt64, sourceFile: String, line: UInt32, bufferText: String) -> UInt32 {
        line
    }

    var callExecutor: any DebugCallExecutor { InlineDebugCallExecutor() }

    /// Queries timeline events together with the retained-window eviction
    /// metadata used by Diagnostic Tools.
    func queryTimeline(
        sessionID: UInt64,
        categories: [DiagnosticEventCategory] = [],
        search: String? = nil,
        rangeStartMs: UInt64? = nil,
        rangeEndMs: UInt64? = nil
    ) -> DebugTimelineQueryResult {
        let events = queryTimelineEvents(
            sessionID: sessionID,
            categories: categories,
            search: search,
            rangeStartMs: rangeStartMs,
            rangeEndMs: rangeEndMs
        )
        let eviction = timelineEvictionInfo(sessionID: sessionID)
        return DebugTimelineQueryResult(
            events: events,
            evictedCount: eviction.evictedCount,
            retainedFromMs: eviction.retainedFromMs,
            outputEvictedCount: eviction.outputEvictedCount
        )
    }
}

/// Orders backend calls: calls in one lane run one at a time, in call order.
public enum DebugCallLane: Hashable, Sendable {
    /// Continue, step, run to cursor, history navigation and set variable.
    case control(UInt64)
    /// Threads, frames, variables, evaluation and diagnostics queries.
    case inspection(UInt64)
    /// Breakpoints, exception rules, watches, pins and session bookkeeping.
    case workspace
    /// Lifecycle, Pause, Stop and Detach never wait behind another call.
    case immediate
}

public protocol DebugCallExecutor: Sendable {
    /// Delay before a typed filter is applied.
    var filterDebounce: Duration { get }

    @MainActor
    func run<Value: Sendable>(
        _ lane: DebugCallLane,
        _ work: @escaping @Sendable () -> Value,
        then apply: @escaping @MainActor (Value) -> Void
    )
}

/// Runs everything immediately, for in-memory backends.
public struct InlineDebugCallExecutor: DebugCallExecutor {
    public var filterDebounce: Duration { .zero }

    public init() {}

    @MainActor
    public func run<Value: Sendable>(
        _ lane: DebugCallLane,
        _ work: @escaping @Sendable () -> Value,
        then apply: @escaping @MainActor (Value) -> Void
    ) {
        apply(work())
    }
}

/// Runs backend calls on dispatch queues and returns results on the main actor.
public final class QueuedDebugCallExecutor: DebugCallExecutor, @unchecked Sendable {
    public var filterDebounce: Duration { .milliseconds(150) }

    private let lock = NSLock()
    private var queues: [DebugCallLane: DispatchQueue] = [:]

    public init() {}

    private func queue(for lane: DebugCallLane) -> DispatchQueue {
        if lane == .immediate {
            return .global(qos: .userInitiated)
        }
        return lock.withLock {
            if let queue = queues[lane] {
                return queue
            }
            let queue = DispatchQueue(label: "ide.mink.debugger", qos: .userInitiated)
            queues[lane] = queue
            return queue
        }
    }

    @MainActor
    public func run<Value: Sendable>(
        _ lane: DebugCallLane,
        _ work: @escaping @Sendable () -> Value,
        then apply: @escaping @MainActor (Value) -> Void
    ) {
        queue(for: lane).async {
            let value = work()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { apply(value) }
            }
        }
    }
}

/// Live bridge from the shared `MinkRuntime.WorkspaceTools` handle and the
/// Rust event bus into the app-facing `DebugBackend` contract.
public final class LiveDebugBackend: DebugBackend, @unchecked Sendable {
    private final class SubscriptionToken: @unchecked Sendable {
        let id: UInt64

        init(id: UInt64) {
            self.id = id
        }
    }

    private let runtimeTools: MinkRuntime.WorkspaceTools
    private var tools: MinkRuntime.WorkspaceTools {
        assert(!Thread.isMainThread, "Debugger calls must not run on the main thread.")
        return runtimeTools
    }
    private let workspaceRoot: String
    private let eventService: EventService
    private let lock = NSLock()
    private var handlers: [UInt64: @Sendable (DebugBackendEvent) -> Void] = [:]
    private var nextHandlerID: UInt64 = 1
    private var subscription: EventService.Subscription?
    private var knownSessionIDs: Set<UInt64>

    public let callExecutor: any DebugCallExecutor = QueuedDebugCallExecutor()

    public init(
        tools: MinkRuntime.WorkspaceTools,
        workspaceRoot: String,
        eventService: EventService = EventService()
    ) {
        self.runtimeTools = tools
        self.workspaceRoot = workspaceRoot
        self.eventService = eventService
        self.knownSessionIDs = []
        self.subscription = eventService.subscribe { [weak self] event in
            self?.receive(event)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            for session in self.tools.debugListSessions() {
                self.recordSessionID(session.sessionId)
            }
        }
    }

    deinit {
        if let subscription {
            eventService.unsubscribe(subscription)
        }
    }

    // MARK: - Bundled resources

    /// Directory for bundled netcoredbg inside the app (`Contents/Resources/
    /// netcoredbg`) with the SwiftPM module bundle fallback for `swift run`.
    public static var bundledNetcoredbgDirectory: String? {
        let fileManager = FileManager.default
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("netcoredbg", isDirectory: true),
            Bundle.minkFeatures.resourceURL?.appendingPathComponent("netcoredbg", isDirectory: true),
        ]
        for case let directory? in candidates {
            let executable = directory.appendingPathComponent("netcoredbg")
            let windowsExecutable = directory.appendingPathComponent("netcoredbg.exe")
            if fileManager.isExecutableFile(atPath: executable.path)
                || fileManager.fileExists(atPath: windowsExecutable.path) {
                return directory.path
            }
        }
        return nil
    }

    /// Directory for bundled Hot Reload helpers inside the app with the SwiftPM
    /// module bundle fallback.
    public static var bundledHotReloadDirectory: String? {
        let fileManager = FileManager.default
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("hot-reload", isDirectory: true),
            Bundle.minkFeatures.resourceURL?.appendingPathComponent("hot-reload", isDirectory: true),
        ]
        for case let directory? in candidates {
            let delta = directory.appendingPathComponent("MinkHotReloadDelta.dll")
            if fileManager.fileExists(atPath: delta.path) {
                return directory.path
            }
        }
        return nil
    }

    // MARK: - Resolution and processes

    public func resolveAdapter(
        bundledDebuggerDir: String?,
        bundledHotReloadDir: String?
    ) -> DebugAdapterResolution {
        let raw = tools.debugResolveAdapter(
            bundledDebuggerDir: bundledDebuggerDir ?? Self.bundledNetcoredbgDirectory,
            bundledHotReloadDir: bundledHotReloadDir ?? Self.bundledHotReloadDirectory
        )
        return Self.convert(resolution: raw)
    }

    public func listProcesses(dotnetOnly: Bool, searchQuery: String?) -> [LocalProcessInfo] {
        tools.debugListProcesses(dotnetOnly: dotnetOnly, searchQuery: searchQuery)
            .map(Self.convert(process:))
    }

    // MARK: - Session lifecycle

    public func launch(_ request: DebugLaunchRequest) -> DebugStartResult {
        let raw = tools.debugLaunch(request: Self.convert(request: request))
        if let sessionID = raw.sessionId {
            recordSessionID(sessionID)
        }
        return Self.convert(startResult: raw)
    }

    public func attach(_ request: DebugAttachRequest) -> DebugStartResult {
        let raw = tools.debugAttach(request: Self.convert(request: request))
        if let sessionID = raw.sessionId {
            recordSessionID(sessionID)
        }
        return Self.convert(startResult: raw)
    }

    public func restart(sessionID: UInt64) -> DebugStartResult {
        let raw = tools.debugRestart(sessionId: sessionID)
        if let newID = raw.sessionId {
            recordSessionID(newID)
        }
        return Self.convert(startResult: raw)
    }

    public func stop(sessionID: UInt64) {
        tools.debugStop(sessionId: sessionID)
    }

    public func detach(sessionID: UInt64) {
        tools.debugDetach(sessionId: sessionID)
    }

    public func continueExecution(sessionID: UInt64) {
        tools.debugContinue(sessionId: sessionID)
    }

    public func pause(sessionID: UInt64) {
        tools.debugPause(sessionId: sessionID)
    }

    public func stepInto(sessionID: UInt64) {
        tools.debugStepInto(sessionId: sessionID)
    }

    public func stepOver(sessionID: UInt64) {
        tools.debugStepOver(sessionId: sessionID)
    }

    public func stepOut(sessionID: UInt64) {
        tools.debugStepOut(sessionId: sessionID)
    }

    public func runToFrame(sessionID: UInt64, frameID: Int64) -> DebugStartResult {
        Self.convert(startResult: tools.debugRunToFrame(sessionId: sessionID, frameId: frameID))
    }

    public func runToLocation(
        sessionID: UInt64,
        canonicalPath: String,
        line: UInt32
    ) -> DebugStartResult {
        Self.convert(startResult: tools.debugRunToLocation(
            sessionId: sessionID,
            canonicalPath: canonicalPath,
            line: line
        ))
    }

    public func listSessions() -> [DebugSessionSnapshot] {
        let raw = tools.debugListSessions()
        for snapshot in raw {
            recordSessionID(snapshot.sessionId)
        }
        return raw
    }

    public func selectSession(sessionID: UInt64) -> DebugSessionSnapshot? {
        let snapshot = tools.debugSelectSession(sessionId: sessionID)
        if let snapshot {
            recordSessionID(snapshot.sessionId)
        }
        return snapshot
    }

    // MARK: - Breakpoints

    public func listBreakpoints(search: String?) -> [BreakpointRecord] {
        tools.debugListBreakpoints(search: search)
    }

    public func toggleSourceBreakpoint(path: String, line: UInt32, bufferText: String?) -> BreakpointUpdateEvent {
        tools.debugToggleSourceBreakpoint(path: path, line: line, bufferText: bufferText)
    }

    public func upsertSourceBreakpoint(_ spec: SourceBreakpointSpec, bufferText: String?) -> BreakpointUpdateEvent {
        tools.debugUpsertSourceBreakpoint(spec: Self.convert(spec: spec), bufferText: bufferText)
    }

    public func editorLine(sessionID: UInt64, sourceFile: String, line: UInt32, bufferText: String) -> UInt32 {
        tools.debugEditorLine(sessionId: sessionID, sourceFile: sourceFile, line: line, bufferText: bufferText)
    }

    public func upsertFunctionBreakpoint(_ spec: FunctionBreakpointSpec) -> BreakpointUpdateEvent {
        tools.debugUpsertFunctionBreakpoint(spec: Self.convert(spec: spec))
    }

    public func setBreakpointEnabled(id: String, enabled: Bool) -> BreakpointUpdateEvent {
        tools.debugSetBreakpointEnabled(id: id, enabled: enabled)
    }

    public func setAllBreakpointsEnabled(enabled: Bool) -> BreakpointUpdateEvent {
        tools.debugSetAllBreakpointsEnabled(enabled: enabled)
    }

    public func deleteBreakpoint(id: String) -> BreakpointUpdateEvent {
        tools.debugDeleteBreakpoint(id: id)
    }

    public func deleteAllBreakpoints() -> BreakpointUpdateEvent {
        tools.debugDeleteAllBreakpoints()
    }

    // MARK: - Exception settings

    public func listExceptionRules(search: String?) -> [ExceptionRule] {
        tools.debugListExceptionRules(search: search).map(Self.convert(rule:))
    }

    public func exceptionCapabilities(sessionID: UInt64?) -> ExceptionCapabilities {
        Self.convert(capabilities: tools.debugExceptionCapabilities(sessionId: sessionID))
    }

    public func setExceptionRule(
        exceptionType: String,
        breakWhenThrown: Bool,
        breakOnUserUnhandled: Bool
    ) -> [ExceptionRule] {
        tools.debugSetExceptionRule(
            exceptionType: exceptionType,
            breakWhenThrown: breakWhenThrown,
            breakOnUserUnhandled: breakOnUserUnhandled
        ).map(Self.convert(rule:))
    }

    public func addCustomExceptionRule(exceptionType: String) -> (rules: [ExceptionRule], errorMessage: String?) {
        let result = tools.debugAddCustomExceptionRule(exceptionType: exceptionType)
        return (result.rules.map(Self.convert(rule:)), result.errorMessage)
    }

    public func setExceptionCategory(
        category: String,
        breakWhenThrown: Bool,
        breakOnUserUnhandled: Bool
    ) -> [ExceptionRule] {
        tools.debugSetExceptionCategory(
            category: category,
            breakWhenThrown: breakWhenThrown,
            breakOnUserUnhandled: breakOnUserUnhandled
        ).map(Self.convert(rule:))
    }

    public func removeCustomExceptionRule(exceptionType: String) -> [ExceptionRule] {
        tools.debugRemoveCustomExceptionRule(exceptionType: exceptionType).map(Self.convert(rule:))
    }

    public func restoreDefaultExceptionRules() -> [ExceptionRule] {
        tools.debugRestoreDefaultExceptionRules().map(Self.convert(rule:))
    }

    // MARK: - Inspection

    public func getThreads(sessionID: UInt64, stopGeneration: UInt64) -> [DebugThreadInfo] {
        tools.debugGetThreads(sessionId: sessionID, stopGeneration: stopGeneration)
            .map(Self.convert(thread:))
    }

    public func getCallStack(
        sessionID: UInt64,
        stopGeneration: UInt64,
        threadID: Int64,
        justMyCode: Bool,
        showExternalCode: Bool
    ) -> [DebugStackFrame] {
        tools.debugGetCallStack(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            threadId: threadID,
            justMyCode: justMyCode,
            showExternalCode: showExternalCode
        ).map(Self.convert(frame:))
    }

    public func getVariables(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        sourceFile: String?,
        pausedLine: UInt32?,
        sourceText: String?
    ) -> DebugVariablesSnapshot? {
        tools.debugGetVariables(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            frameId: frameID,
            sourceFile: sourceFile,
            pausedLine: pausedLine,
            sourceText: sourceText
        ).map(Self.convert(variables:))
    }

    public func expandVariable(
        sessionID: UInt64,
        stopGeneration: UInt64,
        variablesReference: UInt64,
        ancestorRefs: [UInt64]
    ) -> [DebugVariableNode] {
        tools.debugExpandVariable(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            variablesReference: variablesReference,
            ancestorRefs: ancestorRefs
        ).map(Self.convert(variable:))
    }

    public func setVariable(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        parentVariablesReference: UInt64,
        name: String,
        value: String
    ) -> DebugVariableNode {
        Self.convert(variable: tools.debugSetVariable(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            frameId: frameID,
            parentVariablesReference: parentVariablesReference,
            name: name,
            value: value
        ))
    }

    public func getExceptionHelper(
        sessionID: UInt64,
        stopGeneration: UInt64
    ) -> ExceptionHelperInfo? {
        tools.debugGetExceptionHelper(sessionId: sessionID, stopGeneration: stopGeneration)
    }

    // MARK: - Watches and DataTips

    public func listWatches(
        sessionID: UInt64?,
        stopGeneration: UInt64?,
        frameID: Int64?
    ) -> [DebugWatchEntry] {
        tools.debugListWatches(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            frameId: frameID
        ).map(Self.convert(watch:))
    }

    public func addWatch(expression: String) -> [DebugWatchEntry] {
        tools.debugAddWatch(expression: expression).map(Self.convert(watch:))
    }

    public func updateWatch(id: String, expression: String) -> [DebugWatchEntry] {
        tools.debugUpdateWatch(id: id, expression: expression).map(Self.convert(watch:))
    }

    public func removeWatch(id: String) -> [DebugWatchEntry] {
        tools.debugRemoveWatch(id: id).map(Self.convert(watch:))
    }

    public func clearWatches() -> [DebugWatchEntry] {
        tools.debugClearWatches().map(Self.convert(watch:))
    }

    public func evaluateQuickWatch(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugEvaluateResult {
        Self.convert(evaluate: tools.debugEvaluateQuickWatch(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            frameId: frameID,
            expression: expression
        ))
    }

    public func evaluateHoverDatatip(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugEvaluateResult? {
        tools.debugEvaluateHoverDatatip(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            frameId: frameID,
            expression: expression
        ).map(Self.convert(evaluate:))
    }

    public func listPinnedDatatips(
        sessionID: UInt64?,
        stopGeneration: UInt64?,
        frameID: Int64?,
        currentFile: String?,
        currentMethod: String?
    ) -> [PinnedDataTipRecord] {
        tools.debugListPinnedDatatips(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            frameId: frameID,
            currentFile: currentFile,
            currentMethod: currentMethod
        ).map(Self.convert(pinned:))
    }

    public func pinDatatip(
        canonicalPath: String,
        line: UInt32,
        expression: String,
        method: String?
    ) -> [PinnedDataTipRecord] {
        tools.debugPinDatatip(canonicalPath: canonicalPath, line: line, expression: expression, method: method)
            .map(Self.convert(pinned:))
    }

    public func unpinDatatip(id: String) -> [PinnedDataTipRecord] {
        tools.debugUnpinDatatip(id: id).map(Self.convert(pinned:))
    }

    public func clearPinnedDatatips() -> [PinnedDataTipRecord] {
        tools.debugClearPinnedDatatips().map(Self.convert(pinned:))
    }

    public func updatePinnedDatatip(
        id: String,
        note: String?,
        offsetX: Double?,
        offsetY: Double?,
        collapsed: Bool?
    ) -> [PinnedDataTipRecord] {
        tools.debugUpdatePinnedDatatip(
            id: id,
            note: note,
            offsetX: offsetX,
            offsetY: offsetY,
            collapsed: collapsed
        ).map(Self.convert(pinned:))
    }

    // MARK: - Debug Console

    public func queryConsole(
        sessionID: UInt64,
        categories: [DebugConsoleCategory],
        search: String?
    ) -> [DebugConsoleEntry] {
        tools.debugQueryConsole(
            sessionId: sessionID,
            categories: categories.map(Self.convert(category:)),
            search: search
        )
    }

    public func clearConsole(sessionID: UInt64) -> UInt64 {
        tools.debugClearConsole(sessionId: sessionID)
    }

    public func evaluateImmediate(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String
    ) -> DebugConsoleEntry {
        tools.debugEvaluateImmediate(
            sessionId: sessionID,
            stopGeneration: stopGeneration,
            frameId: frameID,
            expression: expression
        )
    }

    public func consoleHistory(sessionID: UInt64) -> [String] {
        tools.debugConsoleHistory(sessionId: sessionID)
    }

    // MARK: - Historical snapshots

    public func historicalNavigationState(sessionID: UInt64) -> HistoricalNavigationState {
        Self.convert(navigation: tools.debugHistoricalNavigationState(sessionId: sessionID))
    }

    public func listHistoricalSnapshots(sessionID: UInt64) -> [DebugHistoricalSnapshot] {
        tools.debugListHistoricalSnapshots(sessionId: sessionID).map(Self.convert(history:))
    }

    public func stepBackward(sessionID: UInt64) -> DebugHistoricalSnapshot? {
        tools.debugStepBackward(sessionId: sessionID).map(Self.convert(history:))
    }

    public func stepForward(sessionID: UInt64) -> DebugHistoricalSnapshot? {
        tools.debugStepForward(sessionId: sessionID).map(Self.convert(history:))
    }

    public func selectHistoricalSnapshot(
        sessionID: UInt64,
        snapshotID: UInt64
    ) -> DebugHistoricalSnapshot? {
        tools.debugSelectHistoricalSnapshot(sessionId: sessionID, snapshotId: snapshotID)
            .map(Self.convert(history:))
    }

    public func returnToLive(sessionID: UInt64) -> HistoricalNavigationState {
        Self.convert(navigation: tools.debugReturnToLive(sessionId: sessionID))
    }

    public func setHistoricalBudget(limit: UInt32) {
        tools.debugSetHistoricalBudget(limit: limit)
    }

    // MARK: - Diagnostic Tools

    public func queryTimelineEvents(
        sessionID: UInt64,
        categories: [DiagnosticEventCategory],
        search: String?,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?
    ) -> [DiagnosticTimelineEvent] {
        tools.debugQueryTimelineEvents(
            sessionId: sessionID,
            categories: categories.map(Self.convert(category:)),
            search: search,
            rangeStartMs: rangeStartMs,
            rangeEndMs: rangeEndMs
        )
    }

    public func timelineEvictionInfo(sessionID: UInt64) -> DebugTimelineEvictionInfo {
        let raw = tools.debugTimelineEvictionInfo(sessionId: sessionID)
        return DebugTimelineEvictionInfo(
            evictedCount: raw.evictedCount,
            retainedFromMs: raw.retainedFromMs,
            outputEvictedCount: raw.outputEvictedCount
        )
    }

    public func telemetrySamples(
        sessionID: UInt64,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?
    ) -> [DiagnosticTelemetrySample] {
        tools.debugGetTelemetrySamples(
            sessionId: sessionID,
            rangeStartMs: rangeStartMs,
            rangeEndMs: rangeEndMs
        )
    }

    public func setTelemetryRecording(sessionID: UInt64, recording: Bool) {
        tools.debugSetTelemetryRecording(sessionId: sessionID, recording: recording)
    }

    public func setCPUProfiling(sessionID: UInt64, enabled: Bool) -> Bool {
        tools.debugSetCpuProfiling(sessionId: sessionID, enabled: enabled)
    }

    public func resolveCPUFrameSource(
        sessionID: UInt64,
        identity: CpuFrameSourceIdentity?,
        isExternalCode: Bool,
        isUnresolved: Bool
    ) -> CpuFrameSourceResolution {
        tools.debugResolveCpuFrameSource(
            sessionId: sessionID,
            identity: identity,
            isExternalCode: isExternalCode,
            isUnresolved: isUnresolved
        )
    }

    public func applicationInput(sessionID: UInt64) -> ApplicationInputStatus {
        tools.debugApplicationInput(sessionId: sessionID)
    }

    public func sendApplicationInput(
        sessionID: UInt64,
        processGeneration: UInt64,
        line: String
    ) -> ApplicationInputResult {
        tools.debugSendInput(sessionId: sessionID, processGeneration: processGeneration, line: line)
    }

    public func webLaunchState(sessionID: UInt64) -> DebugWebLaunchSnapshot? {
        tools.debugGetWebLaunchState(sessionId: sessionID)
    }

    public func recheckWebLaunchCertificate(sessionID: UInt64) -> DebugWebLaunchSnapshot? {
        tools.debugRecheckWebLaunchCertificate(sessionId: sessionID)
    }

    public func objectIDLimitation() -> String {
        tools.debugObjectIdLimitation()
    }

    public func getCPUProfile(
        sessionID: UInt64,
        rangeStartMs: UInt64?,
        rangeEndMs: UInt64?,
        justMyCode: Bool,
        showExternalCode: Bool
    ) -> CpuProfileSnapshot {
        Self.convert(profile: tools.debugGetCpuProfile(
            sessionId: sessionID,
            rangeStartMs: rangeStartMs,
            rangeEndMs: rangeEndMs,
            justMyCode: justMyCode,
            showExternalCode: showExternalCode
        ))
    }

    public func takeMemorySnapshot(sessionID: UInt64) -> MemorySnapshotSummary {
        Self.convert(memorySummary: tools.debugTakeMemorySnapshot(sessionId: sessionID))
    }

    public func listMemorySnapshots(sessionID: UInt64) -> [MemorySnapshotSummary] {
        tools.debugListMemorySnapshots(sessionId: sessionID).map(Self.convert(memorySummary:))
    }

    public func compareMemorySnapshots(
        sessionID: UInt64,
        snapshotID: UInt64,
        baselineSnapshotID: UInt64?,
        search: String?,
        hideSystemTypes: Bool
    ) -> MemorySnapshotComparison {
        Self.convert(memoryComparison: tools.debugCompareMemorySnapshots(
            sessionId: sessionID,
            snapshotId: snapshotID,
            baselineSnapshotId: baselineSnapshotID,
            search: search,
            hideSystemTypes: hideSystemTypes
        ))
    }

    // MARK: - Hot Reload

    public func applyHotReload(
        sessionID: UInt64,
        updatedFiles: [DebugEnvVar]
    ) -> HotReloadApplyResult {
        tools.debugApplyHotReload(
            sessionId: sessionID,
            updatedFiles: updatedFiles.map { MinkRuntime.DebugEnvVar(key: $0.key, value: $0.value) }
        )
    }

    // MARK: - Events

    public func subscribe(
        _ handler: @escaping @Sendable (DebugBackendEvent) -> Void
    ) -> AnyObject {
        lock.withLock {
            let id = nextHandlerID
            nextHandlerID += 1
            handlers[id] = handler
            return SubscriptionToken(id: id)
        }
    }

    public func unsubscribe(_ token: AnyObject) {
        guard let token = token as? SubscriptionToken else { return }
        _ = lock.withLock { handlers.removeValue(forKey: token.id) }
    }

    private func recordSessionID(_ sessionID: UInt64) {
        lock.withLock { _ = knownSessionIDs.insert(sessionID) }
    }

    private func ownsSession(_ sessionID: UInt64) -> Bool {
        lock.withLock { knownSessionIDs.contains(sessionID) }
    }

    private func receive(_ event: BackendEvent) {
        switch event {
        case let .debugSessionUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            recordSessionID(payload.sessionId)
            deliver(.sessionUpdated(payload))
        case let .debugSessionEvicted(payload):
            guard lock.withLock({ knownSessionIDs.remove(payload.sessionId) != nil }) else { return }
            deliver(.sessionEvicted(sessionID: payload.sessionId))
        case let .debugHistoricalSnapshotRecorded(payload):
            guard ownsSession(payload.sessionId) else { return }
            deliver(.historicalSnapshotRecorded(
                sessionID: payload.sessionId,
                snapshotID: payload.snapshotId,
                timelineEventID: payload.timelineEventId,
                navigation: Self.convert(navigation: payload.navigationState)
            ))
        case let .debugBreakpointsUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.breakpointsUpdated(payload))
        case let .debugConsoleBatchAppended(payload):
            guard ownsSession(payload.sessionId) else { return }
            deliver(.consoleBatchAppended(
                sessionID: payload.sessionId, entries: payload.entries, evictedCount: payload.evictedCount
            ))
        case let .debugExceptionPaused(payload):
            guard ownsSession(payload.sessionId) else { return }
            deliver(.exceptionPaused(payload))
        case let .debugTimelineBatchAppended(payload):
            guard ownsSession(payload.sessionId) else { return }
            deliver(.timelineBatchAppended(
                sessionID: payload.sessionId,
                entries: payload.entries,
                evictedCount: payload.evictedCount,
                outputEvictedCount: payload.outputEvictedCount
            ))
        case let .debugTelemetrySampled(payload):
            guard ownsSession(payload.sessionId) else { return }
            deliver(.telemetrySampled(payload))
        case let .debugHotReloadUpdated(payload):
            guard ownsSession(payload.sessionId) else { return }
            deliver(.hotReloadUpdated(payload))
        case let .debugWebLaunchUpdated(payload):
            guard ownsSession(payload.sessionId) else { return }
            deliver(.webLaunchUpdated(payload))
        default:
            break
        }
    }

    private func deliver(_ event: DebugBackendEvent) {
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

    // MARK: - App -> backend conversions

    private static func convert(request: DebugLaunchRequest) -> MinkRuntime.DebugLaunchRequest {
        MinkRuntime.DebugLaunchRequest(
            projectPath: request.projectPath,
            targetPath: request.targetPath,
            programPath: request.programPath,
            workingDir: request.workingDir,
            args: request.args,
            env: request.env.map { MinkRuntime.DebugEnvVar(key: $0.key, value: $0.value) },
            configuration: request.configuration,
            framework: request.framework,
            profileName: request.profileName,
            stopAtEntry: request.stopAtEntry,
            justMyCode: request.justMyCode,
            stepOverPropertiesAndOperators: request.stepOverPropertiesAndOperators,
            hotReloadEnabled: request.hotReloadEnabled,
            diagnosticToolsEnabled: request.diagnosticToolsEnabled,
            bundledDebuggerDir: request.bundledDebuggerDir ?? bundledNetcoredbgDirectory,
            bundledHotReloadDir: request.bundledHotReloadDir ?? bundledHotReloadDirectory,
            applicationInput: request.applicationInput,
            applicationUrl: request.applicationUrl,
            launchBrowser: request.launchBrowser,
            launchUrl: request.launchUrl
        )
    }

    private static func convert(request: DebugAttachRequest) -> MinkRuntime.DebugAttachRequest {
        MinkRuntime.DebugAttachRequest(
            pid: request.pid,
            processName: request.processName,
            justMyCode: request.justMyCode,
            stepOverPropertiesAndOperators: request.stepOverPropertiesAndOperators,
            diagnosticToolsEnabled: request.diagnosticToolsEnabled,
            bundledDebuggerDir: request.bundledDebuggerDir ?? bundledNetcoredbgDirectory
        )
    }

    private static func convert(spec: SourceBreakpointSpec) -> MinkRuntime.SourceBreakpointSpec {
        MinkRuntime.SourceBreakpointSpec(
            id: spec.id,
            canonicalPath: spec.canonicalPath,
            requestedLine: spec.requestedLine,
            enabled: spec.enabled,
            condition: spec.condition,
            hitCountOperator: spec.hitCountOperator,
            hitCountValue: spec.hitCountValue
        )
    }

    private static func convert(spec: FunctionBreakpointSpec) -> MinkRuntime.FunctionBreakpointSpec {
        MinkRuntime.FunctionBreakpointSpec(
            id: spec.id,
            functionName: spec.functionName,
            enabled: spec.enabled,
            condition: spec.condition
        )
    }

    private static func convert(category: DebugConsoleCategory) -> MinkRuntime.DebugConsoleCategory {
        category
    }

    private static func convert(category: DiagnosticEventCategory) -> MinkRuntime.DiagnosticEventCategory {
        category
    }

    // MARK: - Backend -> app conversions

    private static func convert(resolution: MinkRuntime.DebugAdapterResolution) -> DebugAdapterResolution {
        DebugAdapterResolution(
            available: resolution.available,
            programPath: resolution.programPath,
            source: resolution.source,
            version: resolution.version,
            hotReloadDir: resolution.hotReloadDir,
            state: resolution.state,
            message: resolution.message
        )
    }

    private static func convert(process: MinkRuntime.LocalProcessInfo) -> LocalProcessInfo {
        LocalProcessInfo(
            pid: process.pid,
            name: process.name,
            commandLine: process.commandLine,
            architecture: process.architecture,
            isDotnet: process.isDotnet,
            diagnosticSocketPath: process.diagnosticSocketPath,
            user: process.user
        )
    }

    private static func convert(startResult: MinkRuntime.DebugStartResult) -> DebugStartResult {
        DebugStartResult(
            started: startResult.started,
            sessionID: startResult.sessionId,
            errorState: startResult.errorState,
            message: startResult.message
        )
    }




    private static func convert(rule: MinkRuntime.ExceptionRule) -> ExceptionRule {
        ExceptionRule(
            exceptionType: rule.exceptionType,
            category: rule.category,
            breakWhenThrown: rule.breakWhenThrown,
            breakOnUserUnhandled: rule.breakOnUserUnhandled,
            isCustom: rule.isCustom
        )
    }

    private static func convert(
        capabilities: MinkRuntime.ExceptionCapabilities
    ) -> ExceptionCapabilities {
        ExceptionCapabilities(
            supportsThrown: capabilities.supportsThrown,
            supportsUserUnhandled: capabilities.supportsUserUnhandled,
            supportsPerTypeFilters: capabilities.supportsPerTypeFilters,
            explanation: capabilities.explanation,
            isKnown: capabilities.isKnown
        )
    }

    private static func convert(thread: MinkRuntime.DebugThreadInfo) -> DebugThreadInfo {
        DebugThreadInfo(
            id: thread.id,
            name: thread.name,
            topFrameLocation: thread.topFrameLocation,
            isActive: thread.isActive
        )
    }

    private static func convert(frame: MinkRuntime.DebugStackFrame) -> DebugStackFrame {
        DebugStackFrame(
            stopGeneration: frame.stopGeneration,
            threadID: frame.threadId,
            frameID: frame.frameId,
            moduleName: frame.moduleName,
            methodSignature: frame.methodSignature,
            sourceFile: frame.sourceFile,
            sourceLine: frame.sourceLine,
            sourceColumn: frame.sourceColumn,
            isExternalCode: frame.isExternalCode,
            hasSource: frame.hasSource,
            collapsedFrameCount: frame.collapsedFrameCount
        )
    }

    private static func convert(variable: MinkRuntime.DebugVariableNode) -> DebugVariableNode {
        DebugVariableNode(
            id: variable.id,
            name: variable.name,
            value: variable.value,
            typeName: variable.typeName,
            evaluateName: variable.evaluateName,
            variablesReference: variable.variablesReference,
            hasChildren: variable.hasChildren,
            changed: variable.changed,
            errorMessage: variable.errorMessage,
            canSetValue: variable.canSetValue
        )
    }

    private static func convert(
        variables: MinkRuntime.DebugVariablesSnapshot
    ) -> DebugVariablesSnapshot {
        DebugVariablesSnapshot(
            sessionID: variables.sessionId,
            stopGeneration: variables.stopGeneration,
            frameID: variables.frameId,
            locals: variables.locals.map(convert(variable:)),
            autos: variables.autos.map(convert(variable:))
        )
    }

    private static func convert(watch: MinkRuntime.DebugWatchEntry) -> DebugWatchEntry {
        DebugWatchEntry(
            id: watch.id,
            expression: watch.expression,
            value: watch.value,
            typeName: watch.typeName,
            variablesReference: watch.variablesReference,
            hasChildren: watch.hasChildren,
            changed: watch.changed,
            isStale: watch.isStale,
            errorMessage: watch.errorMessage
        )
    }

    private static func convert(evaluate: MinkRuntime.DebugEvaluateResult) -> DebugEvaluateResult {
        DebugEvaluateResult(
            sessionID: evaluate.sessionId,
            stopGeneration: evaluate.stopGeneration,
            frameID: evaluate.frameId,
            expression: evaluate.expression,
            value: evaluate.value,
            typeName: evaluate.typeName,
            variablesReference: evaluate.variablesReference,
            hasChildren: evaluate.hasChildren,
            errorMessage: evaluate.errorMessage
        )
    }

    private static func convert(pinned: MinkRuntime.PinnedDataTipRecord) -> PinnedDataTipRecord {
        PinnedDataTipRecord(
            id: pinned.id,
            canonicalPath: pinned.canonicalPath,
            line: pinned.line,
            expression: pinned.expression,
            note: pinned.note,
            offsetX: pinned.offsetX,
            offsetY: pinned.offsetY,
            collapsed: pinned.collapsed,
            value: pinned.value,
            typeName: pinned.typeName,
            variablesReference: pinned.variablesReference,
            hasChildren: pinned.hasChildren,
            changed: pinned.changed,
            isAvailable: pinned.isAvailable,
            errorMessage: pinned.errorMessage
        )
    }

    private static func convert(
        history: MinkRuntime.DebugHistoricalSnapshot
    ) -> DebugHistoricalSnapshot {
        DebugHistoricalSnapshot(
            snapshotID: history.snapshotId,
            sessionID: history.sessionId,
            stopGeneration: history.stopGeneration,
            timestampMs: history.timestampMs,
            reason: history.reason,
            sourceFile: history.sourceFile,
            sourceLine: history.sourceLine,
            elapsedMs: history.elapsedMs,
            activeThreadID: history.activeThreadId,
            frames: history.frames.map(convert(frame:)),
            locals: history.locals.map(convert(variable:)),
            autos: history.autos.map(convert(variable:))
        )
    }

    private static func convert(
        navigation: MinkRuntime.HistoricalNavigationState
    ) -> HistoricalNavigationState {
        HistoricalNavigationState(
            activeSnapshotIndex: navigation.activeSnapshotIndex,
            totalSnapshots: navigation.totalSnapshots,
            evictedCount: navigation.evictedCount,
            liveReverseExecutionSupported: navigation.liveReverseExecutionSupported,
            liveReverseExplanation: navigation.liveReverseExplanation
        )
    }

    private static func convert(node: MinkRuntime.CpuProfileNode) -> CpuProfileNode {
        CpuProfileNode(
            id: node.id,
            functionName: node.functionName,
            moduleName: node.moduleName,
            totalCpuMs: node.totalCpuMs,
            totalCpuPercent: node.totalCpuPercent,
            selfCpuMs: node.selfCpuMs,
            selfCpuPercent: node.selfCpuPercent,
            isExternalCode: node.isExternalCode,
            isUnresolved: node.isUnresolved,
            sourceFile: node.sourceFile,
            sourceLine: node.sourceLine,
            sourceIdentity: node.sourceIdentity,
            children: node.children.map(convert(node:))
        )
    }

    private static func convert(profile: MinkRuntime.CpuProfileSnapshot) -> CpuProfileSnapshot {
        CpuProfileSnapshot(
            sessionID: profile.sessionId,
            isRecording: profile.isRecording,
            rangeStartMs: profile.rangeStartMs,
            rangeEndMs: profile.rangeEndMs,
            totalSamples: profile.totalSamples,
            sessionSampleCount: profile.sessionSampleCount,
            hotPaths: profile.hotPaths.map(convert(node:)),
            callTree: profile.callTree.map(convert(node:))
        )
    }

    private static func convert(row: MinkRuntime.MemoryHeapTypeRow) -> MemoryHeapTypeRow {
        MemoryHeapTypeRow(
            typeName: row.typeName,
            count: row.count,
            shallowSizeBytes: row.shallowSizeBytes,
            inclusiveSizeBytes: row.inclusiveSizeBytes,
            inclusiveIsPartial: row.inclusiveIsPartial,
            countDiff: row.countDiff,
            sizeDiff: row.sizeDiff,
            isNewType: row.isNewType,
            isSystemType: row.isSystemType,
            pathsToRoot: row.pathsToRoot
        )
    }

    private static func convert(
        memorySummary: MinkRuntime.MemorySnapshotSummary
    ) -> MemorySnapshotSummary {
        MemorySnapshotSummary(
            snapshotID: memorySummary.snapshotId,
            sessionID: memorySummary.sessionId,
            timestampMs: memorySummary.timestampMs,
            relativeMs: memorySummary.relativeMs,
            totalObjects: memorySummary.totalObjects,
            totalHeapBytes: memorySummary.totalHeapBytes,
            objectsDiff: memorySummary.objectsDiff,
            heapBytesDiff: memorySummary.heapBytesDiff,
            status: memorySummary.status,
            errorMessage: memorySummary.errorMessage,
            removedSnapshotID: memorySummary.removedSnapshotId
        )
    }

    private static func convert(
        memoryComparison: MinkRuntime.MemorySnapshotComparison
    ) -> MemorySnapshotComparison {
        MemorySnapshotComparison(
            sessionID: memoryComparison.sessionId,
            snapshotID: memoryComparison.snapshotId,
            baselineSnapshotID: memoryComparison.baselineSnapshotId,
            rows: memoryComparison.rows.map(convert(row:)),
            errorMessage: memoryComparison.errorMessage
        )
    }
}
