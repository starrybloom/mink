import Accessibility
import Foundation
import Observation

/// Owns the native debugger workbench state for one workspace visit
/// (Milestone #19): adapter/session lifecycle, multi-session isolation,
/// execution control, breakpoints, exception settings/helper, inspection,
/// watches, DataTips, Debug Console/Immediate, PerfTips, Diagnostic Tools,
/// Hot Reload, historical snapshots and AI debugging context previews.
@Observable
@MainActor
public final class DebugController {
    public static let defaultHistoricalSnapshotLimit: Int = 64
    public static let historicalSnapshotLimitRange: ClosedRange<Int> = 8...256

    public enum DiagnosticToolsTab: String, CaseIterable, Sendable, Equatable, Hashable, Identifiable {
        case events
        case cpuUsage
        case memoryUsage

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .events: return "Events"
            case .cpuUsage: return "CPU Usage"
            case .memoryUsage: return "Memory Usage"
            }
        }
    }

    // MARK: - Shell callbacks

    @ObservationIgnored public var onOpenLocation: ((String, UInt32, UInt32?) -> Void)?
    @ObservationIgnored public var onRequestAgentHandoff: ((DebugAIContextPreview) -> Void)?
    @ObservationIgnored public var onRequestDiagnosticTools: ((UInt64) -> Void)?
    @ObservationIgnored public var onRequestBuildForLaunch: ((String, String, String?, @escaping @MainActor (Bool, String?) -> Void) -> Void)?
    @ObservationIgnored public var onCancelBuildForLaunch: (() -> Void)?
    @ObservationIgnored public var onRequestStartDebugging: ((Bool) -> Void)?
    @ObservationIgnored public var onResolveLaunchProgramPath: ((DebugLaunchRequest) -> String?)?
    @ObservationIgnored public var onRunStateChanged: ((DebugSessionStage?) -> Void)?
    /// Nil permits disk fallback; an open empty buffer must return an empty string.
    @ObservationIgnored public var sourceTextForFile: (@MainActor (String) -> String?)?

    // MARK: - Preferences mirrored from DesktopPreferences

    public var justMyCode: Bool = true
    public var stepOverPropertiesAndOperators: Bool = true
    public var hotReloadOnFileSave: Bool = false
    public var diagnosticToolsEnabled: Bool = true
    public var historicalSnapshotLimit: Int = DebugController.defaultHistoricalSnapshotLimit {
        didSet {
            guard oldValue != historicalSnapshotLimit else { return }
            let clamped = Self.clampHistoricalSnapshotLimit(historicalSnapshotLimit)
            if clamped != historicalSnapshotLimit {
                historicalSnapshotLimit = clamped
                return
            }
            backend?.setHistoricalBudget(limit: UInt32(clamped))
        }
    }
    public var defaultLaunchRequest: DebugLaunchRequest?

    @discardableResult
    public func setHistoricalSnapshotLimit(_ limit: Int) -> Bool {
        guard Self.historicalSnapshotLimitRange.contains(limit) else { return false }
        historicalSnapshotLimit = limit
        return true
    }

    // MARK: - Backend & sessions

    public private(set) var adapterResolution: DebugAdapterResolution?
    public private(set) var sessions: [DebugSessionSnapshot] = []
    public private(set) var activeSessionID: UInt64?
    public private(set) var lastErrorMessage: String?
    public private(set) var isLaunchingSession: Bool = false
    private var isStoppingLaunch = false
    private var isAttachingSession = false
    private var stopRequestedSessionIDs: Set<UInt64> = []
    private var detachRequestedSessionIDs: Set<UInt64> = []
    @ObservationIgnored private var launchGeneration: UInt64 = 0
    @ObservationIgnored private var launchExistingSessionIDs: Set<UInt64> = []
    /// Explicitly presented debugger-unavailable diagnostic sheet (#116).
    public var isUnavailableDiagnosticOpen: Bool = false

    /// True while a debugger backend is bound to the current workspace visit.
    public var isBackendAttached: Bool { backend != nil }

    /// Non-terminal sessions eligible for Active Sessions UI and session switching.
    public var liveSessions: [DebugSessionSnapshot] {
        sessions.filter { !$0.stage.isTerminal }
    }

    /// True while a launch is in flight or the active session has not terminated.
    public var hasLiveSession: Bool {
        isLaunchingSession || isLaunchHookPending || (activeSession.map { !$0.stage.isTerminal } ?? false)
    }

    public var activeSession: DebugSessionSnapshot? {
        guard let activeSessionID else { return nil }
        return sessions.first { $0.sessionId == activeSessionID }
    }

    public func canStopSession(sessionID: UInt64) -> Bool {
        guard let session = sessions.first(where: { $0.sessionId == sessionID }),
              session.ownership == .launched, !session.stage.isTerminal, session.stage != .stopping else { return false }
        return !stopRequestedSessionIDs.contains(sessionID)
    }

    public var canStopDebugging: Bool {
        if let session = activeSession, !session.stage.isTerminal {
            return canStopSession(sessionID: session.sessionId)
        }
        return !isStoppingLaunch && !isAttachingSession && (isLaunchingSession || isLaunchHookPending)
    }

    public var canRestartDebugging: Bool {
        guard !isLaunchingSession, !isLaunchHookPending, !isStoppingLaunch,
              let session = activeSession, session.ownership == .launched, !session.stage.isTerminal else { return false }
        return toolbarDisplayState != .starting && toolbarDisplayState != .stepping && toolbarDisplayState != .stopping
    }

    public var canContinueDebugging: Bool {
        !isLaunchingSession && !isLaunchHookPending && !isStoppingLaunch
            && !isHistoricalMode && activeSession?.stage == .paused && toolbarDisplayState == .paused
    }

    public var toolbarDisplayState: DebugToolbarDisplayState {
        if isStoppingLaunch { return .stopping }
        if let session = activeSession, !session.stage.isTerminal,
           stopRequestedSessionIDs.contains(session.sessionId) { return .stopping }
        if isLaunchHookPending { return .starting }
        if isHistoricalMode { return .historical }
        if isLaunchingSession && (activeSession == nil || activeSession?.stage.isTerminal == true) {
            return .starting
        }
        guard let session = activeSession else { return .unavailable }
        let command = effectiveInFlightCommand(for: session)
        switch session.stage {
        case .starting:
            return .starting
        case .stopping:
            return .stopping
        case .paused:
            if let command, Self.isStepCommand(command) { return .stepping }
            if command != nil { return .running }
            return .paused
        case .running:
            if let command, Self.isStepCommand(command) { return .stepping }
            if session.ownership == .attached { return .attached }
            return .running
        case .ready:
            if let command, Self.isStepCommand(command) { return .stepping }
            return session.ownership == .attached ? .attached : .starting
        case .exited, .failed:
            return .unavailable
        }
    }

    public func dismissLastError() {
        lastErrorMessage = nil
    }

    public func requestStartDebugging(stopAtEntry: Bool = false) {
        if let onRequestStartDebugging {
            onRequestStartDebugging(stopAtEntry)
        } else {
            _ = startDebugging(stopAtEntry: stopAtEntry)
        }
    }

    // MARK: - Attach to Process (#117)

    public private(set) var isAttachDialogOpen: Bool = false
    public private(set) var processList: [LocalProcessInfo] = []
    public var processFilterDotNetOnly: Bool = true
    public var processSearchQuery: String = ""
    public private(set) var attachErrorMessage: String?

    public var filteredProcesses: [LocalProcessInfo] {
        let query = processSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return processList.filter { process in
            if processFilterDotNetOnly && !process.isDotnet { return false }
            if query.isEmpty { return true }
            return process.name.localizedCaseInsensitiveContains(query)
                || process.commandLine.localizedCaseInsensitiveContains(query)
                || String(process.pid).contains(query)
                || process.architecture.localizedCaseInsensitiveContains(query)
        }
    }

    // MARK: - Breakpoints (#118–#120, #821, #822)

    /// Saved breakpoints with the active session's binding applied.
    public var breakpoints: [SessionBreakpoint] {
        let session = activeSession.flatMap { $0.stage.isTerminal ? nil : $0.sessionId }
        var bindings: [String: BreakpointBinding] = [:]
        for binding in breakpointBindings where binding.sessionId == session {
            bindings[binding.breakpointId] = binding
        }
        return breakpointDefinitions.map {
            SessionBreakpoint(definition: $0, binding: bindings[$0.id], sessionID: session)
        }
    }
    private var breakpointDefinitions: [BreakpointRecord] = []
    private var breakpointBindings: [BreakpointBinding] = []
    public var breakpointsSearchQuery: String = ""
    public private(set) var breakpointWarningMessage: String?

    public var filteredBreakpoints: [SessionBreakpoint] {
        let query = breakpointsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return breakpoints }
        return breakpoints.filter { record in
            (record.canonicalPath ?? "").localizedCaseInsensitiveContains(query)
                || (record.functionName ?? "").localizedCaseInsensitiveContains(query)
                || (record.condition ?? "").localizedCaseInsensitiveContains(query)
                || record.requestedLine.map { String($0).contains(query) } ?? false
                || record.boundLine.map { String($0).contains(query) } ?? false
                || record.verificationMessage?.localizedCaseInsensitiveContains(query) == true
        }
    }

    public private(set) var editingBreakpointID: String?
    public private(set) var editingBreakpointLocation: (filePath: String, line: UInt32)?
    public var editingCondition: String = ""
    public var editingHitCountOperator: DebugHitCountOperator?
    public var editingHitCountValueText: String = ""
    public private(set) var editingBreakpointError: String?

    public private(set) var isNewFunctionBreakpointOpen: Bool = false
    public var newFunctionBreakpointName: String = ""
    public var newFunctionBreakpointCondition: String = ""
    public private(set) var newFunctionBreakpointError: String?

    // MARK: - Exceptions (#121, #819)

    public private(set) var exceptionRules: [ExceptionRule] = []
    public private(set) var exceptionCapabilities: ExceptionCapabilities?
    public var exceptionSearchQuery: String = ""

    public var filteredExceptionRules: [ExceptionRule] {
        let query = exceptionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return exceptionRules }
        return exceptionRules.filter {
            $0.exceptionType.localizedCaseInsensitiveContains(query)
                || $0.category.localizedCaseInsensitiveContains(query)
        }
    }

    public private(set) var activeExceptionHelper: ExceptionHelperInfo?
    public var selectedInnerExceptionIndex: Int?

    // MARK: - Threads, call stack, variables, watches (#123–#125)

    public private(set) var threads: [DebugThreadInfo] = []
    public private(set) var selectedThreadID: Int64?
    public private(set) var callStack: [DebugStackFrame] = []
    public private(set) var selectedFrameID: Int64?
    public var showExternalCode: Bool = false {
        didSet {
            guard oldValue != showExternalCode,
                  !isResettingState,
                  backend != nil,
                  let session = activeSession,
                  !isHistoricalMode,
                  session.stage == .paused else { return }
            refreshCallStackPreservingSelection()
        }
    }

    public var activeExecutionFrame: DebugStackFrame? {
        guard let session = activeSession else { return callStack.first }
        if let activeFrameID = session.activeFrameId,
           let match = callStack.first(where: { $0.frameID == activeFrameID }) {
            return match
        }
        return callStack.first
    }

    private var selectedFrame: DebugStackFrame? {
        guard let selectedFrameID else { return activeExecutionFrame }
        return callStack.first { $0.frameID == selectedFrameID }
    }

    /// Non-top caller frame selected for inspection; nil when the live top
    /// execution frame is selected.
    public var selectedCallerFrame: DebugStackFrame? {
        guard let selected = selectedFrame else { return nil }
        guard let activeExecutionFrame else { return selected }
        guard selected.frameID == activeExecutionFrame.frameID,
              selected.threadID == activeExecutionFrame.threadID else {
            return selected
        }
        return nil
    }

    public private(set) var locals: [DebugVariableNode] = []
    public private(set) var autos: [DebugVariableNode] = []
    public private(set) var expandedVariableChildren: [UInt64: [DebugVariableNode]] = [:]
    public private(set) var expandingVariableRefs: Set<UInt64> = []
    public private(set) var variableExpansionErrors: [UInt64: String] = [:]
    public var setVariableError: String?

    public var hexadecimalDisplay: Bool = false
    public private(set) var activeVisualizerRequest: DebugVisualizerRequest?

    public private(set) var watches: [DebugWatchEntry] = []
    public private(set) var isQuickWatchOpen: Bool = false
    public var quickWatchExpression: String = ""
    public private(set) var quickWatchResult: DebugEvaluateResult?

    // MARK: - DataTips (#242, #823)

    public private(set) var activeHoverDataTip: DebugEvaluateResult?
    public private(set) var hoverDataTipAnchor: (filePath: String, line: UInt32)?
    public private(set) var pinnedDataTips: [PinnedDataTipRecord] = []

    // MARK: - Debug Console & Immediate (#824)

    public private(set) var consoleEntries: [DebugConsoleEntry] = []
    public var consoleCategoryFilters: Set<DebugConsoleCategory> = []
    public var consoleSearchQuery: String = ""

    public var filteredConsoleEntries: [DebugConsoleEntry] {
        let query = consoleSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return consoleEntries.filter { entry in
            if !consoleCategoryFilters.isEmpty && !consoleCategoryFilters.contains(entry.category) {
                return false
            }
            if query.isEmpty { return true }
            return entry.message.localizedCaseInsensitiveContains(query)
                || entry.categoryLabel.localizedCaseInsensitiveContains(query)
        }
    }

    public var immediateInput: String = ""
    public private(set) var immediateHistoryIndex: Int?
    public private(set) var immediatePromptError: String?
    public private(set) var immediateHistory: [String] = []

    public var isImmediatePromptEnabled: Bool {
        guard !isHistoricalMode, let session = activeSession else { return false }
        return session.stage == .paused
    }

    // MARK: - PerfTips (#253)

    public private(set) var activePerfTipElapsedMs: UInt64?
    public private(set) var perfTipIntervalMessage: String?
    @ObservationIgnored private var timeRangeSessionID: UInt64?

    // MARK: - Diagnostic Tools (#248, #250–#252)

    public var activeDiagnosticTab: DiagnosticToolsTab = .events
    public private(set) var timelineEvents: [DiagnosticTimelineEvent] = []
    public private(set) var timelineEvictedCount: UInt64 = 0
    public private(set) var timelineRetainedFromMs: UInt64?
    public private(set) var timelineOutputEvictedCount: UInt64 = 0

    /// What was trimmed, by kind. Reads the unfiltered cache, so filters do not change it.
    public var timelineRetentionNotice: String? {
        guard timelineEvictedCount > 0, let sessionID = activeSessionID else { return nil }
        let events = sessionCaches[sessionID]?.timeline ?? timelineEvents
        let fallback = timelineRetainedFromMs ?? 0
        return DiagnosticFormatting.retentionNotice(
            outputRemoved: timelineOutputEvictedCount,
            outputFromMs: events.first { $0.category == .output }?.relativeMs ?? fallback,
            otherRemoved: timelineEvictedCount - min(timelineOutputEvictedCount, timelineEvictedCount),
            otherFromMs: events.first { $0.category != .output }?.relativeMs ?? fallback
        )
    }
    public var timelineCategoryFilters: Set<DiagnosticEventCategory> = [] {
        didSet {
            guard oldValue != timelineCategoryFilters, !suppressDiagnosticRefresh else { return }
            refreshTimeline()
        }
    }
    public var timelineSearchQuery: String = "" {
        didSet {
            guard oldValue != timelineSearchQuery, !suppressDiagnosticRefresh else { return }
            refreshTimeline()
        }
    }
    public private(set) var selectedTimelineEventID: UInt64?

    public private(set) var telemetrySamples: [DiagnosticTelemetrySample] = []
    public private(set) var isTelemetryRecording: Bool = false
    public private(set) var selectedTimeRangeMs: ClosedRange<UInt64>?

    public private(set) var isCPUProfilingRecording: Bool = false
    public private(set) var cpuProfileSnapshot: CpuProfileSnapshot?
    public var cpuShowExternalCode: Bool = false {
        didSet {
            guard oldValue != cpuShowExternalCode, !suppressCPUProfileRefresh, backend != nil, activeSessionID != nil else { return }
            refreshCPUProfile(syncRecording: false)
        }
    }

    public private(set) var memorySnapshots: [MemorySnapshotSummary] = []
    public var selectedMemorySnapshotID: UInt64?
    public var baselineMemorySnapshotID: UInt64?
    /// Named in the Memory tab until the next capture or a session change.
    public private(set) var removedMemorySnapshotID: UInt64?
    public private(set) var memoryComparison: MemorySnapshotComparison?
    public var memorySearchQuery: String = "" {
        didSet {
            guard oldValue != memorySearchQuery, !suppressMemoryRecompare else { return }
            recompareSelectedMemorySnapshotIfNeeded()
        }
    }
    public var memoryHideSystemTypes: Bool = false {
        didSet {
            guard oldValue != memoryHideSystemTypes, !suppressMemoryRecompare else { return }
            recompareSelectedMemorySnapshotIfNeeded()
        }
    }

    // MARK: - Hot Reload (#259)

    public private(set) var lastHotReloadResult: HotReloadApplyResult?
    public private(set) var pendingRudeEditResult: HotReloadApplyResult?

    // MARK: - Historical snapshots (#490)

    public private(set) var historicalNavigationState: HistoricalNavigationState?
    public private(set) var activeHistoricalSnapshot: DebugHistoricalSnapshot?

    public var isHistoricalMode: Bool { activeHistoricalSnapshot != nil }

    // MARK: - AI debugging assistance (#142)

    public private(set) var aiProviderStatus: DebugAIProviderStatus = .notConfigured
    public private(set) var aiProviderStatusReason: String? = "No AI provider is configured in Settings."
    public private(set) var activeAIContextPreview: DebugAIContextPreview?
    public private(set) var aiContextItems: [DebugAIContextItem] = []
    public private(set) var isAIContextPreviewStale: Bool = false
    public private(set) var handedOffAgentContext: DebugAIContextPreview?
    public private(set) var aiContextErrorMessage: String?

    public var canSendAIContextPreview: Bool {
        activeAIContextPreview != nil && !isAIContextPreviewStale && aiProviderStatus.isAvailable
    }

    // MARK: - Tool window tab

    public var activeToolWindowTab: DebugToolWindowTab = .locals

    // MARK: - Private state

    @ObservationIgnored private var backend: (any DebugBackend)?
    @ObservationIgnored private var subscriptionToken: AnyObject?
    @ObservationIgnored private var workspaceRoot: String = ""
    @ObservationIgnored private var attachGeneration: UInt64 = 0
    @ObservationIgnored private var isResettingState = false
    @ObservationIgnored private var lastLaunchRequest: DebugLaunchRequest?
    private var isLaunchHookPending = false
    @ObservationIgnored private var pendingTransientStop: (canonicalPath: String, line: UInt32)?
    @ObservationIgnored private var localInFlightCommand: String?
    @ObservationIgnored private var localInFlightSessionID: UInt64?

    /// Everything cached for one session, dropped together when Rust evicts it.
    private struct SessionCache {
        var console: [DebugConsoleEntry] = []
        /// Entries at or below this sequence were cleared and must not return.
        var clearedConsoleSeq: UInt64 = 0
        var timeline: [DiagnosticTimelineEvent] = []
        var telemetry: [DiagnosticTelemetrySample] = []
        var isRecordingTelemetry = false
        var isRecordingCPU = false
        var hotReload: HotReloadApplyResult?
        var exceptionHelper: ExceptionHelperInfo?
        var immediateHistory: [String] = []
    }
    @ObservationIgnored private var sessionCaches: [UInt64: SessionCache] = [:]
    @ObservationIgnored private var evictedSessionIDs: Set<UInt64> = []
    /// Set while the viewed session's data is gone and the user has not moved on.
    public private(set) var clearedSession: ClearedDebugSession?
    @ObservationIgnored private var stackRevision: UInt64 = 0
    @ObservationIgnored private var frameRevision: UInt64 = 0
    @ObservationIgnored private var expandedRoots: (session: UInt64, method: String, names: Set<String>)?
    @ObservationIgnored private var loadedInspectionStop: InspectionStop?
    @ObservationIgnored private var hoverDataTipGeneration: UInt64 = 0

    @ObservationIgnored private var suppressDiagnosticRefresh = false
    @ObservationIgnored private var suppressCPUProfileRefresh = false
    @ObservationIgnored private var suppressMemoryRecompare = false

    @ObservationIgnored private var aiContextSignature: AIContextSignature?
    @ObservationIgnored private var aiContextBaseTruncated = false

    private struct InspectionStop: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
    }

    private struct LiveStopContext: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
        let frameID: Int64
    }

    private struct AIContextSignature: Equatable {
        let sessionID: UInt64?
        let stopGeneration: UInt64?
        let frameID: Int64?
        let stage: DebugSessionStage?
        let historicalSnapshotID: UInt64?
    }

    private struct ReportedRunState: Equatable {
        let sessionID: UInt64?
        let stage: DebugSessionStage?
    }

    @ObservationIgnored private var lastReportedRunState = ReportedRunState(sessionID: nil, stage: nil)

    public init() {}

    // MARK: - Helpers

    private static func clampHistoricalSnapshotLimit(_ value: Int) -> Int {
        min(max(value, historicalSnapshotLimitRange.lowerBound), historicalSnapshotLimitRange.upperBound)
    }

    private static func isStepCommand(_ command: String) -> Bool {
        let normalized = command.lowercased()
        return normalized.contains("step")
    }

    private func effectiveInFlightCommand(for session: DebugSessionSnapshot) -> String? {
        if session.sessionId == localInFlightSessionID, let localInFlightCommand {
            return localInFlightCommand
        }
        return session.inFlightCommand
    }

    private func trimmedOrNil(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func currentLiveStopContext() -> LiveStopContext? {
        guard !isHistoricalMode, let session = activeSession, session.stage == .paused else { return nil }
        guard let frameID = selectedFrameID ?? session.activeFrameId ?? callStack.first?.frameID else { return nil }
        return LiveStopContext(
            sessionID: session.sessionId,
            stopGeneration: session.stopGeneration,
            frameID: frameID
        )
    }

    private func matchesActivePausedContext(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64? = nil
    ) -> Bool {
        guard !isHistoricalMode, let session = activeSession else { return false }
        guard session.sessionId == sessionID, session.stopGeneration == stopGeneration, session.stage == .paused else {
            return false
        }
        if let frameID {
            return selectedFrameID == frameID
        }
        return true
    }

    private func notifyRunStateIfChanged() {
        let current = ReportedRunState(sessionID: activeSessionID, stage: activeSession?.stage)
        guard current != lastReportedRunState else { return }
        lastReportedRunState = current
        onRunStateChanged?(current.stage)
    }

    // MARK: - Backend lifecycle

    public func attachBackend(_ backend: any DebugBackend, workspaceRoot: String) {
        detachBackend()
        isResettingState = true
        self.backend = backend
        self.workspaceRoot = workspaceRoot
        attachGeneration &+= 1
        let generation = attachGeneration
        let mailbox = DebugEventMailbox()
        subscriptionToken = backend.subscribe { [weak self] event in
            guard mailbox.post(event) else { return }
            Task { @MainActor [weak self] in
                let events = mailbox.take()
                for event in events {
                    guard let self, self.attachGeneration == generation else { return }
                    self.handleBackendEvent(event)
                }
            }
        }
        self.breakpointDefinitions = backend.listBreakpoints(search: nil)
        self.breakpointWarningMessage = nil
        self.exceptionRules = backend.listExceptionRules(search: nil)
        self.exceptionCapabilities = backend.exceptionCapabilities(sessionID: nil)
        self.watches = backend.listWatches(sessionID: nil, stopGeneration: nil, frameID: nil)
        self.pinnedDataTips = backend.listPinnedDatatips(
            sessionID: nil,
            stopGeneration: nil,
            frameID: nil,
            currentFile: nil
        )
        backend.setHistoricalBudget(limit: UInt32(Self.clampHistoricalSnapshotLimit(historicalSnapshotLimit)))
        isResettingState = false
        notifyRunStateIfChanged()
    }

    public func detachBackend() {
        let hadActiveSession = activeSessionID != nil
        attachGeneration &+= 1
        if let token = subscriptionToken {
            backend?.unsubscribe(token)
        }
        subscriptionToken = nil
        backend = nil
        workspaceRoot = ""
        isResettingState = true
        sessions = []
        activeSessionID = nil
        adapterResolution = nil
        lastErrorMessage = nil
        breakpointDefinitions = []
        breakpointBindings = []
        breakpointWarningMessage = nil
        dismissBreakpointSettingsPeek()
        dismissNewFunctionBreakpointSheet()
        exceptionRules = []
        exceptionCapabilities = nil
        activeExceptionHelper = nil
        selectedInnerExceptionIndex = nil
        watches = []
        pinnedDataTips = []
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
        clearLiveInspectionState()
        consoleEntries = []
        sessionCaches.removeAll()
        evictedSessionIDs.removeAll()
        clearedSession = nil
        timelineEvents = []
        timelineEvictedCount = 0
        timelineRetainedFromMs = nil
        timelineOutputEvictedCount = 0
        selectedTimelineEventID = nil
        telemetrySamples = []
        isTelemetryRecording = false
        selectedTimeRangeMs = nil
        isCPUProfilingRecording = false
        cpuProfileSnapshot = nil
        memorySnapshots = []
        selectedMemorySnapshotID = nil
        baselineMemorySnapshotID = nil
        removedMemorySnapshotID = nil
        memoryComparison = nil
        lastHotReloadResult = nil
        pendingRudeEditResult = nil
        historicalNavigationState = nil
        activeHistoricalSnapshot = nil
        immediateHistory = []
        immediateHistoryIndex = nil
        immediatePromptError = nil
        immediateInput = ""
        activePerfTipElapsedMs = nil
        isAttachDialogOpen = false
        isUnavailableDiagnosticOpen = false
        processList = []
        attachErrorMessage = nil
        activeAIContextPreview = nil
        aiContextItems = []
        isAIContextPreviewStale = false
        handedOffAgentContext = nil
        aiContextErrorMessage = nil
        aiContextSignature = nil
        aiContextBaseTruncated = false
        pendingTransientStop = nil
        localInFlightCommand = nil
        localInFlightSessionID = nil
        isLaunchingSession = false
        isStoppingLaunch = false
        isAttachingSession = false
        launchGeneration &+= 1
        stopRequestedSessionIDs.removeAll()
        detachRequestedSessionIDs.removeAll()
        launchExistingSessionIDs.removeAll()
        isLaunchHookPending = false
        lastLaunchRequest = nil
        defaultLaunchRequest = nil
        loadedInspectionStop = nil
        activeVisualizerRequest = nil
        dismissQuickWatch()
        isResettingState = false
        if hadActiveSession {
            lastReportedRunState = ReportedRunState(sessionID: nil, stage: nil)
            onRunStateChanged?(nil)
        }
    }

    @discardableResult
    public func resolveAdapter() -> DebugAdapterResolution? {
        guard let backend else {
            adapterResolution = nil
            return nil
        }
        let resolution = backend.resolveAdapter(bundledDebuggerDir: nil, bundledHotReloadDir: nil)
        adapterResolution = resolution
        return resolution
    }

    // MARK: - Backend events

    private func handleBackendEvent(_ event: DebugBackendEvent) {
        switch event {
        case .sessionUpdated(let snapshot):
            handleSessionUpdated(snapshot)
        case .sessionEvicted(let sessionID):
            handleSessionEvicted(sessionID)
        case .historicalSnapshotRecorded(let sessionID, let snapshotID, let timelineEventID, let navigation):
            handleHistoricalSnapshotRecorded(
                sessionID: sessionID,
                snapshotID: snapshotID,
                timelineEventID: timelineEventID,
                navigation: navigation
            )
        case .breakpointsUpdated(let event):
            applyBreakpointUpdate(event)
            if let id = editingBreakpointID, !breakpoints.contains(where: { $0.id == id }) {
                dismissBreakpointSettingsPeek()
            }
        case .consoleBatchAppended(let sessionID, let entries, _):
            appendConsoleEntries(entries, sessionID: sessionID)
        case .exceptionPaused(let info):
            handleExceptionPaused(info)
        case .timelineBatchAppended(let sessionID, let entries, let evictedCount, let outputEvictedCount):
            appendTimelineEvents(
                entries,
                sessionID: sessionID,
                evictedCount: evictedCount,
                outputEvictedCount: outputEvictedCount
            )
        case .telemetrySampled(let sample):
            handleTelemetrySampled(sample)
        case .hotReloadUpdated(let result):
            handleHotReloadUpdated(result)
        }
    }

    private func upsertSession(_ snapshot: DebugSessionSnapshot) {
        if let index = sessions.firstIndex(where: { $0.sessionId == snapshot.sessionId }) {
            sessions[index] = snapshot
        } else {
            sessions.append(snapshot)
            sessions.sort { $0.sessionId < $1.sessionId }
        }
    }

    private func updateCache(_ sessionID: UInt64, _ change: (inout SessionCache) -> Void) {
        guard !evictedSessionIDs.contains(sessionID) else { return }
        change(&sessionCaches[sessionID, default: SessionCache()])
    }

    private func handleSessionEvicted(_ sessionID: UInt64) {
        evictedSessionIDs.insert(sessionID)
        sessionCaches.removeValue(forKey: sessionID)
        let evicted = sessions.first { $0.sessionId == sessionID }
        sessions.removeAll { $0.sessionId == sessionID }
        guard activeSessionID == sessionID else { return }
        // Never switch for the user: say what happened and let them choose.
        clearEvictedActiveSession()
        guard let evicted else { return }
        let notice = ClearedDebugSession(cleared: evicted, kept: sessions.last { $0.stage.isTerminal })
        clearedSession = notice
        AccessibilityNotification.Announcement("\(ClearedDebugSession.title). \(notice.message)").post()
    }

    private func clearEvictedActiveSession() {
        activeSessionID = nil
        localInFlightCommand = nil
        localInFlightSessionID = nil
        loadedInspectionStop = nil
        expandedRoots = nil
        activeHistoricalSnapshot = nil
        historicalNavigationState = nil
        activeExceptionHelper = nil
        selectedInnerExceptionIndex = nil
        activePerfTipElapsedMs = nil
        activeVisualizerRequest = nil
        dismissHoverDataTip()
        dismissQuickWatch()
        clearLiveInspectionState()
        consoleEntries = []
        immediateHistory = []
        immediateHistoryIndex = nil
        immediateInput = ""
        immediatePromptError = nil
        lastHotReloadResult = nil
        pendingRudeEditResult = nil
        isTelemetryRecording = false
        selectedTimeRangeMs = nil
        refreshTimeline()
        refreshTelemetry()
        refreshMemorySnapshots()
        refreshCPUProfile()
        notifyRunStateIfChanged()
    }

    /// Rust saves a stop's history after announcing the stop; link it when it lands.
    private func handleHistoricalSnapshotRecorded(
        sessionID: UInt64,
        snapshotID: UInt64,
        timelineEventID: UInt64,
        navigation: HistoricalNavigationState
    ) {
        updateCache(sessionID) { cache in
            if let index = cache.timeline.firstIndex(where: { $0.id == timelineEventID }) {
                cache.timeline[index].snapshotId = snapshotID
            }
        }
        guard sessionID == activeSessionID else { return }
        historicalNavigationState = navigation
        if let index = timelineEvents.firstIndex(where: { $0.id == timelineEventID }) {
            timelineEvents[index].snapshotId = snapshotID
        }
        // Saving may have evicted older snapshots, which clears their links.
        refreshTimeline()
    }

    private func handleSessionUpdated(_ snapshot: DebugSessionSnapshot) {
        let previousActive = activeSession
        let previousSignature = currentAIContextSignature()
        let wasActive = snapshot.sessionId == activeSessionID
        // With cleared data on screen only a new session takes over, not a running one.
        let isKnown = sessions.contains { $0.sessionId == snapshot.sessionId }
        let shouldAdopt = !snapshot.stage.isTerminal
            && (activeSessionID == nil || previousActive?.stage.isTerminal == true)
            && !wasActive
            && (clearedSession == nil || !isKnown)
        if snapshot.stage.isTerminal, clearedSession != nil, clearedSession?.kept == nil {
            clearedSession?.kept = snapshot
        }

        upsertSession(snapshot)
        if isStoppingLaunch, !launchExistingSessionIDs.contains(snapshot.sessionId),
           snapshot.ownership == .launched, !snapshot.stage.isTerminal, let backend {
            stopSessionOnce(snapshot.sessionId, backend: backend)
            return
        }
        if stopRequestedSessionIDs.contains(snapshot.sessionId), !snapshot.stage.isTerminal { return }

        if shouldAdopt {
            activeSessionID = snapshot.sessionId
            activateSessionState(
                snapshot,
                restoreHistoricalFromBackend: false,
                queryConsoleFromBackend: false,
                refreshDiagnostics: false
            )
        } else if wasActive {
            applyActiveSessionUpdate(snapshot, previous: previousActive)
            if snapshot.stage.isTerminal, let nextLive = liveSessions.first {
                activeSessionID = nextLive.sessionId
                var cleared = nextLive
                cleared.hasUnseenBackgroundStop = false
                upsertSession(cleared)
                activateSessionState(
                    cleared,
                    restoreHistoricalFromBackend: cleared.stage == .paused,
                    queryConsoleFromBackend: true,
                    refreshDiagnostics: true
                )
            }
        }
        // Background session updates only touch `sessions`; all active views stay untouched.

        if snapshot.sessionId == activeSessionID {
            invalidateAIContextPreviewIfContextChanged(previousSignature: previousSignature)
        }
        notifyRunStateIfChanged()
    }

    private func applyActiveSessionUpdate(
        _ snapshot: DebugSessionSnapshot,
        previous: DebugSessionSnapshot?
    ) {
        let previousStage = previous?.stage
        let stopChanged = previous?.stopGeneration != snapshot.stopGeneration
        if localInFlightSessionID == snapshot.sessionId {
            localInFlightSessionID = nil
            localInFlightCommand = nil
        }
        if activeHistoricalSnapshot != nil {
            let matchesHistorical = snapshot.stage == .paused
                && activeHistoricalSnapshot?.sessionID == snapshot.sessionId
                && activeHistoricalSnapshot?.stopGeneration == snapshot.stopGeneration
            if !matchesHistorical {
                activeHistoricalSnapshot = nil
            }
        }
        switch snapshot.stage {
        case .paused:
            let enteringNewStop = previousStage != .paused || stopChanged
            if enteringNewStop {
                rememberExpandedRoots()
                activeExceptionHelper = nil
                selectedInnerExceptionIndex = nil
                activeHoverDataTip = nil
                hoverDataTipAnchor = nil
                expandedVariableChildren.removeAll()
                expandingVariableRefs.removeAll()
                variableExpansionErrors.removeAll()
                setVariableError = nil
                quickWatchResult = nil
                activeVisualizerRequest = nil
                loadedInspectionStop = nil
            }
            activePerfTipElapsedMs = snapshot.elapsedSinceResumeMs
            if activeExceptionHelper == nil,
               let cached = sessionCaches[snapshot.sessionId]?.exceptionHelper,
               cached.stopGeneration == snapshot.stopGeneration {
                activeExceptionHelper = cached
                selectedInnerExceptionIndex = nil
            }
            if loadedInspectionStop?.sessionID != snapshot.sessionId
                || loadedInspectionStop?.stopGeneration != snapshot.stopGeneration {
                loadInspectionForActiveSession(preserveSelection: false)
            }
            if enteringNewStop && pendingTransientStop == nil {
                navigateToActivePausedLocation(for: snapshot)
            }
            applyPendingTransientStopIfNeeded(for: snapshot)
        default:
            activePerfTipElapsedMs = nil
            activeExceptionHelper = nil
            selectedInnerExceptionIndex = nil
            activeHoverDataTip = nil
            hoverDataTipAnchor = nil
            activeVisualizerRequest = nil
            if isQuickWatchOpen { quickWatchResult = nil }
            if snapshot.stage.isTerminal { expandedRoots = nil } else { rememberExpandedRoots() }
            clearLiveInspectionState()
            loadedInspectionStop = nil
        }
    }

    private func handleExceptionPaused(_ info: ExceptionHelperInfo) {
        updateCache(info.sessionId) { $0.exceptionHelper = info }
        if info.sessionId == activeSessionID {
            if let session = activeSession {
                guard session.stage == .paused else { return }
                guard info.stopGeneration >= session.stopGeneration else { return }
            }
            activeExceptionHelper = info
            selectedInnerExceptionIndex = nil
        } else if let index = sessions.firstIndex(where: { $0.sessionId == info.sessionId }) {
            sessions[index].hasUnseenBackgroundStop = true
        }
    }

    // Swift keeps as much as the Rust stores do.
    static let consoleLimit = 5_000
    static let timelineOutputLimit = 1_000
    static let timelineOtherLimit = 1_000
    static let telemetryLimit = 3_600

    /// IDs only increase, so anything at or below the last one is already known or evicted.
    private func appendTimelineEvents(
        _ events: [DiagnosticTimelineEvent],
        sessionID: UInt64,
        evictedCount: UInt64,
        outputEvictedCount: UInt64
    ) {
        updateCache(sessionID) { cache in
            var lastID = cache.timeline.last?.id ?? 0
            for event in events where event.id > lastID {
                cache.timeline.append(event)
                lastID = event.id
            }
            Self.trimTimeline(&cache.timeline)
        }
        guard sessionID == activeSessionID else { return }
        timelineEvictedCount = evictedCount
        timelineOutputEvictedCount = outputEvictedCount
        applyTimelineFilters(sessionID: sessionID)
    }

    private static func trimTimeline(_ events: inout [DiagnosticTimelineEvent]) {
        let output = events.count { $0.category == .output }
        var excessOutput = output - timelineOutputLimit
        var excessOther = events.count - output - timelineOtherLimit
        guard excessOutput > 0 || excessOther > 0 else { return }
        events.removeAll { event in
            if event.category == .output {
                defer { excessOutput -= 1 }
                return excessOutput > 0
            }
            defer { excessOther -= 1 }
            return excessOther > 0
        }
    }

    private func applyTimelineFilters(sessionID: UInt64) {
        timelineEvents = (sessionCaches[sessionID]?.timeline ?? []).filter { matchesTimelineFilters($0) }
        if let selected = selectedTimelineEventID, !timelineEvents.contains(where: { $0.id == selected }) {
            selectedTimelineEventID = nil
        }
    }

    private func handleTelemetrySampled(_ sample: DiagnosticTelemetrySample) {
        let cached = mergeTelemetrySamples(
            ((sessionCaches[sample.sessionId]?.telemetry ?? [])) + [sample]
        )
        updateCache(sample.sessionId) { $0.telemetry = cached }
        guard sample.sessionId == activeSessionID else { return }
        let visible = cached.filter { sampleInSelectedRange($0) }
        telemetrySamples = visible
    }

    private func handleHotReloadUpdated(_ result: HotReloadApplyResult) {
        updateCache(result.sessionId) { $0.hotReload = result }
        guard result.sessionId == activeSessionID else { return }
        lastHotReloadResult = result
        applyHotReloadPromptState(result)
    }

    private func applyHotReloadPromptState(_ result: HotReloadApplyResult) {
        if result.requiresRebuildAndRestart || !result.rudeEdits.isEmpty {
            pendingRudeEditResult = result
        } else {
            pendingRudeEditResult = nil
        }
    }

    // MARK: - Session activation & selection

    private func activateSessionState(
        _ snapshot: DebugSessionSnapshot,
        restoreHistoricalFromBackend: Bool,
        queryConsoleFromBackend: Bool,
        refreshDiagnostics: Bool
    ) {
        let sessionID = snapshot.sessionId
        if timeRangeSessionID != sessionID {
            selectedTimeRangeMs = nil
            perfTipIntervalMessage = nil
        }
        expandedRoots = nil
        clearedSession = nil
        activeSessionID = sessionID
        localInFlightCommand = nil
        localInFlightSessionID = nil
        activeHistoricalSnapshot = nil
        activeExceptionHelper = nil
        selectedInnerExceptionIndex = nil
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
        expandedVariableChildren.removeAll()
        expandingVariableRefs.removeAll()
        variableExpansionErrors.removeAll()
        setVariableError = nil
        threads = []
        callStack = []
        locals = []
        autos = []
        selectedThreadID = nil
        selectedFrameID = nil
        activeVisualizerRequest = nil
        loadedInspectionStop = nil
        immediatePromptError = nil
        immediateInput = ""
        immediateHistoryIndex = nil
        if isQuickWatchOpen { quickWatchResult = nil }
        activePerfTipElapsedMs = snapshot.stage == .paused ? snapshot.elapsedSinceResumeMs : nil

        restoreConsoleAndHistory(for: sessionID, queryConsoleFromBackend: queryConsoleFromBackend)
        restoreHotReloadState(for: sessionID)
        isTelemetryRecording = (sessionCaches[sessionID]?.isRecordingTelemetry ?? false)
        isCPUProfilingRecording = (sessionCaches[sessionID]?.isRecordingCPU ?? false)
        memoryComparison = nil
        suppressMemoryRecompare = true
        selectedMemorySnapshotID = nil
        baselineMemorySnapshotID = nil
        removedMemorySnapshotID = nil
        suppressMemoryRecompare = false

        if snapshot.stage == .paused {
            if restoreHistoricalFromBackend, let backend {
                historicalNavigationState = backend.historicalNavigationState(sessionID: sessionID)
                if let nav = historicalNavigationState,
                   let index = nav.activeSnapshotIndex {
                    let snapshots = backend.listHistoricalSnapshots(sessionID: sessionID)
                    if Int(index) < snapshots.count {
                        applyHistoricalSnapshot(snapshots[Int(index)], refreshNavigation: false)
                    } else {
                        loadInspectionForActiveSession(preserveSelection: false)
                    }
                } else {
                    loadInspectionForActiveSession(preserveSelection: false)
                }
            } else {
                loadInspectionForActiveSession(preserveSelection: false)
            }
        } else if let backend {
            historicalNavigationState = backend.historicalNavigationState(sessionID: sessionID)
            clearLiveInspectionState()
        } else {
            historicalNavigationState = nil
            clearLiveInspectionState()
        }

        if refreshDiagnostics && backend != nil {
            refreshTimeline()
            refreshTelemetry()
            refreshMemorySnapshots()
            refreshCPUProfile()
        }
        invalidateAIContextPreviewIfContextChanged(previousSignature: aiContextSignature)
        if snapshot.stage == .paused && !isHistoricalMode && pendingTransientStop == nil {
            navigateToActivePausedLocation(for: snapshot)
        }
        applyPendingTransientStopIfNeeded(for: snapshot)
    }

    private func navigateToActivePausedLocation(for snapshot: DebugSessionSnapshot) {
        if let frame = activeExecutionFrame,
           let file = frame.sourceFile,
           let line = frame.sourceLine,
           !file.isEmpty,
           line > 0 {
            onOpenLocation?(file, line, frame.sourceColumn)
            return
        }
        if let file = snapshot.currentFile,
           let line = snapshot.currentLine,
           !file.isEmpty,
           line > 0 {
            onOpenLocation?(file, line, snapshot.currentColumn)
        }
    }

    public func selectSession(sessionID: UInt64) {
        guard let backend else {
            if let existing = sessions.first(where: { $0.sessionId == sessionID }) {
                var cleared = existing
                cleared.hasUnseenBackgroundStop = false
                upsertSession(cleared)
                activateSessionState(
                    cleared,
                    restoreHistoricalFromBackend: false,
                    queryConsoleFromBackend: false,
                    refreshDiagnostics: false
                )
                notifyRunStateIfChanged()
            }
            return
        }
        guard let selected = backend.selectSession(sessionID: sessionID)
                ?? sessions.first(where: { $0.sessionId == sessionID }) else {
            return
        }
        var cleared = selected
        cleared.hasUnseenBackgroundStop = false
        upsertSession(cleared)
        activateSessionState(
            cleared,
            restoreHistoricalFromBackend: cleared.stage == .paused,
            queryConsoleFromBackend: true,
            refreshDiagnostics: true
        )
        notifyRunStateIfChanged()
    }

    private func restoreConsoleAndHistory(for sessionID: UInt64, queryConsoleFromBackend: Bool) {
        if queryConsoleFromBackend, let backend {
            let entries = backend.queryConsole(sessionID: sessionID, categories: [], search: nil)
            mergeConsoleEntries(sessionID: sessionID, queried: entries)
        } else {
            consoleEntries = (sessionCaches[sessionID]?.console ?? [])
        }
        let backendHistory = backend?.consoleHistory(sessionID: sessionID) ?? []
        var merged = (sessionCaches[sessionID]?.immediateHistory ?? [])
        for command in backendHistory where !merged.contains(command) {
            merged.append(command)
        }
        updateCache(sessionID) { $0.immediateHistory = merged }
        immediateHistory = merged
        immediateHistoryIndex = nil
    }

    private func restoreHotReloadState(for sessionID: UInt64) {
        let result = sessionCaches[sessionID]?.hotReload
        lastHotReloadResult = result
        if let result {
            applyHotReloadPromptState(result)
        } else {
            pendingRudeEditResult = nil
        }
    }

    // MARK: - Launch / attach / restart / stop

    @discardableResult
    public func startDebugging(request: DebugLaunchRequest) -> Bool {
        guard backend != nil else {
            lastErrorMessage = "The debugger is unavailable."
            isUnavailableDiagnosticOpen = true
            return false
        }
        guard !isLaunchHookPending, !isLaunchingSession, !isStoppingLaunch else { return false }
        launchGeneration &+= 1
        let effectiveRequest = effectiveLaunchRequest(from: request)
        lastLaunchRequest = effectiveRequest
        if let hook = onRequestBuildForLaunch {
            isLaunchHookPending = true
            let generation = attachGeneration
            let launch = launchGeneration
            notifyRunStateIfChanged()
            hook(effectiveRequest.projectPath, effectiveRequest.targetPath, effectiveRequest.framework) { [weak self] success, errorMessage in
                guard let self, self.attachGeneration == generation, self.launchGeneration == launch, self.isLaunchHookPending else { return }
                self.isLaunchHookPending = false
                if success {
                    self.performLaunch(effectiveRequest)
                } else {
                    self.lastErrorMessage = self.trimmedOrNil(errorMessage ?? "") ?? "Build failed before launching the debugger."
                    self.pendingTransientStop = nil
                    self.notifyRunStateIfChanged()
                }
            }
            return true
        }
        return performLaunch(effectiveRequest)
    }

    @discardableResult
    public func startDebugging(stopAtEntry: Bool = false) -> Bool {
        guard let base = lastLaunchRequest ?? defaultLaunchRequest else {
            lastErrorMessage = "Select a .NET project to debug."
            return false
        }
        var request = base
        request.stopAtEntry = stopAtEntry
        return startDebugging(request: request)
    }

    private func effectiveLaunchRequest(from request: DebugLaunchRequest) -> DebugLaunchRequest {
        var copy = request
        copy.justMyCode = justMyCode
        copy.stepOverPropertiesAndOperators = stepOverPropertiesAndOperators
        copy.hotReloadEnabled = request.hotReloadEnabled || hotReloadOnFileSave
        copy.diagnosticToolsEnabled = diagnosticToolsEnabled
        return copy
    }

    @discardableResult
    private func performLaunch(_ rawRequest: DebugLaunchRequest) -> Bool {
        guard let backend else {
            lastErrorMessage = "The debugger is unavailable."
            return false
        }
        var request = rawRequest
        if !FileManager.default.fileExists(atPath: request.programPath),
           let resolved = onResolveLaunchProgramPath?(request),
           !resolved.isEmpty {
            request.programPath = resolved
        }
        if backend.prefersAsyncBlockingCalls {
            guard !isLaunchingSession else { return false }
            launchExistingSessionIDs = Set(sessions.map(\.sessionId))
            isLaunchingSession = true
            lastErrorMessage = nil
            let generation = attachGeneration
            let launch = launchGeneration
            notifyRunStateIfChanged()
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    backend.launch(request)
                }.value
                guard let self, self.attachGeneration == generation else {
                    if let id = result.sessionID { Task.detached { backend.stop(sessionID: id) } }
                    return
                }
                self.isLaunchingSession = false
                if self.launchGeneration != launch {
                    if let id = result.sessionID { self.stopSessionOnce(id, backend: backend) }
                    self.isStoppingLaunch = false
                    self.notifyRunStateIfChanged()
                    return
                }
                self.applyLaunchResult(result)
            }
            return true
        }
        let result = backend.launch(request)
        return applyLaunchResult(result)
    }

    @discardableResult
    private func applyLaunchResult(_ result: DebugStartResult) -> Bool {
        guard result.started else {
            lastErrorMessage = trimmedOrNil(result.message)
                ?? result.errorState.map { "Debug start failed (\($0))." }
                ?? "Could not start debugging."
            pendingTransientStop = nil
            notifyRunStateIfChanged()
            return false
        }
        lastErrorMessage = nil
        if let sessionID = result.sessionID {
            activateStartedSession(sessionID: sessionID)
        } else {
            notifyRunStateIfChanged()
        }
        return true
    }

    private func activateStartedSession(sessionID: UInt64) {
        activeSessionID = sessionID
        if let backend {
            if let snapshot = backend.selectSession(sessionID: sessionID)
                ?? backend.listSessions().first(where: { $0.sessionId == sessionID }) {
                upsertSession(snapshot)
                activateSessionState(
                    snapshot,
                    restoreHistoricalFromBackend: false,
                    queryConsoleFromBackend: false,
                    refreshDiagnostics: false
                )
            }
        }
        notifyRunStateIfChanged()
    }

    public func restartActiveSession() {
        guard !isLaunchingSession, !isLaunchHookPending, !isStoppingLaunch else { return }
        guard let session = activeSession, !session.stage.isTerminal, session.stage != .stopping,
              !stopRequestedSessionIDs.contains(session.sessionId) else {
            lastErrorMessage = "There is no active debug session to restart."
            return
        }
        if session.ownership == .attached {
            lastErrorMessage = "Restart is disabled for attached debug sessions. Detach and attach again instead."
            return
        }
        guard canRestartDebugging else { return }
        guard let backend else {
            lastErrorMessage = "The debugger is unavailable."
            return
        }
        if backend.prefersAsyncBlockingCalls {
            launchGeneration &+= 1
            let launch = launchGeneration
            let generation = attachGeneration
            let previousID = session.sessionId
            launchExistingSessionIDs = Set(sessions.map(\.sessionId)).subtracting([previousID])
            isLaunchingSession = true
            lastErrorMessage = nil
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    backend.restart(sessionID: previousID)
                }.value
                guard let self, self.attachGeneration == generation else { return }
                self.isLaunchingSession = false
                if self.launchGeneration != launch {
                    if let id = result.sessionID { self.stopSessionOnce(id, backend: backend) }
                    self.isStoppingLaunch = false
                    self.notifyRunStateIfChanged()
                    return
                }
                self.applyRestartResult(result, previousSessionID: previousID)
            }
            return
        }
        let result = backend.restart(sessionID: session.sessionId)
        applyRestartResult(result, previousSessionID: session.sessionId)
    }

    private func applyRestartResult(_ result: DebugStartResult, previousSessionID: UInt64) {
        guard result.started else {
            lastErrorMessage = trimmedOrNil(result.message) ?? "Could not restart debugging."
            notifyRunStateIfChanged()
            return
        }
        lastErrorMessage = nil
        activeExceptionHelper = nil
        selectedInnerExceptionIndex = nil
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
        activeVisualizerRequest = nil
        activePerfTipElapsedMs = nil
        if let newID = result.sessionID, let backend {
            if newID == previousSessionID {
                if let snapshot = backend.selectSession(sessionID: newID) {
                    upsertSession(snapshot)
                    loadedInspectionStop = nil
                    activateSessionState(
                        snapshot,
                        restoreHistoricalFromBackend: false,
                        queryConsoleFromBackend: false,
                        refreshDiagnostics: false
                    )
                }
            } else {
                sessions.removeAll { $0.sessionId == previousSessionID && $0.stage.isTerminal }
                activateStartedSession(sessionID: newID)
            }
        } else {
            notifyRunStateIfChanged()
        }
    }

    public func stopActiveSession() {
        guard canStopDebugging, let backend else { return }
        if let session = activeSession, !session.stage.isTerminal,
           !isLaunchingSession || launchExistingSessionIDs.contains(session.sessionId) {
            stopSession(sessionID: session.sessionId)
            return
        }
        launchGeneration &+= 1
        if isLaunchHookPending {
            isLaunchHookPending = false
            pendingTransientStop = nil
            onCancelBuildForLaunch?()
            notifyRunStateIfChanged()
            return
        }
        if isLaunchingSession { isStoppingLaunch = true }
        if let session = activeSession, session.ownership == .launched, !session.stage.isTerminal,
           !isLaunchingSession || !launchExistingSessionIDs.contains(session.sessionId) {
            stopSessionOnce(session.sessionId, backend: backend)
        }
        notifyRunStateIfChanged()
    }

    public func stopSession(sessionID: UInt64) {
        guard canStopSession(sessionID: sessionID), let backend else { return }
        if isLaunchingSession, !launchExistingSessionIDs.contains(sessionID) {
            launchGeneration &+= 1
            isStoppingLaunch = true
        }
        stopSessionOnce(sessionID, backend: backend)
        notifyRunStateIfChanged()
    }

    private func stopSessionOnce(_ sessionID: UInt64, backend: any DebugBackend) {
        guard stopRequestedSessionIDs.insert(sessionID).inserted else { return }
        if backend.prefersAsyncBlockingCalls {
            Task.detached(priority: .userInitiated) { backend.stop(sessionID: sessionID) }
        } else {
            backend.stop(sessionID: sessionID)
        }
    }

    public func canDetachSession(sessionID: UInt64) -> Bool {
        guard let session = sessions.first(where: { $0.sessionId == sessionID }),
              session.ownership == .attached, !session.stage.isTerminal, session.stage != .stopping else { return false }
        return !detachRequestedSessionIDs.contains(sessionID)
    }

    public func detachActiveSession() {
        guard let id = activeSessionID else { return }
        detachSession(sessionID: id)
    }

    public func detachSession(sessionID: UInt64) {
        guard canDetachSession(sessionID: sessionID), let backend else { return }
        detachRequestedSessionIDs.insert(sessionID)
        if backend.prefersAsyncBlockingCalls {
            Task.detached(priority: .userInitiated) { backend.detach(sessionID: sessionID) }
        } else {
            backend.detach(sessionID: sessionID)
        }
    }

    public func detachAllAttachedSessions() {
        for session in sessions { detachSession(sessionID: session.sessionId) }
    }

    public func presentUnavailableDiagnostic() {
        isUnavailableDiagnosticOpen = true
    }

    public func dismissUnavailableDiagnostic() {
        isUnavailableDiagnosticOpen = false
    }

    // MARK: - Attach to Process dialog

    public func openAttachProcessDialog() {
        isAttachDialogOpen = true
        attachErrorMessage = nil
        refreshProcesses()
    }

    public func dismissAttachProcessDialog() {
        isAttachDialogOpen = false
        attachErrorMessage = nil
    }

    public func refreshProcesses() {
        guard let backend else {
            processList = []
            return
        }
        processList = backend.listProcesses(
            dotnetOnly: processFilterDotNetOnly,
            searchQuery: trimmedOrNil(processSearchQuery)
        )
    }

    public func attachToProcess(pid: UInt32, processName: String?) {
        guard let backend else {
            attachErrorMessage = "The debugger is unavailable."
            return
        }
        let request = DebugAttachRequest(
            pid: pid,
            processName: processName,
            justMyCode: justMyCode,
            stepOverPropertiesAndOperators: stepOverPropertiesAndOperators,
            diagnosticToolsEnabled: diagnosticToolsEnabled,
            bundledDebuggerDir: nil
        )
        if backend.prefersAsyncBlockingCalls {
            let generation = attachGeneration
            isLaunchingSession = true
            isAttachingSession = true
            attachErrorMessage = nil
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    backend.attach(request)
                }.value
                guard let self, self.attachGeneration == generation else { return }
                self.isLaunchingSession = false
                self.isAttachingSession = false
                self.applyAttachResult(result)
            }
            return
        }
        let result = backend.attach(request)
        applyAttachResult(result)
    }

    private func applyAttachResult(_ result: DebugStartResult) {
        guard result.started else {
            attachErrorMessage = trimmedOrNil(result.message)
                ?? result.errorState.map { "Attach failed (\($0))." }
                ?? "Could not attach to the process."
            notifyRunStateIfChanged()
            return
        }
        attachErrorMessage = nil
        isAttachDialogOpen = false
        if let sessionID = result.sessionID {
            activateStartedSession(sessionID: sessionID)
        } else {
            notifyRunStateIfChanged()
        }
    }

    // MARK: - Execution control

    public func continueExecution() {
        guard !isLaunchingSession, !isLaunchHookPending, !isStoppingLaunch,
              toolbarDisplayState != .stopping else { return }
        guard let session = activeSession, session.stage == .paused else { return }
        if isHistoricalMode { exitHistoricalModeForExecution() }
        guard let current = activeSession, current.stage == .paused else { return }
        guard effectiveInFlightCommand(for: current) == nil else { return }
        guard let backend else { return }
        localInFlightCommand = "continue"
        localInFlightSessionID = current.sessionId
        clearTransientExecutionState()
        markAIContextPreviewStale()
        backend.continueExecution(sessionID: current.sessionId)
    }

    public func pauseExecution() {
        guard let session = activeSession, session.stage == .running else { return }
        guard effectiveInFlightCommand(for: session) == nil else { return }
        guard let backend else { return }
        localInFlightCommand = "pause"
        localInFlightSessionID = session.sessionId
        backend.pause(sessionID: session.sessionId)
    }

    public func stepInto() {
        performStep(command: "stepIn") { backend, sessionID in
            backend.stepInto(sessionID: sessionID)
        }
    }

    public func stepOver() {
        performStep(command: "stepOver") { backend, sessionID in
            backend.stepOver(sessionID: sessionID)
        }
    }

    public func stepOut() {
        performStep(command: "stepOut") { backend, sessionID in
            backend.stepOut(sessionID: sessionID)
        }
    }

    private func performStep(
        command: String,
        action: (any DebugBackend, UInt64) -> Void
    ) {
        guard let session = activeSession, session.stage == .paused else { return }
        if isHistoricalMode { exitHistoricalModeForExecution() }
        guard let current = activeSession, current.stage == .paused else { return }
        guard effectiveInFlightCommand(for: current) == nil else { return }
        guard let backend else { return }
        localInFlightCommand = command
        localInFlightSessionID = current.sessionId
        clearTransientExecutionState()
        markAIContextPreviewStale()
        action(backend, current.sessionId)
    }

    public func showNextStatement() {
        if isHistoricalMode, let snapshot = activeHistoricalSnapshot {
            let frame = snapshot.frames.first
            let path = frame?.sourceFile ?? snapshot.sourceFile
            let line = frame?.sourceLine ?? snapshot.sourceLine
            if let path, let line {
                onOpenLocation?(path, line, frame?.sourceColumn)
            }
            return
        }
        if let frame = activeExecutionFrame, let file = frame.sourceFile, let line = frame.sourceLine {
            onOpenLocation?(file, line, frame.sourceColumn)
            return
        }
        if let session = activeSession, let file = session.currentFile, let line = session.currentLine {
            onOpenLocation?(file, line, session.currentColumn)
        }
    }

    public func runToClick(filePath: String, line: UInt32) {
        runToLocation(filePath: filePath, line: line)
    }

    public func runToCursor(filePath: String, line: UInt32) {
        runToLocation(filePath: filePath, line: line)
    }

    private func runToLocation(filePath: String, line: UInt32) {
        guard line > 0 else {
            lastErrorMessage = "Run to cursor line must be 1 or greater."
            return
        }
        let canonical = DiagnosticTargetIdentity.canonicalPath(filePath)
        guard canonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            lastErrorMessage = "Run to cursor path cannot be empty."
            return
        }
        guard let backend else {
            lastErrorMessage = "The debugger is unavailable."
            return
        }
        if activeSession != nil {
            if isHistoricalMode { exitHistoricalModeForExecution() }
            guard let current = activeSession else { return }
            guard current.stage == .paused else {
                lastErrorMessage = "Run to cursor requires a paused debug session."
                return
            }
            guard effectiveInFlightCommand(for: current) == nil else { return }
            let result = backend.runToLocation(
                sessionID: current.sessionId,
                canonicalPath: canonical,
                line: line
            )
            guard result.started else {
                lastErrorMessage = trimmedOrNil(result.message) ?? "Run to cursor could not start."
                return
            }
            lastErrorMessage = nil
            localInFlightCommand = "runToLocation"
            localInFlightSessionID = current.sessionId
            clearTransientExecutionState()
            markAIContextPreviewStale()
            return
        }
        guard lastLaunchRequest != nil || defaultLaunchRequest != nil else {
            lastErrorMessage = "Select a .NET project to debug."
            return
        }
        pendingTransientStop = (canonical, line)
        if !startDebugging(stopAtEntry: true) {
            pendingTransientStop = nil
        }
    }

    private func applyPendingTransientStopIfNeeded(for snapshot: DebugSessionSnapshot) {
        guard let pending = pendingTransientStop,
              snapshot.stage == .paused,
              snapshot.sessionId == activeSessionID,
              let backend else { return }
        guard effectiveInFlightCommand(for: snapshot) == nil else { return }
        pendingTransientStop = nil
        let result = backend.runToLocation(
            sessionID: snapshot.sessionId,
            canonicalPath: pending.canonicalPath,
            line: pending.line
        )
        guard result.started else {
            lastErrorMessage = trimmedOrNil(result.message) ?? "Run to cursor could not start."
            return
        }
        lastErrorMessage = nil
        localInFlightCommand = "runToLocation"
        localInFlightSessionID = snapshot.sessionId
        clearTransientExecutionState()
        markAIContextPreviewStale()
    }

    private func clearTransientExecutionState() {
        activePerfTipElapsedMs = nil
        activeExceptionHelper = nil
        selectedInnerExceptionIndex = nil
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
        if isQuickWatchOpen { quickWatchResult = nil }
    }

    private func exitHistoricalModeForExecution() {
        guard isHistoricalMode else { return }
        if let session = activeSession, let backend {
            historicalNavigationState = backend.returnToLive(sessionID: session.sessionId)
        }
        activeHistoricalSnapshot = nil
        loadedInspectionStop = nil
    }

    // MARK: - Breakpoints

    func applyBreakpointUpdate(_ event: BreakpointUpdateEvent) {
        breakpointDefinitions = event.breakpoints
        breakpointBindings = event.bindings
        breakpointWarningMessage = event.warningMessage
    }

    public func toggleSourceBreakpoint(filePath: String, line: UInt32) {
        guard let backend else { return }
        let canonical = DiagnosticTargetIdentity.canonicalPath(filePath)
        let event = backend.toggleSourceBreakpoint(path: canonical, line: line)
        applyBreakpointUpdate(event)
    }

    public func breakpointsForFile(_ filePath: String) -> [SessionBreakpoint] {
        breakpoints.filter { record in
            guard record.kind == .source, let path = record.canonicalPath else { return false }
            return DiagnosticTargetIdentity.pathsMatch(path, filePath)
        }
    }

    public func openBreakpointSettingsPeek(filePath: String, line: UInt32) {
        let canonical = DiagnosticTargetIdentity.canonicalPath(filePath)
        let match = breakpoints.first { record in
            guard record.kind == .source, let path = record.canonicalPath else { return false }
            guard DiagnosticTargetIdentity.pathsMatch(path, canonical) else { return false }
            return record.requestedLine == line || record.boundLine == line
        }
        if let match {
            populateBreakpointPeek(from: match)
        } else {
            editingBreakpointID = nil
            editingBreakpointLocation = (canonical, line)
            editingCondition = ""
            editingHitCountOperator = nil
            editingHitCountValueText = ""
            editingBreakpointError = nil
        }
    }

    public func openBreakpointSettingsPeek(breakpointID: String) {
        guard let record = breakpoints.first(where: { $0.id == breakpointID }) else { return }
        populateBreakpointPeek(from: record)
    }

    private func populateBreakpointPeek(from record: SessionBreakpoint) {
        editingBreakpointID = record.id
        let path = record.canonicalPath ?? ""
        let line = record.boundLine ?? record.requestedLine ?? 0
        editingBreakpointLocation = (path, line)
        editingCondition = record.condition ?? ""
        editingHitCountOperator = record.hitCountOperator
        editingHitCountValueText = record.hitCountValue.map { String($0) } ?? ""
        editingBreakpointError = nil
    }

    public func dismissBreakpointSettingsPeek() {
        editingBreakpointID = nil
        editingBreakpointLocation = nil
        editingCondition = ""
        editingHitCountOperator = nil
        editingHitCountValueText = ""
        editingBreakpointError = nil
    }

    public func saveBreakpointSettings() {
        guard let backend else {
            editingBreakpointError = "The debugger is unavailable."
            return
        }
        guard let location = editingBreakpointLocation else {
            editingBreakpointError = "No breakpoint location is selected."
            return
        }
        let condition = trimmedOrNil(editingCondition)
        var hitCountValue: UInt32?
        if let op = editingHitCountOperator {
            let raw = editingHitCountValueText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = UInt32(raw), parsed > 0 else {
                editingBreakpointError = "Enter a whole number of 1 or greater for the hit count."
                return
            }
            hitCountValue = parsed
            _ = op
        } else if !editingHitCountValueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editingBreakpointError = "Choose a hit count operator before entering a hit count."
            return
        }
        let existing = editingBreakpointID.flatMap { id in breakpoints.first(where: { $0.id == id }) }
        let spec = SourceBreakpointSpec(
            id: editingBreakpointID,
            canonicalPath: location.filePath,
            requestedLine: existing?.requestedLine ?? location.line,
            enabled: existing?.enabled ?? true,
            condition: condition,
            hitCountOperator: editingHitCountOperator,
            hitCountValue: hitCountValue
        )
        let event = backend.upsertSourceBreakpoint(spec)
        editingBreakpointError = nil
        applyBreakpointUpdate(event)
        dismissBreakpointSettingsPeek()
    }

    public func openNewFunctionBreakpointSheet() {
        isNewFunctionBreakpointOpen = true
        newFunctionBreakpointName = ""
        newFunctionBreakpointCondition = ""
        newFunctionBreakpointError = nil
    }

    public func dismissNewFunctionBreakpointSheet() {
        isNewFunctionBreakpointOpen = false
        newFunctionBreakpointName = ""
        newFunctionBreakpointCondition = ""
        newFunctionBreakpointError = nil
    }

    public func submitNewFunctionBreakpoint() {
        let name = newFunctionBreakpointName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            newFunctionBreakpointError = "Enter a function name."
            return
        }
        guard let backend else {
            newFunctionBreakpointError = "The debugger is unavailable."
            return
        }
        let condition = trimmedOrNil(newFunctionBreakpointCondition)
        let event = backend.upsertFunctionBreakpoint(
            FunctionBreakpointSpec(id: nil, functionName: name, enabled: true, condition: condition)
        )
        newFunctionBreakpointError = nil
        applyBreakpointUpdate(event)
        dismissNewFunctionBreakpointSheet()
    }

    public func setBreakpointEnabled(id: String, enabled: Bool) {
        guard let backend else { return }
        applyBreakpointUpdate(backend.setBreakpointEnabled(id: id, enabled: enabled))
    }

    public func setAllBreakpointsEnabled(_ enabled: Bool) {
        guard let backend else { return }
        applyBreakpointUpdate(backend.setAllBreakpointsEnabled(enabled: enabled))
    }

    public func deleteBreakpoint(id: String) {
        guard let backend else { return }
        applyBreakpointUpdate(backend.deleteBreakpoint(id: id))
        if editingBreakpointID == id {
            dismissBreakpointSettingsPeek()
        }
    }

    public func deleteAllBreakpoints() {
        guard let backend else { return }
        applyBreakpointUpdate(backend.deleteAllBreakpoints())
        dismissBreakpointSettingsPeek()
    }

    public func navigateToBreakpoint(_ record: SessionBreakpoint) {
        guard record.kind == .source,
              let path = record.canonicalPath,
              let line = record.boundLine ?? record.requestedLine else { return }
        onOpenLocation?(path, line, nil)
    }

    // MARK: - Exceptions

    public func setExceptionRule(
        exceptionType: String,
        breakWhenThrown: Bool,
        breakOnUserUnhandled: Bool
    ) {
        guard let backend else { return }
        let updated = backend.setExceptionRule(
            exceptionType: exceptionType,
            breakWhenThrown: breakWhenThrown,
            breakOnUserUnhandled: breakOnUserUnhandled
        )
        exceptionRules = updated
        if var helper = activeExceptionHelper, helper.exceptionType == exceptionType {
            helper.breakWhenThrownEnabled = breakWhenThrown
            activeExceptionHelper = helper
            updateCache(helper.sessionId) { $0.exceptionHelper = helper }
        }
    }

    public func addCustomExceptionRule(_ exceptionType: String) {
        let trimmed = exceptionType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let backend else { return }
        exceptionRules = backend.addCustomExceptionRule(exceptionType: trimmed)
    }

    public func removeCustomExceptionRule(_ exceptionType: String) {
        guard let backend else { return }
        exceptionRules = backend.removeCustomExceptionRule(exceptionType: exceptionType)
    }

    public func restoreDefaultExceptionRules() {
        guard let backend else { return }
        exceptionRules = backend.restoreDefaultExceptionRules()
    }

    public func toggleBreakWhenActiveExceptionThrown() {
        guard var helper = activeExceptionHelper, let backend else { return }
        let newValue = !helper.breakWhenThrownEnabled
        let existing = exceptionRules.first(where: { $0.exceptionType == helper.exceptionType })
        let breakOnUserUnhandled = existing?.breakOnUserUnhandled ?? true
        let updated = backend.setExceptionRule(
            exceptionType: helper.exceptionType,
            breakWhenThrown: newValue,
            breakOnUserUnhandled: breakOnUserUnhandled
        )
        exceptionRules = updated
        helper.breakWhenThrownEnabled = newValue
        activeExceptionHelper = helper
        updateCache(helper.sessionId) { $0.exceptionHelper = helper }
    }

    public func dismissExceptionHelper() {
        activeExceptionHelper = nil
        selectedInnerExceptionIndex = nil
    }

    public func formattedExceptionDetailsText() -> String {
        guard let helper = activeExceptionHelper else { return "" }
        var lines: [String] = []
        lines.append("Exception: \(helper.exceptionType)")
        lines.append("Message: \(helper.message)")
        if let status = trimmedOrNil(helper.breakStatus) {
            lines.append("Break status: \(status)")
        }
        if let failure = trimmedOrNil(helper.failureDetail ?? "") {
            lines.append("Failure detail: \(failure)")
        }
        if let source = trimmedOrNil(helper.sourceFile ?? "") {
            if let line = helper.sourceLine {
                lines.append("Source: \(source):\(line)")
            } else {
                lines.append("Source: \(source)")
            }
        }
        if !helper.innerExceptions.isEmpty {
            lines.append("Inner exceptions:")
            for (index, inner) in helper.innerExceptions.enumerated() {
                lines.append("  \(index + 1). \(inner.exceptionType): \(inner.message)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Inspection loading

    private func clearLiveInspectionState() {
        threads = []
        selectedThreadID = nil
        callStack = []
        selectedFrameID = nil
        locals = []
        autos = []
        expandedVariableChildren.removeAll()
        expandingVariableRefs.removeAll()
        variableExpansionErrors.removeAll()
        setVariableError = nil
    }

    private func loadInspectionForActiveSession(preserveSelection: Bool) {
        guard let backend, let session = activeSession else {
            clearLiveInspectionState()
            return
        }
        guard !isHistoricalMode, session.stage == .paused else {
            clearLiveInspectionState()
            return
        }
        if backend.prefersAsyncBlockingCalls {
            loadInspectionForActiveSessionAsync(backend: backend, session: session, preserveSelection: preserveSelection)
            return
        }
        let sessionID = session.sessionId
        let stopGeneration = session.stopGeneration
        let loadedThreads = backend.getThreads(sessionID: sessionID, stopGeneration: stopGeneration)
        guard matchesActivePausedContext(sessionID: sessionID, stopGeneration: stopGeneration) else { return }
        threads = loadedThreads

        let chosenThreadID = resolveChosenThreadID(
            loadedThreads: loadedThreads,
            session: session,
            preserveSelection: preserveSelection
        )
        selectedThreadID = chosenThreadID
        let threadID = chosenThreadID ?? session.activeThreadId ?? 0

        let loadedStack = backend.getCallStack(
            sessionID: sessionID,
            stopGeneration: stopGeneration,
            threadID: threadID,
            justMyCode: justMyCode,
            showExternalCode: showExternalCode
        )
        guard matchesActivePausedContext(sessionID: sessionID, stopGeneration: stopGeneration) else { return }
        callStack = loadedStack

        let chosenFrameID = resolveChosenFrameID(
            loadedStack: loadedStack,
            session: session,
            preserveSelection: preserveSelection
        )
        selectedFrameID = chosenFrameID
        loadFrameScopedInspection(session: session, frameID: chosenFrameID)

        applyExceptionHelperSync(backend: backend, session: session)

        guard matchesActivePausedContext(sessionID: sessionID, stopGeneration: stopGeneration) else { return }
        historicalNavigationState = backend.historicalNavigationState(sessionID: sessionID)
        exceptionCapabilities = backend.exceptionCapabilities(sessionID: sessionID)
        loadedInspectionStop = InspectionStop(sessionID: sessionID, stopGeneration: stopGeneration)
    }

    private func resolveChosenThreadID(
        loadedThreads: [DebugThreadInfo],
        session: DebugSessionSnapshot,
        preserveSelection: Bool
    ) -> Int64? {
        if preserveSelection,
           let current = selectedThreadID,
           loadedThreads.isEmpty || loadedThreads.contains(where: { $0.id == current }) {
            return current
        }
        if let activeThreadID = session.activeThreadId,
           loadedThreads.isEmpty || loadedThreads.contains(where: { $0.id == activeThreadID }) {
            return activeThreadID
        }
        if let firstThread = loadedThreads.first(where: { $0.isActive }) ?? loadedThreads.first {
            return firstThread.id
        }
        return session.activeThreadId
    }

    private func resolveChosenFrameID(
        loadedStack: [DebugStackFrame],
        session: DebugSessionSnapshot,
        preserveSelection: Bool
    ) -> Int64? {
        if preserveSelection,
           let current = selectedFrameID,
           loadedStack.contains(where: { $0.frameID == current }) {
            return current
        }
        if let activeFrameID = session.activeFrameId,
           loadedStack.contains(where: { $0.frameID == activeFrameID }) {
            return activeFrameID
        }
        if let firstFrame = loadedStack.first {
            return firstFrame.frameID
        }
        return selectedThreadID == session.activeThreadId ? session.activeFrameId : nil
    }

    private func applyExceptionHelperSync(backend: any DebugBackend, session: DebugSessionSnapshot) {
        let sessionID = session.sessionId
        let stopGeneration = session.stopGeneration
        if let existing = activeExceptionHelper,
           existing.sessionId == sessionID,
           existing.stopGeneration == stopGeneration {
            return
        }
        if let cached = sessionCaches[sessionID]?.exceptionHelper,
           cached.stopGeneration == stopGeneration {
            activeExceptionHelper = cached
            selectedInnerExceptionIndex = nil
            return
        }
        if session.stopReason == .exception {
            let helper = backend.getExceptionHelper(sessionID: sessionID, stopGeneration: stopGeneration)
            guard matchesActivePausedContext(sessionID: sessionID, stopGeneration: stopGeneration) else { return }
            commitFetchedExceptionHelper(helper, sessionID: sessionID, stopGeneration: stopGeneration)
        } else {
            activeExceptionHelper = nil
            selectedInnerExceptionIndex = nil
        }
    }

    private func commitFetchedExceptionHelper(
        _ helper: ExceptionHelperInfo?,
        sessionID: UInt64,
        stopGeneration: UInt64
    ) {
        if let helper,
           helper.sessionId == sessionID,
           helper.stopGeneration == stopGeneration {
            activeExceptionHelper = helper
            selectedInnerExceptionIndex = nil
            updateCache(sessionID) { $0.exceptionHelper = helper }
        } else {
            activeExceptionHelper = nil
            selectedInnerExceptionIndex = nil
        }
    }

    private func loadInspectionForActiveSessionAsync(
        backend: any DebugBackend,
        session: DebugSessionSnapshot,
        preserveSelection: Bool
    ) {
        stackRevision &+= 1
        let revision = stackRevision
        let generation = attachGeneration
        let sessionID = session.sessionId
        let stopGeneration = session.stopGeneration
        let useJustMyCode = justMyCode
        let useShowExternalCode = showExternalCode
        let activeThreadFallback = session.activeThreadId
        let priorSelectedThread = selectedThreadID
        let shouldFetchExceptionHelper: Bool = {
            if let existing = activeExceptionHelper,
               existing.sessionId == sessionID,
               existing.stopGeneration == stopGeneration {
                return false
            }
            if let cached = sessionCaches[sessionID]?.exceptionHelper,
               cached.stopGeneration == stopGeneration {
                activeExceptionHelper = cached
                selectedInnerExceptionIndex = nil
                return false
            }
            return session.stopReason == .exception
        }()
        if !shouldFetchExceptionHelper,
           session.stopReason != .exception,
           activeExceptionHelper?.stopGeneration != stopGeneration || activeExceptionHelper?.sessionId != sessionID {
            activeExceptionHelper = nil
            selectedInnerExceptionIndex = nil
        }

        loadedInspectionStop = InspectionStop(sessionID: sessionID, stopGeneration: stopGeneration)

        Task { @MainActor [weak self] in
            let initial = await Task.detached(priority: .userInitiated) {
                let loadedThreads = backend.getThreads(sessionID: sessionID, stopGeneration: stopGeneration)
                let chosenThreadID: Int64? = {
                    if preserveSelection,
                       let current = priorSelectedThread,
                       loadedThreads.isEmpty || loadedThreads.contains(where: { $0.id == current }) {
                        return current
                    }
                    if let activeThreadFallback,
                       loadedThreads.isEmpty || loadedThreads.contains(where: { $0.id == activeThreadFallback }) {
                        return activeThreadFallback
                    }
                    return loadedThreads.first(where: { $0.isActive })?.id
                        ?? loadedThreads.first?.id
                        ?? activeThreadFallback
                }()
                let threadID = chosenThreadID ?? activeThreadFallback ?? 0
                let loadedStack = backend.getCallStack(
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    threadID: threadID,
                    justMyCode: useJustMyCode,
                    showExternalCode: useShowExternalCode
                )
                let helper = shouldFetchExceptionHelper
                    ? backend.getExceptionHelper(sessionID: sessionID, stopGeneration: stopGeneration)
                    : nil
                let navState = backend.historicalNavigationState(sessionID: sessionID)
                let exCaps = backend.exceptionCapabilities(sessionID: sessionID)
                return (loadedThreads, chosenThreadID, loadedStack, helper, navState, exCaps)
            }.value
            guard let self,
                  self.stackRevision == revision,
                  self.attachGeneration == generation,
                  self.matchesActivePausedContext(sessionID: sessionID, stopGeneration: stopGeneration) else {
                return
            }
            let (loadedThreads, chosenThreadID, loadedStack, helper, navState, exCaps) = initial
            self.threads = loadedThreads
            self.selectedThreadID = chosenThreadID
            self.callStack = loadedStack
            let chosenFrameID = self.resolveChosenFrameID(
                loadedStack: loadedStack,
                session: session,
                preserveSelection: preserveSelection
            )
            self.selectedFrameID = chosenFrameID
            if session.currentFile == nil && self.pendingTransientStop == nil {
                self.navigateToActivePausedLocation(for: session)
            }
            self.loadFrameScopedInspection(session: session, frameID: chosenFrameID)
            if shouldFetchExceptionHelper {
                self.commitFetchedExceptionHelper(helper, sessionID: sessionID, stopGeneration: stopGeneration)
            }
            self.historicalNavigationState = navState
            self.exceptionCapabilities = exCaps
            self.loadedInspectionStop = InspectionStop(sessionID: sessionID, stopGeneration: stopGeneration)
        }
    }

    private var inspectionRoots: [(name: String, reference: UInt64)] {
        var roots = (locals + autos).map { ($0.name, $0.variablesReference) }
        roots += watches.filter { !$0.isStale }.map { ($0.expression, $0.variablesReference) }
        roots += pinnedDataTips.filter(\.isAvailable).map { ($0.expression, $0.variablesReference) }
        return roots
    }

    private func rememberExpandedRoots() {
        guard let session = activeSessionID, let frame = selectedFrame else { return }
        let names = Set(inspectionRoots.compactMap { root in
            expandedVariableChildren[root.reference] == nil ? nil : root.name
        })
        expandedRoots = names.isEmpty ? nil : (session, frame.methodSignature, names)
    }

    private func loadFrameScopedInspection(session: DebugSessionSnapshot, frameID: Int64?) {
        guard let backend else { return }
        frameRevision &+= 1
        let revision = frameRevision
        let generation = attachGeneration
        let sessionID = session.sessionId
        let stop = session.stopGeneration
        expandedVariableChildren.removeAll()
        expandingVariableRefs.removeAll()
        variableExpansionErrors.removeAll()
        setVariableError = nil
        let frame = callStack.first { $0.frameID == frameID }
        let file = frame == nil ? session.currentFile : frame?.sourceFile
        let line = frame == nil ? session.currentLine : frame?.sourceLine
        let sourceText = frameID == nil ? nil : file.flatMap { sourceTextForFile?($0) }
        typealias Inspection = (DebugVariablesSnapshot?, [DebugWatchEntry], [PinnedDataTipRecord])
        let fetch: @Sendable () -> Inspection = {
            let variables = frameID.flatMap {
                backend.getVariables(sessionID: sessionID, stopGeneration: stop, frameID: $0,
                                     sourceFile: file, pausedLine: line, sourceText: sourceText)
            }
            let watches = backend.listWatches(sessionID: sessionID, stopGeneration: stop, frameID: frameID)
            let pinned = backend.listPinnedDatatips(sessionID: sessionID, stopGeneration: stop, frameID: frameID, currentFile: nil)
            return (variables, watches, pinned)
        }
        let apply: @MainActor (Inspection) -> Void = { [weak self] result in
            guard let self, self.attachGeneration == generation, self.frameRevision == revision,
                  self.matchesActivePausedContext(sessionID: sessionID, stopGeneration: stop, frameID: frameID) else { return }
            if let variables = result.0, variables.sessionID == sessionID,
               variables.stopGeneration == stop, variables.frameID == frameID {
                self.locals = variables.locals
                self.autos = variables.autos
            } else {
                self.locals = []
                self.autos = []
            }
            self.watches = result.1
            self.pinnedDataTips = result.2
            defer { self.expandedRoots = nil }
            if let roots = self.expandedRoots, roots.session == sessionID, roots.method == frame?.methodSignature {
                for root in self.inspectionRoots where root.reference != 0 && roots.names.contains(root.name)
                    && self.expandedVariableChildren[root.reference] == nil {
                    self.expandVariable(reference: root.reference, ancestors: [])
                }
            }
        }
        if backend.prefersAsyncBlockingCalls {
            Task { apply(await Task.detached(priority: .userInitiated, operation: fetch).value) }
        } else {
            apply(fetch())
        }
    }

    private func refreshCallStackPreservingSelection() {
        guard let backend, let session = activeSession, !isHistoricalMode, session.stage == .paused else { return }
        stackRevision &+= 1
        let revision = stackRevision
        let generation = attachGeneration
        let threadID = selectedThreadID ?? session.activeThreadId ?? 0
        let justMine = justMyCode
        let external = showExternalCode
        let fetch: @Sendable () -> [DebugStackFrame] = {
            backend.getCallStack(sessionID: session.sessionId, stopGeneration: session.stopGeneration,
                                 threadID: threadID, justMyCode: justMine, showExternalCode: external)
        }
        let apply: @MainActor ([DebugStackFrame]) -> Void = { [weak self] stack in
            guard let self, self.attachGeneration == generation, self.stackRevision == revision,
                  self.matchesActivePausedContext(sessionID: session.sessionId, stopGeneration: session.stopGeneration) else { return }
            self.callStack = stack
            let chosen = self.resolveChosenFrameID(loadedStack: stack, session: session, preserveSelection: true)
            self.selectedFrameID = chosen
            self.loadFrameScopedInspection(session: session, frameID: chosen)
            self.invalidateAIContextPreviewIfContextChanged(previousSignature: self.aiContextSignature)
        }
        if backend.prefersAsyncBlockingCalls {
            Task { apply(await Task.detached(priority: .userInitiated, operation: fetch).value) }
        } else {
            apply(fetch())
        }
    }

    public func selectThread(_ threadID: Int64) {
        guard !isHistoricalMode, activeSession?.stage == .paused, backend != nil else { return }
        selectedThreadID = threadID
        selectedFrameID = nil
        frameRevision &+= 1
        callStack = []
        locals = []
        autos = []
        activeVisualizerRequest = nil
        dismissHoverDataTip()
        refreshCallStackPreservingSelection()
    }

    public func selectFrame(_ frameID: Int64, navigateToSource: Bool = true) {
        guard let frame = callStack.first(where: { $0.frameID == frameID }) else { return }
        if !isHistoricalMode && selectedFrameID != frameID {
            locals = []
            autos = []
            activeVisualizerRequest = nil
        }
        selectedFrameID = frameID
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
        if navigateToSource, let file = frame.sourceFile, let line = frame.sourceLine {
            onOpenLocation?(file, line, frame.sourceColumn)
        }
        if !isHistoricalMode, let session = activeSession, session.stage == .paused {
            loadFrameScopedInspection(session: session, frameID: frameID)
        }
        invalidateAIContextPreviewIfContextChanged(previousSignature: aiContextSignature)
    }

    public func toggleShowExternalCode() {
        showExternalCode.toggle()
    }

    // MARK: - Variables

    // Keep speculative expansions private until the search has a matching path.
    func searchVariables(_ roots: [DebugVariableNode], query: String, depth: Int) async -> [String]? {
        let context = currentLiveStopContext()
        let revision = frameRevision
        let generation = attachGeneration
        func valid() -> Bool {
            !Task.isCancelled && generation == attachGeneration && revision == frameRevision
                && currentLiveStopContext() == context
        }
        let search = DebugVariableSearch(query: query, hexadecimal: hexadecimalDisplay, expanded: [:])
        var children = expandedVariableChildren
        if let context, let backend, depth > 1 {
            var level = [(roots, [UInt64]())]
            var visited = Set<UInt64>()
            for _ in 1..<depth {
                var next = [([DebugVariableNode], [UInt64])]()
                for (nodes, ancestors) in level {
                    for node in nodes where node.hasChildren {
                        let ref = node.variablesReference
                        guard ref != 0, visited.insert(ref).inserted else { continue }
                        if children[ref] == nil {
                            guard valid() else { return nil }
                            guard !node.id.hasPrefix("raw:"), !node.id.hasPrefix("more:") else { continue }
                            let result = await Task.detached(priority: .userInitiated) {
                                backend.expandVariable(sessionID: context.sessionID, stopGeneration: context.stopGeneration,
                                                       variablesReference: ref, ancestorRefs: ancestors)
                            }.value
                            guard valid() else { return nil }
                            if result.count == 1, let only = result.first, only.errorMessage != nil,
                               !only.hasChildren, only.variablesReference == 0 { continue }
                            children[ref] = result
                        }
                        if let nodes = children[ref] { next.append((nodes, ancestors + [ref])) }
                    }
                }
                level = next
                if level.isEmpty { break }
            }
        }
        guard valid() else { return nil }
        let rows = DebugVariableTreeSupport.flattenTree(roots: roots, expandedChildren: children,
            expandingRefs: [], expansionErrors: [:], maxDepth: depth - 1)
        let hits = rows.filter { row in
            let node = row.node
            return search.matches(node.name, node.value, node.typeName, node.errorMessage, 0)
        }
        for ref in Set(hits.flatMap(\.ancestors)) where expandedVariableChildren[ref] == nil {
            expandedVariableChildren[ref] = children[ref]
            variableExpansionErrors.removeValue(forKey: ref)
        }
        return hits.map(\.id)
    }

    public func expandVariable(reference: UInt64, ancestors: [UInt64]) {
        guard !isHistoricalMode, let session = activeSession, session.stage == .paused, let backend else { return }
        guard !expandingVariableRefs.contains(reference) else { return }
        let sessionID = session.sessionId
        let stopGeneration = session.stopGeneration
        let frameID = selectedFrameID ?? session.activeFrameId ?? callStack.first?.frameID
        expandingVariableRefs.insert(reference)
        variableExpansionErrors.removeValue(forKey: reference)
        if backend.prefersAsyncBlockingCalls {
            let generation = attachGeneration
            let revision = frameRevision
            Task { @MainActor [weak self] in
                let nodes = await Task.detached(priority: .userInitiated) {
                    backend.expandVariable(
                        sessionID: sessionID,
                        stopGeneration: stopGeneration,
                        variablesReference: reference,
                        ancestorRefs: ancestors
                    )
                }.value
                guard let self, self.attachGeneration == generation, self.frameRevision == revision else { return }
                self.expandingVariableRefs.remove(reference)
                self.applyExpandedVariableNodes(
                    nodes,
                    reference: reference,
                    sessionID: sessionID,
                    stopGeneration: stopGeneration,
                    frameID: frameID
                )
            }
            return
        }
        let nodes = backend.expandVariable(
            sessionID: sessionID,
            stopGeneration: stopGeneration,
            variablesReference: reference,
            ancestorRefs: ancestors
        )
        expandingVariableRefs.remove(reference)
        applyExpandedVariableNodes(
            nodes,
            reference: reference,
            sessionID: sessionID,
            stopGeneration: stopGeneration,
            frameID: frameID
        )
    }

    private func applyExpandedVariableNodes(
        _ nodes: [DebugVariableNode],
        reference: UInt64,
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64?
    ) {
        guard matchesActivePausedContext(
            sessionID: sessionID,
            stopGeneration: stopGeneration,
            frameID: frameID
        ) else { return }
        if nodes.count == 1,
           let only = nodes.first,
           let error = trimmedOrNil(only.errorMessage ?? ""),
           only.variablesReference == 0,
           !only.hasChildren {
            variableExpansionErrors[reference] = error
            expandedVariableChildren.removeValue(forKey: reference)
        } else {
            expandedVariableChildren[reference] = nodes
            variableExpansionErrors.removeValue(forKey: reference)
        }
    }

    public func collapseVariable(reference: UInt64) {
        var pending: [UInt64] = [reference]
        var removed = Set<UInt64>()
        while let current = pending.popLast() {
            guard removed.insert(current).inserted else { continue }
            if let children = expandedVariableChildren[current] {
                for child in children where child.variablesReference != 0 {
                    pending.append(child.variablesReference)
                }
            }
        }
        // A back edge or shared child may still be visible through another root.
        if removed.count > 1 {
            var visible = inspectionRoots.map(\.reference)
            visible += [quickWatchResult?.variablesReference, activeHoverDataTip?.variablesReference].compactMap { $0 }
            var visited = Set<UInt64>()
            while let ref = visible.popLast() {
                guard ref != 0, ref != reference, visited.insert(ref).inserted else { continue }
                removed.remove(ref)
                if let children = expandedVariableChildren[ref] {
                    visible.append(contentsOf: children.lazy.map(\.variablesReference))
                }
            }
        }
        for ref in removed {
            expandedVariableChildren.removeValue(forKey: ref)
            variableExpansionErrors.removeValue(forKey: ref)
            expandingVariableRefs.remove(ref)
        }
    }

    @discardableResult
    public func setVariableValue(
        parentReference: UInt64,
        name: String,
        value: String
    ) -> DebugVariableNode? {
        guard !isHistoricalMode else {
            setVariableError = "Variables cannot be changed while viewing historical snapshots."
            return nil
        }
        guard let session = activeSession, session.stage == .paused, let backend else {
            setVariableError = "Variables can only be changed while paused in a live debug session."
            return nil
        }
        guard let frameID = selectedFrameID else {
            setVariableError = "Select a paused frame before editing a variable."
            return nil
        }
        let node = backend.setVariable(
            sessionID: session.sessionId,
            stopGeneration: session.stopGeneration,
            frameID: frameID,
            parentVariablesReference: parentReference,
            name: name,
            value: value
        )
        guard matchesActivePausedContext(
            sessionID: session.sessionId,
            stopGeneration: session.stopGeneration,
            frameID: frameID
        ) else {
            setVariableError = "The debugger state changed; the variable value was not changed."
            return nil
        }
        if let error = trimmedOrNil(node.errorMessage ?? "") {
            setVariableError = error
            return nil
        }
        setVariableError = nil

        let hoverWasExpanded = activeHoverDataTip.map { expandedVariableChildren[$0.variablesReference] != nil } ?? false
        rememberExpandedRoots()
        loadFrameScopedInspection(session: session, frameID: frameID)
        if isQuickWatchOpen { reevaluateQuickWatch() }
        if parentReference == 0 {
            for index in locals.indices where locals[index].name == name { locals[index].value = node.value }
            for index in autos.indices where autos[index].name == name { autos[index].value = node.value }
            for index in watches.indices where watches[index].expression == name { watches[index].value = node.value }
        } else if let tip = activeHoverDataTip, let anchor = hoverDataTipAnchor {
            requestHoverDataTip(expression: tip.expression, filePath: anchor.filePath, line: anchor.line) { [weak self] in
                guard hoverWasExpanded, let self, let ref = self.activeHoverDataTip?.variablesReference,
                      ref != 0, self.expandedVariableChildren[ref] == nil else { return }
                self.expandVariable(reference: ref, ancestors: [])
            }
        }
        if parentReference == 0, var tip = activeHoverDataTip, tip.expression == name {
            tip.value = node.value
            if !node.typeName.isEmpty { tip.typeName = node.typeName }
            tip.variablesReference = node.variablesReference
            tip.hasChildren = node.hasChildren
            tip.errorMessage = nil
            activeHoverDataTip = tip
        }
        return node
    }

    // MARK: - Watches & QuickWatch

    public func addWatch(_ expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHistoricalMode, let backend else { return }
        watches = backend.addWatch(expression: trimmed)
    }

    public func updateWatch(id: String, expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHistoricalMode, let backend else { return }
        watches = backend.updateWatch(id: id, expression: trimmed)
    }

    public func removeWatch(id: String) {
        guard let backend else { return }
        watches = backend.removeWatch(id: id)
    }

    public func clearWatches() {
        guard let backend else { return }
        watches = backend.clearWatches()
    }

    public func refreshWatch(id: String) {
        guard !isHistoricalMode, let backend else { return }
        if let session = activeSession, session.stage == .paused {
            let frameID = selectedFrameID ?? session.activeFrameId ?? callStack.first?.frameID
            let loaded = backend.listWatches(
                sessionID: session.sessionId,
                stopGeneration: session.stopGeneration,
                frameID: frameID
            )
            guard matchesActivePausedContext(
                sessionID: session.sessionId,
                stopGeneration: session.stopGeneration,
                frameID: frameID
            ) else { return }
            watches = loaded
        } else {
            let loaded = backend.listWatches(sessionID: activeSessionID, stopGeneration: nil, frameID: nil)
            if activeSessionID == nil || activeSession != nil {
                watches = loaded
            }
        }
    }

    public func openQuickWatch(expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        isQuickWatchOpen = true
        quickWatchExpression = trimmed
        quickWatchResult = nil
        guard !trimmed.isEmpty else { return }
        evaluateQuickWatch()
    }

    public func reevaluateQuickWatch() {
        quickWatchResult = nil
        evaluateQuickWatch()
    }

    private func evaluateQuickWatch() {
        let expression = quickWatchExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty else { return }
        guard let context = currentLiveStopContext(), let backend else {
            let session = activeSession
            quickWatchResult = DebugEvaluateResult(
                sessionID: session?.sessionId ?? 0,
                stopGeneration: session?.stopGeneration ?? 0,
                frameID: selectedFrameID ?? session?.activeFrameId ?? 0,
                expression: expression,
                errorMessage: "QuickWatch requires a paused debug session."
            )
            return
        }
        let result = backend.evaluateQuickWatch(
            sessionID: context.sessionID,
            stopGeneration: context.stopGeneration,
            frameID: context.frameID,
            expression: expression
        )
        guard isQuickWatchOpen,
              currentLiveStopContext() == context,
              result.sessionID == context.sessionID,
              result.stopGeneration == context.stopGeneration,
              result.frameID == context.frameID else {
            if isQuickWatchOpen { quickWatchResult = nil }
            return
        }
        quickWatchResult = result
    }

    public func promoteQuickWatchToWatch() {
        let expression = quickWatchExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty else {
            dismissQuickWatch()
            return
        }
        addWatch(expression)
        dismissQuickWatch()
    }

    public func dismissQuickWatch() {
        isQuickWatchOpen = false
        quickWatchExpression = ""
        quickWatchResult = nil
    }

    // MARK: - Value Visualizers (Text/JSON/XML & IEnumerable Collection Table)

    public func openVisualizer(for node: DebugVariableNode) {
        openVisualizer(
            expression: DebugVariableTreeSupport.copyableExpression(for: node),
            value: node.value,
            typeName: node.typeName,
            variablesReference: node.variablesReference,
            hasChildren: node.hasChildren
        )
    }

    public func openVisualizer(
        expression: String,
        value: String,
        typeName: String,
        variablesReference: UInt64 = 0,
        hasChildren: Bool = false
    ) {
        guard let kind = DebugVisualizerSupport.kind(
            forValue: value,
            typeName: typeName,
            variablesReference: variablesReference,
            hasChildren: hasChildren
        ) else {
            return
        }
        activeVisualizerRequest = DebugVisualizerRequest(
            kind: kind,
            expression: expression,
            value: value,
            typeName: typeName,
            variablesReference: variablesReference,
            hasChildren: hasChildren
        )
    }

    public func dismissVisualizer() {
        activeVisualizerRequest = nil
    }

    // MARK: - Hover & pinned DataTips

    public func requestHoverDataTip(
        expression: String,
        filePath: String,
        line: UInt32,
        suppressErrors: Bool = false,
        onPresented: (() -> Void)? = nil
    ) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let context = currentLiveStopContext(), let backend else {
            dismissHoverDataTip()
            return
        }
        hoverDataTipGeneration &+= 1
        let requestGeneration = hoverDataTipGeneration
        if backend.prefersAsyncBlockingCalls {
            let attachGen = attachGeneration
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    backend.evaluateHoverDatatip(
                        sessionID: context.sessionID,
                        stopGeneration: context.stopGeneration,
                        frameID: context.frameID,
                        expression: trimmed
                    )
                }.value
                guard let self,
                      self.attachGeneration == attachGen,
                      self.hoverDataTipGeneration == requestGeneration,
                      self.currentLiveStopContext() == context else {
                    return
                }
                guard let result,
                      result.sessionID == context.sessionID,
                      result.stopGeneration == context.stopGeneration,
                      result.frameID == context.frameID else {
                    if !suppressErrors {
                        self.activeHoverDataTip = nil
                    }
                    return
                }
                if suppressErrors, result.errorMessage != nil {
                    return
                }
                self.hoverDataTipAnchor = (filePath: filePath, line: line)
                self.activeHoverDataTip = result
                onPresented?()
            }
            return
        }
        if !suppressErrors {
            hoverDataTipAnchor = (filePath: filePath, line: line)
            activeHoverDataTip = nil
        }
        let result = backend.evaluateHoverDatatip(
            sessionID: context.sessionID,
            stopGeneration: context.stopGeneration,
            frameID: context.frameID,
            expression: trimmed
        )
        guard hoverDataTipGeneration == requestGeneration,
              currentLiveStopContext() == context else { return }
        if !suppressErrors {
            guard hoverDataTipAnchor?.filePath == filePath,
                  hoverDataTipAnchor?.line == line else { return }
        }
        guard let result,
              result.sessionID == context.sessionID,
              result.stopGeneration == context.stopGeneration,
              result.frameID == context.frameID else {
            if !suppressErrors {
                activeHoverDataTip = nil
            }
            return
        }
        if suppressErrors, result.errorMessage != nil {
            return
        }
        hoverDataTipAnchor = (filePath: filePath, line: line)
        activeHoverDataTip = result
        onPresented?()
    }

    public func dismissHoverDataTip() {
        hoverDataTipGeneration &+= 1
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
    }

    public func pinnedDataTipsForFile(_ filePath: String) -> [PinnedDataTipRecord] {
        pinnedDataTips
            .filter { DiagnosticTargetIdentity.pathsMatch($0.canonicalPath, filePath) }
            .sorted { ($0.line, $0.id) < ($1.line, $1.id) }
    }

    public func pinDataTip(filePath: String, line: UInt32, expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHistoricalMode, let backend else { return }
        let canonical = DiagnosticTargetIdentity.canonicalPath(filePath)
        pinnedDataTips = backend.pinDatatip(canonicalPath: canonical, line: line, expression: trimmed)
    }

    public func unpinDataTip(id: String) {
        guard let backend else { return }
        pinnedDataTips = backend.unpinDatatip(id: id)
    }

    public func clearAllPinnedDataTips() {
        guard let backend else { return }
        pinnedDataTips = backend.clearPinnedDatatips()
    }

    public func updatePinnedDataTipNote(id: String, note: String) {
        guard let backend else { return }
        pinnedDataTips = backend.updatePinnedDatatip(
            id: id,
            note: note,
            offsetX: nil,
            offsetY: nil,
            collapsed: nil
        )
    }

    public func updatePinnedDataTipPosition(id: String, offsetX: Double, offsetY: Double) {
        guard let backend else { return }
        pinnedDataTips = backend.updatePinnedDatatip(
            id: id,
            note: nil,
            offsetX: offsetX,
            offsetY: offsetY,
            collapsed: nil
        )
    }

    public func togglePinnedDataTipCollapsed(id: String) {
        guard let backend else { return }
        let current = pinnedDataTips.first(where: { $0.id == id })?.collapsed ?? false
        pinnedDataTips = backend.updatePinnedDatatip(
            id: id,
            note: nil,
            offsetX: nil,
            offsetY: nil,
            collapsed: !current
        )
    }

    // MARK: - Debug Console & Immediate

    private func appendConsoleEntry(_ entry: DebugConsoleEntry) {
        appendConsoleEntries([entry], sessionID: entry.sessionId)
    }

    /// Appends in sequence order and publishes once. An Immediate result can be
    /// added before an older batch is drained, so that batch is inserted in place.
    private func appendConsoleEntries(_ entries: [DebugConsoleEntry], sessionID: UInt64) {
        updateCache(sessionID) { cache in
            for entry in entries where entry.seq > cache.clearedConsoleSeq {
                if entry.seq > (cache.console.last?.seq ?? 0) || cache.console.isEmpty {
                    cache.console.append(entry)
                    continue
                }
                var low = 0
                var high = cache.console.count
                while low < high {
                    let middle = (low + high) / 2
                    if cache.console[middle].seq < entry.seq { low = middle + 1 } else { high = middle }
                }
                if low == cache.console.count || cache.console[low].seq != entry.seq {
                    cache.console.insert(entry, at: low)
                }
            }
            if cache.console.count > Self.consoleLimit {
                cache.console.removeFirst(cache.console.count - Self.consoleLimit)
            }
        }
        if sessionID == activeSessionID {
            consoleEntries = sessionCaches[sessionID]?.console ?? []
        }
    }

    private func mergeConsoleEntries(sessionID: UInt64, queried: [DebugConsoleEntry]) {
        appendConsoleEntries(queried.sorted { $0.seq < $1.seq }, sessionID: sessionID)
    }

    public func submitImmediateExpression() {
        let trimmed = immediateInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            immediatePromptError = nil
            return
        }
        guard isImmediatePromptEnabled, let backend, let context = currentLiveStopContext() else {
            immediatePromptError = "Immediate Window requires a paused debug session."
            return
        }
        let entry = backend.evaluateImmediate(
            sessionID: context.sessionID,
            stopGeneration: context.stopGeneration,
            frameID: context.frameID,
            expression: trimmed
        )
        guard currentLiveStopContext() == context, entry.sessionId == context.sessionID else {
            immediatePromptError = "The debugger state changed before the expression was evaluated."
            return
        }
        appendConsoleEntry(entry)
        if entry.category == .replError {
            immediatePromptError = trimmedOrNil(entry.message) ?? "The expression could not be evaluated."
            return
        }
        immediateInput = ""
        immediatePromptError = nil
        immediateHistoryIndex = nil
        if immediateHistory.last != trimmed {
            immediateHistory.append(trimmed)
        }
        updateCache(context.sessionID) { $0.immediateHistory = immediateHistory }
    }

    public func recallPreviousImmediateCommand() {
        guard !immediateHistory.isEmpty else { return }
        immediatePromptError = nil
        if let index = immediateHistoryIndex {
            let previous = max(0, index - 1)
            immediateHistoryIndex = previous
            immediateInput = immediateHistory[previous]
        } else {
            let last = immediateHistory.count - 1
            immediateHistoryIndex = last
            immediateInput = immediateHistory[last]
        }
    }

    public func recallNextImmediateCommand() {
        guard let index = immediateHistoryIndex else { return }
        immediatePromptError = nil
        if index + 1 < immediateHistory.count {
            let next = index + 1
            immediateHistoryIndex = next
            immediateInput = immediateHistory[next]
        } else {
            immediateHistoryIndex = nil
            immediateInput = ""
        }
    }

    public func clearConsole() {
        if let sessionID = activeSessionID, let backend {
            let cleared = backend.clearConsole(sessionID: sessionID)
            updateCache(sessionID) { cache in
                cache.clearedConsoleSeq = max(cache.clearedConsoleSeq, cleared)
                cache.console = []
            }
            consoleEntries = []
        } else {
            consoleEntries = []
        }
    }

    // MARK: - PerfTips

    public func focusDiagnosticToolsForPerfTip(sessionID: UInt64? = nil, stopGeneration: UInt64? = nil) {
        activeDiagnosticTab = .events
        guard let id = sessionID ?? activeSessionID, let backend else {
            onRequestDiagnosticTools?(sessionID ?? activeSessionID ?? 0)
            return
        }
        let stop = stopGeneration ?? activeSession?.stopGeneration
        if activeSessionID != id { selectSession(sessionID: id) }
        guard activeSessionID == id else { return }
        activeDiagnosticTab = .events
        defer { onRequestDiagnosticTools?(id) }
        let retained = backend.queryTimeline(sessionID: id, categories: [], search: nil, rangeStartMs: nil, rangeEndMs: nil)
        updateCache(id) { $0.timeline = retained.events.sorted { $0.id < $1.id } }
        guard let snapshot = backend.listHistoricalSnapshots(sessionID: id).first(where: { $0.stopGeneration == stop }),
              let event = retained.events.first(where: { $0.sessionId == id && $0.snapshotId == snapshot.snapshotID }),
              let elapsed = event.elapsedMs else {
            setSelectedTimeRange(nil)
            selectedTimelineEventID = nil
            perfTipIntervalMessage = "The PerfTip interval is unavailable or has been evicted."
            return
        }
        timelineCategoryFilters = []
        timelineSearchQuery = ""
        let start = event.relativeMs >= elapsed ? event.relativeMs - elapsed : 0
        setSelectedTimeRange(start...event.relativeMs)
        selectTimelineEvent(id: event.id)
        if let retainedFrom = retained.retainedFromMs, retainedFrom > start {
            perfTipIntervalMessage = "Part of this PerfTip interval was evicted; only retained diagnostics are shown."
        }
    }

    // MARK: - Diagnostic Tools: Events & Telemetry

    private func matchesTimelineFilters(_ event: DiagnosticTimelineEvent) -> Bool {
        if !timelineCategoryFilters.isEmpty && !timelineCategoryFilters.contains(event.category) {
            return false
        }
        let query = timelineSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let matchesText = event.title.localizedCaseInsensitiveContains(query)
                || event.detail.localizedCaseInsensitiveContains(query)
                || event.category.displayName.localizedCaseInsensitiveContains(query)
            if !matchesText { return false }
        }
        if let range = selectedTimeRangeMs {
            if event.relativeMs < range.lowerBound || event.relativeMs > range.upperBound { return false }
        }
        return true
    }

    public func refreshTimeline() {
        guard let sessionID = activeSessionID, let backend else {
            timelineEvents = []
            timelineEvictedCount = 0
            timelineRetainedFromMs = nil
            timelineOutputEvictedCount = 0
        timelineOutputEvictedCount = 0
            selectedTimelineEventID = nil
            return
        }
        // Query unfiltered and replace the cache, so evicted events do not come back
        // and changing a filter cannot lose events.
        let result = backend.queryTimeline(
            sessionID: sessionID,
            categories: [],
            search: nil,
            rangeStartMs: nil,
            rangeEndMs: nil
        )
        guard activeSessionID == sessionID else { return }
        updateCache(sessionID) { $0.timeline = result.events.sorted { $0.id < $1.id } }
        timelineEvictedCount = result.evictedCount
        timelineRetainedFromMs = result.retainedFromMs
        timelineOutputEvictedCount = result.outputEvictedCount
        applyTimelineFilters(sessionID: sessionID)
    }

    /// A stop whose history was never saved, or has since been dropped (#850).
    /// The latest stop of a paused session may still be capturing, so it waits.
    public func isMissingHistoricalSnapshot(_ event: DiagnosticTimelineEvent) -> Bool {
        guard event.snapshotId == nil, Self.isStopEvent(event) else { return false }
        guard sessions.first(where: { $0.sessionId == event.sessionId })?.stage == .paused else { return true }
        let events = sessionCaches[event.sessionId]?.timeline ?? timelineEvents
        return events.last(where: Self.isStopEvent)?.id != event.id
    }

    /// The timeline rows Rust records for a debugger stop.
    private static func isStopEvent(_ event: DiagnosticTimelineEvent) -> Bool {
        switch event.category {
        case .breakpoint, .step, .exception: true
        case .lifecycle: event.title == "Paused at entry" || event.title == "Debugger paused"
        default: false
        }
    }

    public func selectTimelineEvent(id: UInt64) {
        selectedTimelineEventID = timelineEvents.contains(where: { $0.id == id }) ? id : nil
    }

    private func sampleInSelectedRange(_ sample: DiagnosticTelemetrySample) -> Bool {
        guard let range = selectedTimeRangeMs else { return true }
        return sample.relativeMs >= range.lowerBound && sample.relativeMs <= range.upperBound
    }

    private func mergeTelemetrySamples(_ samples: [DiagnosticTelemetrySample]) -> [DiagnosticTelemetrySample] {
        var byKey: [String: DiagnosticTelemetrySample] = [:]
        for sample in samples {
            byKey["\(sample.timestampMs)|\(sample.relativeMs)"] = sample
        }
        let sorted = byKey.values.sorted { ($0.relativeMs, $0.timestampMs) < ($1.relativeMs, $1.timestampMs) }
        return Array(sorted.suffix(Self.telemetryLimit))
    }

    public func refreshTelemetry() {
        guard let sessionID = activeSessionID, let backend else {
            telemetrySamples = []
            return
        }
        let loaded = backend.telemetrySamples(
            sessionID: sessionID,
            rangeStartMs: selectedTimeRangeMs?.lowerBound,
            rangeEndMs: selectedTimeRangeMs?.upperBound
        )
        guard activeSessionID == sessionID else { return }
        let combined = mergeTelemetrySamples(((sessionCaches[sessionID]?.telemetry ?? [])) + loaded)
        updateCache(sessionID) { $0.telemetry = combined }
        telemetrySamples = combined.filter { sampleInSelectedRange($0) }
    }

    public func toggleTelemetryRecording() {
        guard let session = activeSession, let backend else { return }
        let newValue = !isTelemetryRecording
        backend.setTelemetryRecording(sessionID: session.sessionId, recording: newValue)
        guard activeSessionID == session.sessionId else { return }
        isTelemetryRecording = newValue
        updateCache(session.sessionId) { $0.isRecordingTelemetry = newValue }
    }

    public func setSelectedTimeRange(_ range: ClosedRange<UInt64>?) {
        selectedTimeRangeMs = range
        timeRangeSessionID = activeSessionID
        perfTipIntervalMessage = nil
        refreshMemorySnapshots()
        refreshTimeline()
        refreshTelemetry()
        refreshCPUProfile()
    }

    // MARK: - Diagnostic Tools: CPU

    public func toggleCPUProfiling() {
        guard let sessionID = activeSessionID, let backend else { return }
        let target = !isCPUProfilingRecording
        let enabled = backend.setCPUProfiling(sessionID: sessionID, enabled: target)
        guard activeSessionID == sessionID else { return }
        if enabled {
            isCPUProfilingRecording = target
        } else {
            isCPUProfilingRecording = false
        }
        updateCache(sessionID) { $0.isRecordingCPU = isCPUProfilingRecording }
        refreshCPUProfile(syncRecording: false)
    }

    public func refreshCPUProfile() {
        refreshCPUProfile(syncRecording: true)
    }

    private func refreshCPUProfile(syncRecording: Bool) {
        guard let sessionID = activeSessionID, let backend else {
            cpuProfileSnapshot = nil
            if syncRecording { isCPUProfilingRecording = false }
            return
        }
        let snapshot = backend.getCPUProfile(
            sessionID: sessionID,
            rangeStartMs: selectedTimeRangeMs?.lowerBound,
            rangeEndMs: selectedTimeRangeMs?.upperBound,
            justMyCode: justMyCode,
            showExternalCode: cpuShowExternalCode
        )
        guard activeSessionID == sessionID else { return }
        cpuProfileSnapshot = snapshot
        if syncRecording {
            isCPUProfilingRecording = snapshot.isRecording
            updateCache(sessionID) { $0.isRecordingCPU = snapshot.isRecording }
        } else {
            updateCache(sessionID) { $0.isRecordingCPU = isCPUProfilingRecording }
        }
    }

    public func toggleCPUShowExternalCode() {
        cpuShowExternalCode.toggle()
    }

    // MARK: - Diagnostic Tools: Memory

    private func recompareSelectedMemorySnapshotIfNeeded() {
        guard let sessionID = activeSessionID,
              backend != nil,
              selectedMemorySnapshotID != nil else { return }
        guard activeSessionID == sessionID else { return }
        compareMemorySnapshots(
            snapshotID: selectedMemorySnapshotID!,
            baselineID: baselineMemorySnapshotID
        )
    }

    public func takeMemorySnapshot() {
        guard let sessionID = activeSessionID, let backend else { return }
        if backend.prefersAsyncBlockingCalls {
            let generation = attachGeneration
            Task { @MainActor [weak self] in
                let summary = await Task.detached(priority: .userInitiated) {
                    backend.takeMemorySnapshot(sessionID: sessionID)
                }.value
                guard let self, self.attachGeneration == generation, self.activeSessionID == sessionID else { return }
                self.applyMemorySnapshotSummary(summary)
            }
            return
        }
        let summary = backend.takeMemorySnapshot(sessionID: sessionID)
        guard activeSessionID == sessionID else { return }
        applyMemorySnapshotSummary(summary)
    }

    private func applyMemorySnapshotSummary(_ summary: MemorySnapshotSummary) {
        guard summary.snapshotID != 0 else { return }
        removedMemorySnapshotID = summary.removedSnapshotID
        if let removed = summary.removedSnapshotID {
            memorySnapshots.removeAll { $0.snapshotID == removed }
            if baselineMemorySnapshotID == removed { baselineMemorySnapshotID = nil }
        }
        if let range = selectedTimeRangeMs, !range.contains(summary.relativeMs) { return }
        if let index = memorySnapshots.firstIndex(where: { $0.snapshotID == summary.snapshotID }) {
            memorySnapshots[index] = summary
        } else {
            memorySnapshots.append(summary)
        }
        memorySnapshots.sort { $0.snapshotID < $1.snapshotID }
        selectedMemorySnapshotID = summary.snapshotID
        memoryComparison = nil
    }

    public func compareMemorySnapshots(snapshotID: UInt64, baselineID: UInt64?) {
        guard let sessionID = activeSessionID, let backend else {
            memoryComparison = nil
            return
        }
        selectedMemorySnapshotID = snapshotID
        baselineMemorySnapshotID = baselineID
        let comparison = backend.compareMemorySnapshots(
            sessionID: sessionID,
            snapshotID: snapshotID,
            baselineSnapshotID: baselineID,
            search: trimmedOrNil(memorySearchQuery),
            hideSystemTypes: memoryHideSystemTypes
        )
        guard activeSessionID == sessionID else { return }
        if comparison.sessionID == sessionID {
            memoryComparison = comparison
        } else {
            memoryComparison = nil
        }
    }

    public func refreshMemorySnapshots() {
        guard let sessionID = activeSessionID, let backend else {
            memorySnapshots = []
            selectedMemorySnapshotID = nil
            baselineMemorySnapshotID = nil
            removedMemorySnapshotID = nil
            memoryComparison = nil
            return
        }
        let loaded = backend.listMemorySnapshots(sessionID: sessionID)
        guard activeSessionID == sessionID else { return }
        memorySnapshots = loaded.filter { snapshot in
            selectedTimeRangeMs.map { $0.contains(snapshot.relativeMs) } ?? true
        }.sorted { $0.snapshotID < $1.snapshotID }
        if let selected = selectedMemorySnapshotID, !memorySnapshots.contains(where: { $0.snapshotID == selected }) {
            selectedMemorySnapshotID = nil
            memoryComparison = nil
        }
        if let baseline = baselineMemorySnapshotID, !memorySnapshots.contains(where: { $0.snapshotID == baseline }) {
            baselineMemorySnapshotID = nil
        }
    }

    // MARK: - Hot Reload

    public func applyCodeChanges(updatedFiles: [DebugEnvVar]) {
        guard let session = activeSession, let backend else { return }
        let sessionID = session.sessionId
        if backend.prefersAsyncBlockingCalls {
            let generation = attachGeneration
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    backend.applyHotReload(sessionID: sessionID, updatedFiles: updatedFiles)
                }.value
                guard let self, self.attachGeneration == generation else { return }
                self.updateCache(sessionID) { $0.hotReload = result }
                guard self.activeSessionID == sessionID else { return }
                self.lastHotReloadResult = result
                self.applyHotReloadPromptState(result)
            }
            return
        }
        let result = backend.applyHotReload(sessionID: sessionID, updatedFiles: updatedFiles)
        guard activeSessionID == sessionID else { return }
        updateCache(sessionID) { $0.hotReload = result }
        lastHotReloadResult = result
        applyHotReloadPromptState(result)
    }

    public func handleDocumentSaved(filePath: String, text: String) {
        guard hotReloadOnFileSave else { return }
        guard let session = activeSession else { return }
        guard session.stage == .running || session.stage == .paused else { return }
        let canonical = DiagnosticTargetIdentity.canonicalPath(filePath)
        applyCodeChanges(updatedFiles: [DebugEnvVar(key: canonical, value: text)])
    }

    public func rebuildAndRestartAfterRudeEdit() {
        pendingRudeEditResult = nil
        if let hook = onRequestBuildForLaunch,
           let request = lastLaunchRequest ?? defaultLaunchRequest {
            guard !isLaunchHookPending, !isLaunchingSession, !isStoppingLaunch else { return }
            launchGeneration &+= 1
            let launch = launchGeneration
            isLaunchHookPending = true
            let generation = attachGeneration
            hook(request.projectPath, request.targetPath, request.framework) { [weak self] success, errorMessage in
                guard let self, self.attachGeneration == generation, self.launchGeneration == launch, self.isLaunchHookPending else { return }
                self.isLaunchHookPending = false
                if success {
                    self.restartActiveSession()
                } else {
                    self.lastErrorMessage = self.trimmedOrNil(errorMessage ?? "") ?? "Build failed before restarting the debugger."
                }
            }
            return
        }
        restartActiveSession()
    }

    public func continueEditingAfterRudeEdit() {
        pendingRudeEditResult = nil
    }

    // MARK: - Historical snapshots

    private func applyHistoricalSnapshot(
        _ snapshot: DebugHistoricalSnapshot,
        refreshNavigation: Bool
    ) {
        activeHistoricalSnapshot = snapshot
        if refreshNavigation, let backend, activeSessionID == snapshot.sessionID {
            historicalNavigationState = backend.historicalNavigationState(sessionID: snapshot.sessionID)
        }
        callStack = snapshot.frames
        if let threadID = snapshot.activeThreadID {
            threads = [
                DebugThreadInfo(
                    id: threadID,
                    name: "Thread \(threadID)",
                    topFrameLocation: snapshot.frames.first?.methodSignature,
                    isActive: true
                )
            ]
            selectedThreadID = threadID
        } else {
            threads = []
            selectedThreadID = snapshot.frames.first?.threadID
        }
        selectedFrameID = snapshot.frames.first?.frameID
        locals = snapshot.locals
        autos = snapshot.autos
        expandedVariableChildren.removeAll()
        expandingVariableRefs.removeAll()
        variableExpansionErrors.removeAll()
        setVariableError = nil
        activeExceptionHelper = nil
        selectedInnerExceptionIndex = nil
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
        if isQuickWatchOpen { quickWatchResult = nil }
        activePerfTipElapsedMs = snapshot.elapsedMs
        if let frame = snapshot.frames.first,
           let file = frame.sourceFile,
           let line = frame.sourceLine,
           !file.isEmpty,
           line > 0 {
            onOpenLocation?(file, line, frame.sourceColumn)
        } else if let file = snapshot.sourceFile,
                  let line = snapshot.sourceLine,
                  !file.isEmpty,
                  line > 0 {
            onOpenLocation?(file, line, nil)
        }
        invalidateAIContextPreviewIfContextChanged(previousSignature: aiContextSignature)
    }

    public func stepBackward() {
        guard let session = activeSession, let backend else { return }
        let snapshot = backend.stepBackward(sessionID: session.sessionId)
        guard activeSessionID == session.sessionId else { return }
        historicalNavigationState = backend.historicalNavigationState(sessionID: session.sessionId)
        guard let snapshot else { return }
        applyHistoricalSnapshot(snapshot, refreshNavigation: false)
    }

    public func stepForward() {
        guard let session = activeSession, let backend else { return }
        let wasHistorical = isHistoricalMode
        let snapshot = backend.stepForward(sessionID: session.sessionId)
        guard activeSessionID == session.sessionId else { return }
        historicalNavigationState = backend.historicalNavigationState(sessionID: session.sessionId)
        if let snapshot {
            applyHistoricalSnapshot(snapshot, refreshNavigation: false)
            return
        }
        guard wasHistorical else { return }
        let previousNavigation = historicalNavigationState
        historicalNavigationState = HistoricalNavigationState(
            activeSnapshotIndex: nil,
            totalSnapshots: previousNavigation?.totalSnapshots ?? 0,
            evictedCount: previousNavigation?.evictedCount ?? 0,
            liveReverseExecutionSupported: previousNavigation?.liveReverseExecutionSupported ?? false,
            liveReverseExplanation: previousNavigation?.liveReverseExplanation ?? ""
        )
        activeHistoricalSnapshot = nil
        activePerfTipElapsedMs = session.stage == .paused ? session.elapsedSinceResumeMs : nil
        loadedInspectionStop = nil
        if session.stage == .paused {
            loadInspectionForActiveSession(preserveSelection: false)
            navigateToActivePausedLocation(for: session)
        } else {
            clearLiveInspectionState()
        }
        invalidateAIContextPreviewIfContextChanged(previousSignature: aiContextSignature)
    }

    public func activateHistoricalSnapshot(snapshotID: UInt64) {
        guard let session = activeSession, let backend else { return }
        let snapshot = backend.selectHistoricalSnapshot(sessionID: session.sessionId, snapshotID: snapshotID)
        guard activeSessionID == session.sessionId else { return }
        historicalNavigationState = backend.historicalNavigationState(sessionID: session.sessionId)
        guard let snapshot else { return }
        applyHistoricalSnapshot(snapshot, refreshNavigation: false)
    }

    public func returnToLiveDebugging() {
        guard isHistoricalMode else { return }
        guard let session = activeSession, let backend else {
            activeHistoricalSnapshot = nil
            return
        }
        historicalNavigationState = backend.returnToLive(sessionID: session.sessionId)
        activeHistoricalSnapshot = nil
        activePerfTipElapsedMs = session.stage == .paused ? session.elapsedSinceResumeMs : nil
        loadedInspectionStop = nil
        if session.stage == .paused {
            loadInspectionForActiveSession(preserveSelection: false)
            navigateToActivePausedLocation(for: session)
        } else {
            clearLiveInspectionState()
        }
        invalidateAIContextPreviewIfContextChanged(previousSignature: aiContextSignature)
    }

    // MARK: - AI debugging assistance

    public func configureAIProvider(_ status: DebugAIProviderStatus, reason: String? = nil) {
        aiProviderStatus = status
        if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            aiProviderStatusReason = reason
        } else {
            switch status {
            case .available:
                aiProviderStatusReason = nil
            case .notConfigured:
                aiProviderStatusReason = "No AI provider is configured in Settings."
            case .disabled:
                aiProviderStatusReason = "The configured AI provider is disabled."
            case .offline:
                aiProviderStatusReason = "The configured AI provider is offline."
            case .unavailable:
                aiProviderStatusReason = "The configured AI provider is unavailable."
            }
        }
        aiContextErrorMessage = nil
    }

    private func currentAIContextSignature() -> AIContextSignature {
        AIContextSignature(
            sessionID: activeSessionID,
            stopGeneration: activeSession?.stopGeneration,
            frameID: selectedFrameID ?? activeSession?.activeFrameId,
            stage: activeSession?.stage,
            historicalSnapshotID: activeHistoricalSnapshot?.snapshotID
        )
    }

    private func markAIContextPreviewStale() {
        guard activeAIContextPreview != nil else { return }
        isAIContextPreviewStale = true
    }

    private func invalidateAIContextPreviewIfContextChanged(previousSignature: AIContextSignature?) {
        guard activeAIContextPreview != nil, !isAIContextPreviewStale else { return }
        let current = currentAIContextSignature()
        if let previousSignature, previousSignature != current {
            isAIContextPreviewStale = true
        } else if let saved = aiContextSignature, saved != current {
            isAIContextPreviewStale = true
        }
    }

    private static let maxAIContextCharacters = 12_000
    private static let maxAIContextLocals = 20
    private static let maxAIContextFrames = 12
    private static let maxAIContextConsoleLines = 20
    private static let maxAIContextTimelineEvents = 20

    private func boundedText(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        let index = text.index(text.startIndex, offsetBy: limit)
        return (String(text[..<index]) + "…", true)
    }

    private func sourceSnippet(filePath: String, centerLine: UInt32?, radius: Int = 8) -> String? {
        let expanded = (filePath as NSString).expandingTildeInPath
        guard let text = try? String(contentsOfFile: expanded, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: .newlines)
        guard !lines.isEmpty else { return nil }
        let center: Int
        if let centerLine, centerLine > 0 {
            center = min(max(Int(centerLine) - 1, 0), lines.count - 1)
        } else {
            center = 0
        }
        let start = max(0, center - radius)
        let end = min(lines.count - 1, center + radius)
        guard start <= end else { return nil }
        var snippetLines: [String] = []
        for index in start...end {
            snippetLines.append("\(index + 1): \(lines[index])")
        }
        let joined = snippetLines.joined(separator: "\n")
        return boundedText(joined, limit: 4000).text
    }

    private func makeOptionalAIItems() -> (items: [DebugAIContextItem], truncated: Bool) {
        var items: [DebugAIContextItem] = []
        var truncated = false
        for (index, node) in locals.enumerated() {
            if index >= Self.maxAIContextLocals {
                truncated = true
                break
            }
            let detail = [node.typeName, node.value].filter { !$0.isEmpty }.joined(separator: " = ")
            items.append(
                DebugAIContextItem(
                    id: "locals:\(node.id)",
                    source: .locals,
                    title: "Local: \(node.name)",
                    detail: detail.isEmpty ? node.name : "\(node.name): \(detail)",
                    isEnabled: false,
                    isTruncated: false
                )
            )
        }
        for (index, node) in autos.enumerated() {
            if index >= Self.maxAIContextLocals {
                truncated = true
                break
            }
            let detail = [node.typeName, node.value].filter { !$0.isEmpty }.joined(separator: " = ")
            items.append(
                DebugAIContextItem(
                    id: "autos:\(node.id)",
                    source: .locals,
                    title: "Auto: \(node.name)",
                    detail: detail.isEmpty ? node.name : "\(node.name): \(detail)",
                    isEnabled: false,
                    isTruncated: false
                )
            )
        }
        for (index, watch) in watches.enumerated() {
            if index >= Self.maxAIContextLocals {
                truncated = true
                break
            }
            var detail = "\(watch.expression) = \(watch.value)"
            if !watch.typeName.isEmpty { detail += " (\(watch.typeName))" }
            if let error = watch.errorMessage, !error.isEmpty { detail += " — \(error)" }
            items.append(
                DebugAIContextItem(
                    id: "watch:\(watch.id)",
                    source: .locals,
                    title: "Watch: \(watch.expression)",
                    detail: detail,
                    isEnabled: false,
                    isTruncated: watch.isStale
                )
            )
        }
        return (items, truncated)
    }

    private func makeAIContextPreview(
        title: String,
        items: [DebugAIContextItem],
        baseTruncated: Bool,
        id: String = UUID().uuidString
    ) -> DebugAIContextPreview {
        let enabled = items.filter(\.isEnabled)
        let rawSummary = enabled
            .map { "## \($0.title)\n\($0.detail)" }
            .joined(separator: "\n\n")
        let bounded = boundedText(rawSummary, limit: Self.maxAIContextCharacters)
        let includedSet = Set(enabled.map(\.source))
        let includedSources = DebugAIContextSource.allCases.filter { includedSet.contains($0) }
        let anyTruncated = enabled.contains(where: { $0.isTruncated })
        let estimatedTokens = bounded.text.isEmpty ? 0 : max(1, bounded.text.count / 4)
        return DebugAIContextPreview(
            id: id,
            title: title,
            summary: bounded.text,
            includedSources: includedSources,
            estimatedTokens: estimatedTokens,
            isTruncated: baseTruncated || bounded.truncated || anyTruncated
        )
    }

    private func frameSummary(_ frame: DebugStackFrame) -> String {
        let location: String
        if let file = frame.sourceFile {
            if let line = frame.sourceLine {
                location = "\(file):\(line)"
            } else {
                location = file
            }
        } else {
            location = "no source"
        }
        return "\(frame.methodSignature) (\(frame.moduleName)) at \(location)"
    }

    private func buildAIContext(
        title: String,
        primaryItems: [DebugAIContextItem]
    ) {
        let optional = makeOptionalAIItems()
        var items = primaryItems
        items.append(contentsOf: optional.items)
        aiContextItems = items
        aiContextBaseTruncated = optional.truncated
        activeAIContextPreview = makeAIContextPreview(
            title: title,
            items: items,
            baseTruncated: optional.truncated
        )
        aiContextSignature = currentAIContextSignature()
        isAIContextPreviewStale = false
        aiContextErrorMessage = nil
    }

    private func sharedAIContextItems(targetFrame: DebugStackFrame?) -> [DebugAIContextItem] {
        var items: [DebugAIContextItem] = []
        if let frame = targetFrame {
            let bounded = boundedText(frameSummary(frame), limit: 1000)
            items.append(
                DebugAIContextItem(
                    id: "activeFrame",
                    source: .activeFrame,
                    title: "Active frame",
                    detail: bounded.text,
                    isEnabled: true,
                    isTruncated: bounded.truncated
                )
            )
        }
        if !callStack.isEmpty {
            let frames = Array(callStack.prefix(Self.maxAIContextFrames))
            let detail = frames.enumerated()
                .map { "\($0.offset): \(frameSummary($0.element))" }
                .joined(separator: "\n")
            let bounded = boundedText(detail, limit: 2500)
            items.append(
                DebugAIContextItem(
                    id: "callStack",
                    source: .callStack,
                    title: "Call stack",
                    detail: bounded.text,
                    isEnabled: true,
                    isTruncated: bounded.truncated || callStack.count > Self.maxAIContextFrames
                )
            )
        }
        if !consoleEntries.isEmpty {
            let entries = Array(consoleEntries.suffix(Self.maxAIContextConsoleLines))
            let detail = entries
                .map { "[\($0.categoryLabel)] \($0.message)" }
                .joined(separator: "\n")
            let bounded = boundedText(detail, limit: 2500)
            items.append(
                DebugAIContextItem(
                    id: "console",
                    source: .console,
                    title: "Debug Console",
                    detail: bounded.text,
                    isEnabled: true,
                    isTruncated: bounded.truncated || consoleEntries.count > Self.maxAIContextConsoleLines
                )
            )
        }
        if !timelineEvents.isEmpty {
            let events = Array(timelineEvents.suffix(Self.maxAIContextTimelineEvents))
            let detail = events
                .map { "\($0.relativeMs) ms [\($0.category.displayName)] \($0.title): \($0.detail)" }
                .joined(separator: "\n")
            let bounded = boundedText(detail, limit: 2500)
            items.append(
                DebugAIContextItem(
                    id: "timeline",
                    source: .timeline,
                    title: "Diagnostic timeline",
                    detail: bounded.text,
                    isEnabled: true,
                    isTruncated: bounded.truncated || timelineEvents.count > Self.maxAIContextTimelineEvents
                )
            )
        }
        if let frame = targetFrame ?? activeExecutionFrame,
           let file = frame.sourceFile,
           let snippet = sourceSnippet(filePath: file, centerLine: frame.sourceLine) {
            let bounded = boundedText(snippet, limit: 4000)
            items.append(
                DebugAIContextItem(
                    id: "sourceCode",
                    source: .sourceCode,
                    title: "Source snippet",
                    detail: bounded.text,
                    isEnabled: true,
                    isTruncated: bounded.truncated
                )
            )
        }
        return items
    }

    public func prepareAIContextFromException() {
        guard let helper = activeExceptionHelper else {
            activeAIContextPreview = nil
            aiContextItems = []
            isAIContextPreviewStale = false
            aiContextSignature = nil
            aiContextBaseTruncated = false
            aiContextErrorMessage = "There is no active exception to share."
            return
        }
        let targetFrame = selectedFrame ?? activeExecutionFrame ?? callStack.first
        var items: [DebugAIContextItem] = []
        var detailLines: [String] = [
            "Type: \(helper.exceptionType)",
            "Message: \(helper.message)",
        ]
        if let status = trimmedOrNil(helper.breakStatus) {
            detailLines.append("Break status: \(status)")
        }
        if let failure = trimmedOrNil(helper.failureDetail ?? "") {
            detailLines.append("Failure detail: \(failure)")
        }
        if !helper.innerExceptions.isEmpty {
            detailLines.append("Inner exceptions:")
            for (index, inner) in helper.innerExceptions.prefix(10).enumerated() {
                detailLines.append("  \(index + 1). \(inner.exceptionType): \(inner.message)")
            }
        }
        let boundedException = boundedText(detailLines.joined(separator: "\n"), limit: 3000)
        items.append(
            DebugAIContextItem(
                id: "exception",
                source: .exception,
                title: "Exception",
                detail: boundedException.text,
                isEnabled: true,
                isTruncated: boundedException.truncated
            )
        )
        items.append(contentsOf: sharedAIContextItems(targetFrame: targetFrame))
        if let file = trimmedOrNil(helper.sourceFile ?? ""),
           let snippet = sourceSnippet(filePath: file, centerLine: helper.sourceLine) {
            let bounded = boundedText(snippet, limit: 4000)
            items.append(
                DebugAIContextItem(
                    id: "exceptionSource",
                    source: .sourceCode,
                    title: "Exception source",
                    detail: bounded.text,
                    isEnabled: true,
                    isTruncated: bounded.truncated
                )
            )
        }
        buildAIContext(title: "Exception: \(helper.exceptionType)", primaryItems: items)
    }

    public func prepareAIContextForFrame(_ frame: DebugStackFrame? = nil) {
        let targetFrame = frame ?? selectedFrame ?? activeExecutionFrame
        guard targetFrame != nil || activeSession != nil || activeExceptionHelper != nil else {
            activeAIContextPreview = nil
            aiContextItems = []
            isAIContextPreviewStale = false
            aiContextSignature = nil
            aiContextBaseTruncated = false
            aiContextErrorMessage = "There is no active debug frame to share."
            return
        }
        let items = sharedAIContextItems(targetFrame: targetFrame)
        let title: String
        if let targetFrame {
            title = "Frame: \(targetFrame.methodSignature)"
        } else if let session = activeSession {
            title = "Debug session: \(session.projectName)"
        } else {
            title = "Debug context"
        }
        buildAIContext(title: title, primaryItems: items)
    }

    public func toggleAIContextOptionalItem(id: String) {
        guard let index = aiContextItems.firstIndex(where: { $0.id == id }) else { return }
        aiContextItems[index].isEnabled.toggle()
        guard let existing = activeAIContextPreview else { return }
        activeAIContextPreview = makeAIContextPreview(
            title: existing.title,
            items: aiContextItems,
            baseTruncated: aiContextBaseTruncated,
            id: existing.id
        )
    }

    @discardableResult
    public func sendReviewedAIContextToAgent() -> Bool {
        guard let preview = activeAIContextPreview else {
            aiContextErrorMessage = "Prepare an AI context preview first."
            return false
        }
        guard !isAIContextPreviewStale, aiContextSignature == currentAIContextSignature() else {
            isAIContextPreviewStale = true
            aiContextErrorMessage = "The debugger moved on. Review a fresh AI context preview before sending."
            return false
        }
        guard aiProviderStatus.isAvailable else {
            switch aiProviderStatus {
            case .notConfigured:
                aiContextErrorMessage = aiProviderStatusReason ?? "No AI provider is configured in Settings."
            default:
                aiContextErrorMessage = aiProviderStatusReason ?? "The AI provider is \(aiProviderStatus.displayName.lowercased())."
            }
            return false
        }
        guard let handoff = onRequestAgentHandoff else {
            aiContextErrorMessage = "Agent handoff is unavailable."
            return false
        }
        aiContextErrorMessage = nil
        handedOffAgentContext = preview
        handoff(preview)
        return true
    }

    public func dismissAIContextPreview() {
        activeAIContextPreview = nil
        aiContextItems = []
        isAIContextPreviewStale = false
        aiContextSignature = nil
        aiContextBaseTruncated = false
        aiContextErrorMessage = nil
    }

    // MARK: - Tool window tab

    public func selectToolWindowTab(_ tab: DebugToolWindowTab) {
        activeToolWindowTab = tab
    }
}

/// Collects backend events from any thread so one main-actor drain handles them in order.
private final class DebugEventMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [DebugBackendEvent] = []

    /// True when the caller has to schedule a drain.
    func post(_ event: DebugBackendEvent) -> Bool {
        lock.withLock {
            pending.append(event)
            return pending.count == 1
        }
    }

    func take() -> [DebugBackendEvent] {
        lock.withLock {
            defer { pending.removeAll() }
            return pending
        }
    }
}
