import Accessibility
import Foundation
import Observation

/// Outcome of a nested variable search, including whether a safety budget stopped it (#866).
public struct DebugVariableSearchOutcome: Sendable, Equatable {
    public let matches: [String]
    public let limitMessage: String?

    public init(matches: [String], limitMessage: String? = nil) {
        self.matches = matches
        self.limitMessage = limitMessage
    }
}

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
    /// Like `onOpenLocation`, without moving focus to the editor.
    @ObservationIgnored public var onShowLocation: (@MainActor (String, UInt32) async -> Void)?
    @ObservationIgnored public var onRequestAgentHandoff: ((DebugAIContextPreview) -> Void)?
    @ObservationIgnored public var onRequestDiagnosticTools: ((UInt64) -> Void)?
    @ObservationIgnored public var onRequestBuildForLaunch: ((String, String, String?, @escaping @MainActor (Bool, String?) -> Void) -> Void)?
    @ObservationIgnored public var onCancelBuildForLaunch: (() -> Void)?
    @ObservationIgnored public var onRequestStartDebugging: ((Bool) -> Void)?
    /// Rebuilds a remembered launch request from what is on disk now; `nil` cancels the launch (#1012).
    @ObservationIgnored public var onRefreshLaunchRequest: ((DebugLaunchRequest) -> DebugLaunchRequest?)?
    @ObservationIgnored public var onResolveLaunchProgramPath: ((DebugLaunchRequest) -> String?)?
    @ObservationIgnored public var onRunStateChanged: ((DebugSessionStage?) -> Void)?
    /// Nil permits disk fallback; an open empty buffer must return an empty string.
    @ObservationIgnored public var sourceTextForFile: (@MainActor (String) -> String?)?

    // MARK: - Preferences mirrored from DesktopPreferences

    public var justMyCode: Bool = true
    public var stepOverPropertiesAndOperators: Bool = true
    public var hotReloadOnFileSave: Bool = false
    public var diagnosticToolsEnabled: Bool = true
    /// Automatic evaluation of pinned DataTips (#871); off asks for pins without a stop.
    public var autoEvaluatePinnedValues: Bool = true
    public var autoEvaluatePinnedDataTips: Bool {
        get { autoEvaluatePinnedValues }
        set { autoEvaluatePinnedValues = newValue }
    }
    public var evaluatePinnedValuesAutomatically: Bool {
        get { autoEvaluatePinnedValues }
        set { autoEvaluatePinnedValues = newValue }
    }
    public var historicalSnapshotLimit: Int = DebugController.defaultHistoricalSnapshotLimit {
        didSet {
            guard oldValue != historicalSnapshotLimit else { return }
            let clamped = Self.clampHistoricalSnapshotLimit(historicalSnapshotLimit)
            if clamped != historicalSnapshotLimit {
                historicalSnapshotLimit = clamped
                return
            }
            perform(.workspace, { $0.setHistoricalBudget(limit: UInt32(clamped)) })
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

    // MARK: - Editor context menu availability (#848)

    public var canToggleBreakpoint: Bool { backend != nil }
    public var canEditBreakpointConditions: Bool { backend != nil }
    public var canRunToCursor: Bool {
        guard backend != nil else { return false }
        if let session = activeSession, !session.stage.isTerminal {
            return session.stage == .paused
        }
        return lastLaunchRequest != nil || defaultLaunchRequest != nil
    }
    public var canAddWatch: Bool { backend != nil && !isHistoricalMode }
    public var canUseQuickWatch: Bool { backend != nil && !isHistoricalMode && activeSession?.stage == .paused }
    public var canPinDataTip: Bool { canUseQuickWatch }
    public var canAskAIAboutFrame: Bool { isHistoricalMode || activeSession?.stage == .paused }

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
        !isLaunchingSession && !isLaunchHookPending && !isStoppingLaunch && canResumeFromStop
    }

    /// Continue and Step also work from a past stop: they return to live first (#851).
    /// The toolbar, menu and shortcuts all read this.
    public var canStepExecution: Bool {
        canResumeFromStop
    }

    private var canResumeFromStop: Bool {
        activeSession?.stage == .paused
            && (toolbarDisplayState == .paused || toolbarDisplayState == .historical)
    }

    private var isToolbarTransitioning: Bool {
        toolbarDisplayState == .starting || toolbarDisplayState == .stopping || toolbarDisplayState == .stepping
    }

    public var canStepBackward: Bool {
        guard hasLiveSession, !isToolbarTransitioning else { return false }
        guard let navigation = historicalNavigationState, navigation.totalSnapshots >= 2 else { return false }
        if let activeIndex = navigation.activeSnapshotIndex { return activeIndex > 0 }
        return true
    }

    public var canStepForward: Bool {
        isHistoricalMode && !isToolbarTransitioning
    }

    /// The PID the toolbar shows. While the next process is still being built or
    /// launched, the ended session is still the active one and its PID is stale.
    public var toolbarSessionPID: UInt32? {
        guard let session = activeSession else { return nil }
        if session.stage.isTerminal, isLaunchHookPending || isLaunchingSession { return nil }
        return session.pid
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
            // `activeStep` outlives the request, until the next stop (#840).
            if session.activeStep != nil || command.map(Self.isStepCommand) == true { return .stepping }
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
            // What the row shows, so its own text finds it (#1099).
            let shown = [
                DebugBreakpointsWindowSupport.locationDisplay(for: record),
                DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: record, isSessionActive: hasLiveSession),
                DebugBreakpointsWindowSupport.conditionSummary(for: record) ?? "",
            ]
            return shown.contains { $0.localizedCaseInsensitiveContains(query) }
                || (record.canonicalPath ?? "").localizedCaseInsensitiveContains(query)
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
    public private(set) var editingFunctionBreakpointID: String?
    public private(set) var newFunctionBreakpointFocusRequest: Int = 0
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
    /// Why the last custom exception type was refused.
    public var exceptionAddError: String?
    /// The stop whose helper each session's user dismissed (#869).
    @ObservationIgnored private var dismissedExceptionStops: [UInt64: UInt64] = [:]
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

    /// The execution frame the Call Stack keeps unfolded. A saved stop in
    /// library code with a user frame selected folds like the live one (#1130),
    /// and keeps its marker while external code is shown.
    public var callStackMarkedFrame: DebugStackFrame? {
        if isHistoricalMode, !showExternalCode, activeExecutionFrame?.isExternalCode == true,
           selectedCallerFrame?.isExternalCode == false {
            return nil
        }
        return activeExecutionFrame
    }

    // MARK: - Editor lines

    /// The editor line showing `line` of the running code. The debugger numbers
    /// the compiled source, which unapplied edits in the buffer move (#1090).
    /// Never waits: until the backend answers, this is the last known line, and
    /// observers are told when the answer arrives.
    public func editorLine(_ line: UInt32, in file: String) -> UInt32 {
        _ = editorLineRevision
        guard let request = editorLineRequest(line, in: file) else { return line }
        if let cached = editorLines[request.key], cached.stamp == request.stamp {
            return cached.line
        }
        if pendingEditorLines[request.key] != request.stamp {
            fetchEditorLine(request, then: { _, _ in })
        }
        return editorLines[request.key]?.line ?? line
    }

    private func editorLineRequest(
        _ line: UInt32, in file: String
    ) -> (key: EditorLineKey, stamp: EditorLineStamp)? {
        guard !isHistoricalMode, backend != nil, let session = activeSession,
              let text = sourceTextForFile?(file) else { return nil }
        let stamp = EditorLineStamp(
            sessionID: session.sessionId,
            stopGeneration: session.stopGeneration,
            batchID: lastHotReloadResult?.batchId,
            text: text
        )
        return (EditorLineKey(file: file, line: line), stamp)
    }

    /// Asks the backend off the main thread and keeps the answer.
    private func fetchEditorLine(
        _ request: (key: EditorLineKey, stamp: EditorLineStamp),
        then apply: @escaping @MainActor (DebugController, UInt32) -> Void
    ) {
        guard let backend else { return }
        let (key, stamp) = request
        pendingEditorLines[key] = stamp
        backend.callExecutor.run(.immediate, {
            backend.editorLine(
                sessionID: stamp.sessionID, sourceFile: key.file, line: key.line,
                bufferText: stamp.text)
        }) { [weak self] mapped in
            guard let self else { return }
            if self.pendingEditorLines[key] == stamp { self.pendingEditorLines[key] = nil }
            let previous = self.editorLines[key]?.line ?? key.line
            self.editorLines[key] = (stamp, mapped)
            if previous != mapped { self.editorLineRevision &+= 1 }
            apply(self, mapped)
        }
    }

    /// Opens `line` of the running code at its editor line. Only the latest
    /// request opens.
    private func openRunningLine(_ line: UInt32, in file: String, column: UInt32?) {
        editorNavigation &+= 1
        let navigation = editorNavigation
        guard let request = editorLineRequest(line, in: file) else {
            onOpenLocation?(file, line, column)
            return
        }
        if let cached = editorLines[request.key], cached.stamp == request.stamp {
            onOpenLocation?(file, cached.line, column)
            return
        }
        fetchEditorLine(request) { controller, mapped in
            // A newer stop, frame or session has its own request.
            guard controller.editorNavigation == navigation else { return }
            controller.onOpenLocation?(file, mapped, column)
        }
    }

    /// `frame` with its line placed in the editor buffer, for display. Requests
    /// to the debugger keep the frame's own line.
    public func shown(_ frame: DebugStackFrame) -> DebugStackFrame {
        guard let file = frame.sourceFile, let line = frame.sourceLine else { return frame }
        var copy = frame
        copy.sourceLine = editorLine(line, in: file)
        return copy
    }

    /// Opens the source of `frame` at its editor line.
    public func openSource(of frame: DebugStackFrame) {
        guard let file = frame.sourceFile, let line = frame.sourceLine else { return }
        openRunningLine(line, in: file, column: frame.sourceColumn)
    }

    /// `activeExecutionFrame` with its line placed in the editor buffer.
    public var shownExecutionFrame: DebugStackFrame? { activeExecutionFrame.map(shown) }

    public var shownCallerFrame: DebugStackFrame? { selectedCallerFrame.map(shown) }

    public var shownExceptionHelper: ExceptionHelperInfo? {
        guard var helper = activeExceptionHelper else { return nil }
        if let line = helper.sourceLine,
           let file = helper.sourceFile ?? activeExecutionFrame?.sourceFile {
            helper.sourceLine = editorLine(line, in: file)
        }
        return helper
    }

    /// `File.cs:7` for the frame being shown, or nil when it has no source. A
    /// frame never borrows the stopped thread's file or line (#1073).
    public var pausedLocation: String? {
        let file: String?
        let line: UInt32?
        if let frame = activeExecutionFrame {
            (file, line) = (frame.sourceFile, frame.sourceLine)
        } else if let session = activeSession,
                  selectedThreadID == nil || selectedThreadID == session.activeThreadId {
            // The stack is still loading for the thread that stopped.
            (file, line) = (session.currentFile, session.currentLine)
        } else {
            return nil
        }
        guard let file, !file.isEmpty else { return nil }
        let name = URL(fileURLWithPath: file).lastPathComponent
        guard let line, line > 0 else { return name }
        // The same line as the editor marker (#1112).
        return "\(name):\(editorLine(line, in: file))"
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
    /// Expression of the focused variable-grid row for QuickWatch (`Shift+F9`).
    @ObservationIgnored public private(set) var variableGridQuickWatchExpression: String?

    public func setVariableGridQuickWatchExpression(_ expression: String?) {
        let trimmed = expression?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        variableGridQuickWatchExpression = trimmed.isEmpty ? nil : trimmed
    }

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

    /// Whether the prompt can be typed in. Unchanged while an evaluation runs, so the field keeps focus (#983).
    public var isImmediatePromptAvailable: Bool {
        !isHistoricalMode && activeSession?.stage == .paused
    }

    /// Whether an expression can be submitted: available and nothing pending.
    public var isImmediatePromptEnabled: Bool {
        guard isImmediatePromptAvailable, let session = activeSession else { return false }
        return !pendingImmediateSessionIDs.contains(session.sessionId)
    }

    public var isImmediateEvaluationPending: Bool {
        activeSessionID.map(pendingImmediateSessionIDs.contains) ?? false
    }

    // MARK: - PerfTips (#253)

    public private(set) var activePerfTipElapsedMs: UInt64?
    public private(set) var perfTipIntervalMessage: String?
    @ObservationIgnored private var timeRangeSessionID: UInt64?

    // MARK: - Diagnostic Tools (#248, #250–#252)

    public var activeDiagnosticTab: DiagnosticToolsTab = .events
    public private(set) var timelineEvents: [DiagnosticTimelineEvent] = []
    /// Every retained event of the session. The graphs read this, so filters, search and
    /// the selected interval never rescale or thin them.
    public private(set) var sessionTimelineEvents: [DiagnosticTimelineEvent] = []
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
            scheduleTimelineFilter()
        }
    }
    public private(set) var selectedTimelineEventID: UInt64?

    public private(set) var telemetrySamples: [DiagnosticTelemetrySample] = []
    public private(set) var isTelemetryRecording: Bool = false
    public private(set) var selectedTimeRangeMs: ClosedRange<UInt64>?

    /// Why the last Record request did not start (#977).
    public private(set) var cpuProfilingError: String?
    public private(set) var isCPUProfilingRecording: Bool = false
    public private(set) var cpuProfileSnapshot: CpuProfileSnapshot?
    public private(set) var cpuFrameNotice: CpuFrameNotice?
    public private(set) var applicationInputStatus: ApplicationInputStatus?
    public private(set) var objectIDLimitation = ""
    private var webLaunchStates: [UInt64: DebugWebLaunchSnapshot] = [:]
    private var webLaunchRequests: [UInt64: DebugLaunchRequest] = [:]
    public private(set) var isRecheckingWebCertificate = false

    /// The viewed session's browser launch, absent for non-web launches.
    public var webLaunch: DebugWebLaunchSnapshot? {
        activeSessionID.flatMap { webLaunchStates[$0] }
    }

    /// The launch profile values the viewed session started with.
    public var webLaunchRequest: DebugLaunchRequest? {
        activeSessionID.flatMap { webLaunchRequests[$0] }
    }
    public private(set) var applicationInputError: String?
    private var applicationInputDrafts: [UInt64: String] = [:]
    private var sendingInputSessionIDs: Set<UInt64> = []
    @ObservationIgnored private var applicationInputRevision: UInt64 = 0

    /// The unsent line, kept per session.
    public var applicationInputDraft: String {
        get { activeSessionID.flatMap { applicationInputDrafts[$0] } ?? "" }
        set {
            guard let activeSessionID else { return }
            applicationInputDrafts[activeSessionID] = newValue
        }
    }

    public var canSendApplicationInput: Bool {
        guard let sessionID = activeSessionID, !sendingInputSessionIDs.contains(sessionID) else { return false }
        return applicationInputStatus?.sessionId == sessionID && applicationInputStatus?.state == .available
    }
    @ObservationIgnored private var cpuFrameRevision: UInt64 = 0
    public var cpuShowExternalCode: Bool = false {
        didSet {
            guard oldValue != cpuShowExternalCode, !suppressCPUProfileRefresh, backend != nil, activeSessionID != nil else { return }
            refreshCPUProfile(syncRecording: false)
        }
    }

    public private(set) var memorySnapshots: [MemorySnapshotSummary] = []
    public private(set) var allMemorySnapshots: [MemorySnapshotSummary] = []
    public private(set) var memorySnapshotNotice: String?
    public var selectedMemorySnapshotID: UInt64?
    public var baselineMemorySnapshotID: UInt64?
    /// Named in the Memory tab until the next capture or a session change.
    public private(set) var removedMemorySnapshotID: UInt64?
    /// The viewed session's latest capture request, when it produced no snapshot.
    public private(set) var memorySnapshotFailure: MemorySnapshotFailure?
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

    /// Whether a live debug session is currently collecting diagnostics.
    public var hasLiveDiagnosticSession: Bool {
        guard let session = activeSession else { return false }
        return !session.stage.isTerminal
    }

    /// Empty-state category for the Events tab derived from the cached session timeline (#879).
    public var diagnosticEventsEmptyState: DiagnosticEmptyState {
        let full = activeSessionID.flatMap { sessionCaches[$0]?.timeline } ?? []
        if let range = selectedTimeRangeMs, !full.isEmpty,
           !full.contains(where: { range.contains($0.relativeMs) }) {
            return .nothingInInterval
        }
        if full.isEmpty {
            return hasLiveDiagnosticSession ? .nothingCollectedYet : .notCollecting
        }
        if !timelineCategoryFilters.isEmpty || !timelineSearchQuery.isEmpty {
            return .noFilterMatch
        }
        return .nothingCollectedYet
    }

    /// Empty-state category for the CPU Usage tab.
    public var cpuEmptyState: DiagnosticEmptyState {
        if selectedTimeRangeMs != nil, let profile = cpuProfileSnapshot,
           profile.totalSamples == 0, profile.sessionSampleCount > 0 {
            return .nothingInInterval
        }
        if isCPUProfilingRecording || cpuProfileSnapshot?.isRecording == true {
            return .nothingCollectedYet
        }
        return .notCollecting
    }

    /// Empty-state category for the Memory Usage tab derived from the full snapshot cache (#879).
    public var memoryEmptyState: DiagnosticEmptyState {
        if let range = selectedTimeRangeMs, !allMemorySnapshots.isEmpty,
           !allMemorySnapshots.contains(where: { range.contains($0.relativeMs) }) {
            return .nothingInInterval
        }
        if memorySnapshots.isEmpty {
            if !allMemorySnapshots.isEmpty {
                return .nothingInInterval
            }
            return hasLiveDiagnosticSession ? .nothingCollectedYet : .notCollecting
        }
        return .nothingCollectedYet
    }

    // MARK: - Hot Reload (#259)

    public private(set) var lastHotReloadResult: HotReloadApplyResult?
    public private(set) var pendingRudeEditResult: HotReloadApplyResult?
    /// A partial or unconfirmed update turns Hot Reload off until the process restarts.
    private var hotReloadOffSessionIDs: Set<UInt64> = []

    public var isHotReloadOff: Bool {
        activeSessionID.map(hotReloadOffSessionIDs.contains) ?? false
    }

    /// Updates apply to a running or paused process; applying does not resume it.
    public var canApplyHotReload: Bool {
        guard let session = activeSession, !isHistoricalMode, !isHotReloadOff else { return false }
        return session.hotReloadSupported && (session.stage == .running || session.stage == .paused)
    }

    public var hotReloadBlockedReason: String? {
        return isHotReloadOff ? "Hot Reload is off for this process. Rebuild and restart." : nil
    }

    /// Sessions that applied code changes at the pause they are still in (#836).
    private var appliedWhilePausedSessionIDs: Set<UInt64> = []
    /// Files applied to a running app, shown until it next stops (#1066).
    private var appliedWhileRunningFileCounts: [UInt64: UInt32] = [:]
    private struct EditorLineKey: Hashable {
        let file: String
        let line: UInt32
    }
    private struct EditorLineStamp: Equatable {
        let sessionID: UInt64
        let stopGeneration: UInt64
        let batchID: UInt64?
        let text: String
    }
    /// Mapped lines, so that redraws do not diff the buffer again.
    @ObservationIgnored private var editorLines: [EditorLineKey: (stamp: EditorLineStamp, line: UInt32)] = [:]
    @ObservationIgnored private var pendingEditorLines: [EditorLineKey: EditorLineStamp] = [:]
    @ObservationIgnored private var editorNavigation: UInt64 = 0
    /// Changes when a mapped line arrives, so that markers are drawn again.
    private var editorLineRevision: UInt64 = 0
    private var dismissedAppliedWhilePausedSessionIDs: Set<UInt64> = []
    private var applyingCodeChangesSessionIDs: Set<UInt64> = []
    public var appliedWhilePausedAtCurrentStop: Bool {
        guard let session = activeSession, session.stage == .paused, !isHistoricalMode, !isHotReloadOff else { return false }
        return appliedWhilePausedSessionIDs.contains(session.sessionId)
    }
    public var showsAppliedWhilePausedNotice: Bool {
        guard appliedWhilePausedAtCurrentStop, let session = activeSession else { return false }
        return !dismissedAppliedWhilePausedSessionIDs.contains(session.sessionId)
    }

    // MARK: - Historical snapshots (#490)

    public private(set) var historicalNavigationState: HistoricalNavigationState?
    public private(set) var activeHistoricalSnapshot: DebugHistoricalSnapshot?

    public var isHistoricalMode: Bool { activeHistoricalSnapshot != nil }

    // MARK: - AI debugging assistance (#142)

    public private(set) var aiProviderStatus: DebugAIProviderStatus = .notConfigured
    public private(set) var aiProviderStatusReason: String? = DebugAIContextPresentation.notAvailableYet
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
    private struct PendingTransientStop {
        var sessionID: UInt64?
        let canonicalPath: String
        let line: UInt32
    }
    @ObservationIgnored private var pendingTransientStop: PendingTransientStop?
    @ObservationIgnored private var localInFlightCommand: String?
    @ObservationIgnored private var localInFlightSessionID: UInt64?

    /// Everything cached for one session, dropped together when Rust evicts it.
    private struct SessionCache {
        var console: [DebugConsoleEntry] = []
        /// Entries at or below this sequence were cleared and must not return.
        var clearedConsoleSeq: UInt64 = 0
        var timeline: [DiagnosticTimelineEvent] = []
        var telemetry: [DiagnosticTelemetrySample] = []
        // Rust samples a new session until it is paused (#1009).
        var isRecordingTelemetry = true
        var isRecordingCPU = false
        var hotReload: HotReloadApplyResult?
        var memoryFailure: MemorySnapshotFailure?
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
    @ObservationIgnored private var watchRevision: UInt64 = 0
    /// Separate from watches, so a watch edit does not discard a frame load's pins.
    @ObservationIgnored private var pinRevision: UInt64 = 0
    @ObservationIgnored private var sessionSelectionRevision: UInt64 = 0
    @ObservationIgnored private var isScanningProcesses = false
    @ObservationIgnored private var needsProcessRescan = false
    @ObservationIgnored private var timelineFilterTask: Task<Void, Never>?
    private var pendingImmediateSessionIDs: Set<UInt64> = []

    /// Lets a completion tell whether it was deferred past the call that issued it.
    private final class CallProgress {
        var returned = false
        var node: DebugVariableNode?
        var started = true
    }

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

    // MARK: - Backend calls

    /// Runs a backend call off the main actor. Results from a replaced backend are dropped.
    private func perform<Value: Sendable>(
        _ lane: DebugCallLane,
        _ work: @escaping @Sendable (any DebugBackend) -> Value,
        then apply: @escaping @MainActor (DebugController, Value) -> Void = { _, _ in }
    ) {
        guard let backend else { return }
        let generation = attachGeneration
        backend.callExecutor.run(lane, { work(backend) }) { [weak self] value in
            guard let self, self.attachGeneration == generation else { return }
            apply(self, value)
        }
    }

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
        self.breakpointWarningMessage = nil
        let budget = UInt32(Self.clampHistoricalSnapshotLimit(historicalSnapshotLimit))
        perform(.immediate, { $0.objectIDLimitation() }) { $0.objectIDLimitation = $1 }
        perform(.workspace, { backend in
            backend.setHistoricalBudget(limit: budget)
            return (
                backend.listBreakpoints(search: nil),
                backend.listExceptionRules(search: nil),
                backend.exceptionCapabilities(sessionID: nil),
                backend.listWatches(sessionID: nil, stopGeneration: nil, frameID: nil),
                backend.listPinnedDatatips(sessionID: nil, stopGeneration: nil, frameID: nil, currentFile: nil, currentMethod: nil)
            )
        }) { controller, loaded in
            controller.breakpointDefinitions = loaded.0
            controller.exceptionRules = loaded.1
            if controller.exceptionCapabilities == nil { controller.exceptionCapabilities = loaded.2 }
            controller.watches = loaded.3
            controller.pinnedDataTips = loaded.4
            if !controller.canShowLiveValues { controller.dimLiveValues() }
        }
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
        exceptionAddError = nil
        dismissedExceptionStops.removeAll()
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
        sessionTimelineEvents = []
        timelineEvictedCount = 0
        timelineRetainedFromMs = nil
        timelineOutputEvictedCount = 0
        selectedTimelineEventID = nil
        telemetrySamples = []
        isTelemetryRecording = false
        selectedTimeRangeMs = nil
        isCPUProfilingRecording = false
        cpuProfileSnapshot = nil
        cpuFrameNotice = nil
        cpuProfilingError = nil
        applicationInputStatus = nil
        applicationInputError = nil
        applicationInputDrafts = [:]
        sendingInputSessionIDs = []
        webLaunchStates = [:]
        webLaunchRequests = [:]
        isRecheckingWebCertificate = false
        memorySnapshots = []
        allMemorySnapshots = []
        memorySnapshotNotice = nil
        selectedMemorySnapshotID = nil
        baselineMemorySnapshotID = nil
        removedMemorySnapshotID = nil
        memorySnapshotFailure = nil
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
        pendingImmediateSessionIDs.removeAll()
        isScanningProcesses = false
        needsProcessRescan = false
        timelineFilterTask?.cancel()
        dismissQuickWatch()
        isResettingState = false
        if hadActiveSession {
            lastReportedRunState = ReportedRunState(sessionID: nil, stage: nil)
            onRunStateChanged?(nil)
        }
    }

    public private(set) var isCheckingAdapter = false

    public func retryAdapterCheck() async {
        guard !isCheckingAdapter, let backend else { return }
        isCheckingAdapter = true
        defer { isCheckingAdapter = false }
        // The synchronous UniFFI probe may wait for a process timeout.
        let resolution = await Task.detached {
            backend.resolveAdapter(bundledDebuggerDir: nil, bundledHotReloadDir: nil)
        }.value
        guard self.backend === backend else { return }
        adapterResolution = resolution
    }

    @discardableResult
    public func resolveAdapter() -> DebugAdapterResolution? {
        guard backend != nil else {
            adapterResolution = nil
            return nil
        }
        perform(.workspace, { $0.resolveAdapter(bundledDebuggerDir: nil, bundledHotReloadDir: nil) }) {
            $0.adapterResolution = $1
        }
        return adapterResolution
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
        case .webLaunchUpdated(let state):
            guard !evictedSessionIDs.contains(state.sessionId) else { return }
            webLaunchStates[state.sessionId] = state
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
        hotReloadOffSessionIDs.remove(sessionID)
        appliedWhilePausedSessionIDs.remove(sessionID)
        applicationInputDrafts[sessionID] = nil
        webLaunchStates[sessionID] = nil
        webLaunchRequests[sessionID] = nil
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

    private func hasPendingTransientStop(for sessionID: UInt64) -> Bool {
        pendingTransientStop?.sessionID == sessionID
    }

    private func clearPendingTransientStop(for sessionID: UInt64) {
        if pendingTransientStop?.sessionID == sessionID {
            pendingTransientStop = nil
        }
    }

    private func handleSessionUpdated(_ snapshot: DebugSessionSnapshot) {
        let previousActive = activeSession
        let previousSignature = currentAIContextSignature()
        let wasActive = snapshot.sessionId == activeSessionID
        if snapshot.stage.isTerminal {
            clearPendingTransientStop(for: snapshot.sessionId)
        }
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
        if snapshot.stage != .paused { appliedWhilePausedSessionIDs.remove(snapshot.sessionId) }
        if snapshot.stage != .running { appliedWhileRunningFileCounts[snapshot.sessionId] = nil }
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

        // Unsent text never reaches another run.
        if snapshot.stage.isTerminal { applicationInputDrafts[snapshot.sessionId] = nil }
        if snapshot.sessionId == activeSessionID {
            refreshApplicationInput()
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
            // Applying code changes renumbers the stop it is paused at (#836): the
            // same stop, so the editor and a closed exception helper stay as they are.
            let refreshedByApply = previousStage == .paused && applyingCodeChangesSessionIDs.contains(snapshot.sessionId)
            if refreshedByApply, dismissedExceptionStops[snapshot.sessionId] == previous?.stopGeneration {
                dismissedExceptionStops[snapshot.sessionId] = snapshot.stopGeneration
            }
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
            if enteringNewStop { perfTipIntervalMessage = nil }
            if enteringNewStop && !refreshedByApply && !hasPendingTransientStop(for: snapshot.sessionId) {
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
            if snapshot.stage == .running {
                clearRunningAppRequirement(for: snapshot.sessionId)
                clearRunningRequiredResult(for: snapshot.sessionId)
            }
            if snapshot.stage.isTerminal {
                exceptionCapabilities = nil
            } else if snapshot.stage == .running && exceptionCapabilities?.isKnown != true {
                // The adapter has initialised by now; ask once instead of waiting for a pause (#846).
                refreshExceptionCapabilities(sessionID: snapshot.sessionId)
            }
        }
    }

    private func refreshExceptionCapabilities(sessionID: UInt64) {
        perform(.inspection(sessionID), { $0.exceptionCapabilities(sessionID: sessionID) }) { controller, loaded in
            guard controller.activeSessionID == sessionID else { return }
            controller.exceptionCapabilities = loaded
        }
    }

    private func handleExceptionPaused(_ info: ExceptionHelperInfo) {
        guard dismissedExceptionStops[info.sessionId] != info.stopGeneration else { return }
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
        // The graphs draw the whole session; only the rows are filtered (#878).
        sessionTimelineEvents = sessionCaches[sessionID]?.timeline ?? []
        timelineEvents = sessionTimelineEvents.filter { matchesTimelineFilters($0) }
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
        telemetrySamples = cached
    }

    private func handleHotReloadUpdated(_ result: HotReloadApplyResult) {
        recordHotReload(result, for: result.sessionId)
        guard result.sessionId == activeSessionID else { return }
        lastHotReloadResult = result
        applyHotReloadPromptState(result)
    }

    private func applyHotReloadPromptState(_ result: HotReloadApplyResult) {
        if result.requiresRebuildAndRestart || !result.rudeEdits.isEmpty
            || (result.outcome == .rejected && !result.modules.isEmpty)
            || result.outcome.turnsHotReloadOff {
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
        // Event IDs are per session.
        if activeSessionID != sessionID { selectedTimelineEventID = nil }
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
        memorySnapshotFailure = sessionCaches[sessionID]?.memoryFailure
        cpuFrameNotice = nil
        cpuProfilingError = nil
        cpuFrameRevision &+= 1
        applicationInputStatus = nil
        applicationInputError = nil
        refreshApplicationInput()
        loadWebLaunchState(sessionID: sessionID)
        if snapshot.stage == .running {
            clearRunningAppRequirement(for: sessionID)
            clearRunningRequiredResult(for: sessionID)
        }
        isTelemetryRecording = (sessionCaches[sessionID]?.isRecordingTelemetry ?? true)
        isCPUProfilingRecording = (sessionCaches[sessionID]?.isRecordingCPU ?? false)
        memoryComparison = nil
        suppressMemoryRecompare = true
        memorySnapshots = []
        allMemorySnapshots = []
        memorySnapshotNotice = nil
        selectedMemorySnapshotID = nil
        baselineMemorySnapshotID = nil
        removedMemorySnapshotID = nil
        suppressMemoryRecompare = false

        if snapshot.stage == .paused {
            if restoreHistoricalFromBackend, backend != nil {
                let stopGeneration = snapshot.stopGeneration
                perform(.inspection(sessionID), { backend in
                    let navigation = backend.historicalNavigationState(sessionID: sessionID)
                    var historical: DebugHistoricalSnapshot?
                    if let index = navigation.activeSnapshotIndex {
                        let snapshots = backend.listHistoricalSnapshots(sessionID: sessionID)
                        if Int(index) < snapshots.count { historical = snapshots[Int(index)] }
                    }
                    return (navigation, historical)
                }) { controller, loaded in
                    guard controller.activeSessionID == sessionID,
                          controller.activeSession?.stopGeneration == stopGeneration else { return }
                    controller.historicalNavigationState = loaded.0
                    if let historical = loaded.1 {
                        controller.applyHistoricalSnapshot(historical, refreshNavigation: false)
                    } else {
                        controller.loadInspectionForActiveSession(preserveSelection: false)
                    }
                }
            } else {
                loadInspectionForActiveSession(preserveSelection: false)
            }
        } else {
            historicalNavigationState = nil
            clearLiveInspectionState()
            perform(.inspection(sessionID), { $0.historicalNavigationState(sessionID: sessionID) }) {
                guard $0.activeSessionID == sessionID else { return }
                $0.historicalNavigationState = $1
            }
        }

        if !refreshDiagnostics {
            // Without a query, show what this session has already sent, so the
            // previous session's rows and samples never stay up (#1061).
            timelineEvictedCount = 0
            timelineRetainedFromMs = nil
            timelineOutputEvictedCount = 0
            applyTimelineFilters(sessionID: sessionID)
            telemetrySamples = sessionCaches[sessionID]?.telemetry ?? []
        }
        if refreshDiagnostics && backend != nil {
            refreshTimeline()
            refreshTelemetry()
            refreshMemorySnapshots()
            refreshCPUProfile()
        }
        invalidateAIContextPreviewIfContextChanged(previousSignature: aiContextSignature)
        if snapshot.stage == .paused && !isHistoricalMode && !hasPendingTransientStop(for: snapshot.sessionId) {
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
            openRunningLine(line, in: file, column: frame.sourceColumn)
            return
        }
        if let file = snapshot.currentFile,
           let line = snapshot.currentLine,
           !file.isEmpty,
           line > 0 {
            openRunningLine(line, in: file, column: snapshot.currentColumn)
            return
        }
        if snapshot.stopReason == .pause,
           let frame = Self.nearestUserFrame(in: callStack),
           let file = frame.sourceFile, let line = frame.sourceLine {
            openRunningLine(line, in: file, column: frame.sourceColumn)
        }
    }

    public func selectSession(sessionID: UInt64) {
        selectSession(sessionID: sessionID, then: {})
    }

    private func selectSession(sessionID: UInt64, then completion: @escaping @MainActor () -> Void) {
        sessionSelectionRevision &+= 1
        let revision = sessionSelectionRevision
        guard backend != nil else {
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
                completion()
            }
            return
        }
        perform(.workspace, { $0.selectSession(sessionID: sessionID) }) { controller, fetched in
            guard controller.sessionSelectionRevision == revision,
                  let selected = fetched ?? controller.sessions.first(where: { $0.sessionId == sessionID }) else {
                return
            }
            var cleared = selected
            cleared.hasUnseenBackgroundStop = false
            controller.upsertSession(cleared)
            controller.activateSessionState(
                cleared,
                restoreHistoricalFromBackend: cleared.stage == .paused,
                queryConsoleFromBackend: true,
                refreshDiagnostics: true
            )
            controller.notifyRunStateIfChanged()
            completion()
        }
    }

    private func restoreConsoleAndHistory(for sessionID: UInt64, queryConsoleFromBackend: Bool) {
        consoleEntries = sessionCaches[sessionID]?.console ?? []
        immediateHistory = sessionCaches[sessionID]?.immediateHistory ?? []
        immediateHistoryIndex = nil
        perform(.workspace, { backend in
            (
                queryConsoleFromBackend
                    ? backend.queryConsole(sessionID: sessionID, categories: [], search: nil)
                    : [],
                backend.consoleHistory(sessionID: sessionID)
            )
        }) { controller, loaded in
            if queryConsoleFromBackend {
                controller.mergeConsoleEntries(sessionID: sessionID, queried: loaded.0)
            }
            var merged = controller.sessionCaches[sessionID]?.immediateHistory ?? []
            for command in loaded.1 where !merged.contains(command) {
                merged.append(command)
            }
            controller.updateCache(sessionID) { $0.immediateHistory = merged }
            if controller.activeSessionID == sessionID {
                controller.immediateHistory = merged
            }
        }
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
        if let onRefreshLaunchRequest {
            guard let refreshed = onRefreshLaunchRequest(base) else { return false }
            request = refreshed
        }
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
        guard !isLaunchingSession else { return false }
        launchExistingSessionIDs = Set(sessions.map(\.sessionId))
        isLaunchingSession = true
        lastErrorMessage = nil
        let generation = attachGeneration
        let launch = launchGeneration
        let resolvedRequest = request
        let progress = CallProgress()
        notifyRunStateIfChanged()
        let executor = backend.callExecutor
        executor.run(.immediate, { backend.launch(resolvedRequest) }) { [weak self] result in
            guard let self, self.attachGeneration == generation else {
                if let id = result.sessionID {
                    executor.run(.immediate, { backend.stop(sessionID: id) }, then: { _ in })
                }
                return
            }
            self.isLaunchingSession = false
            if self.launchGeneration != launch {
                if let id = result.sessionID { self.stopSessionOnce(id, backend: backend) }
                self.isStoppingLaunch = false
                self.notifyRunStateIfChanged()
                return
            }
            progress.started = self.applyLaunchResult(result)
        }
        return progress.started
    }

    /// A first launch can reach the backend before the adapter check has
    /// answered, so a failed start checks again before it gives up.
    private func presentDiagnosticIfAdapterMissing() {
        perform(.workspace, { $0.resolveAdapter(bundledDebuggerDir: nil, bundledHotReloadDir: nil) }) {
            $0.adapterResolution = $1
            if !$1.available { $0.presentUnavailableDiagnostic() }
        }
    }

    @discardableResult
    private func applyLaunchResult(_ result: DebugStartResult) -> Bool {
        guard result.started else {
            lastErrorMessage = trimmedOrNil(result.message)
                ?? result.errorState.map { "Debug start failed (\($0))." }
                ?? "Could not start debugging."
            pendingTransientStop = nil
            notifyRunStateIfChanged()
            presentDiagnosticIfAdapterMissing()
            return false
        }
        lastErrorMessage = nil
        if let sessionID = result.sessionID {
            if pendingTransientStop?.sessionID == nil {
                pendingTransientStop?.sessionID = sessionID
            }
            activateStartedSession(sessionID: sessionID)
        } else {
            pendingTransientStop = nil
            notifyRunStateIfChanged()
        }
        return true
    }

    private func activateStartedSession(sessionID: UInt64) {
        webLaunchRequests[sessionID] = lastLaunchRequest
        loadWebLaunchState(sessionID: sessionID)
        activeSessionID = sessionID
        let progress = CallProgress()
        perform(.workspace, { backend in
            backend.selectSession(sessionID: sessionID)
                ?? backend.listSessions().first(where: { $0.sessionId == sessionID })
        }) { controller, fetched in
            guard controller.activeSessionID == sessionID else { return }
            // Events that arrived while waiting are newer than the fetched snapshot.
            let received = progress.returned ? controller.sessions.first { $0.sessionId == sessionID } : nil
            if let snapshot = received ?? fetched {
                controller.upsertSession(snapshot)
                controller.activateSessionState(
                    snapshot,
                    restoreHistoricalFromBackend: false,
                    queryConsoleFromBackend: false,
                    refreshDiagnostics: false
                )
                // Rust records "Debug session started" before it announces the
                // session, so the live backend drops that batch (#1061).
                controller.refreshTimeline()
            }
            controller.notifyRunStateIfChanged()
        }
        progress.returned = true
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
        launchGeneration &+= 1
        let launch = launchGeneration
        let generation = attachGeneration
        let previousID = session.sessionId
        launchExistingSessionIDs = Set(sessions.map(\.sessionId)).subtracting([previousID])
        isLaunchingSession = true
        lastErrorMessage = nil
        backend.callExecutor.run(.immediate, { backend.restart(sessionID: previousID) }) { [weak self] result in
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
        if let newID = result.sessionID {
            webLaunchRequests[newID] = webLaunchRequests[previousSessionID]
            if newID == previousSessionID {
                perform(.workspace, { $0.selectSession(sessionID: newID) }) { controller, snapshot in
                    guard let snapshot, controller.activeSessionID == newID else { return }
                    controller.upsertSession(snapshot)
                    controller.loadedInspectionStop = nil
                    controller.activateSessionState(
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
        if isLaunchingSession {
            isStoppingLaunch = true
            if pendingTransientStop?.sessionID == nil { pendingTransientStop = nil }
        }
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
        clearPendingTransientStop(for: sessionID)
        guard stopRequestedSessionIDs.insert(sessionID).inserted else { return }
        backend.callExecutor.run(.immediate, { backend.stop(sessionID: sessionID) }, then: { _ in })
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
        clearPendingTransientStop(for: sessionID)
        detachRequestedSessionIDs.insert(sessionID)
        backend.callExecutor.run(.immediate, { backend.detach(sessionID: sessionID) }, then: { _ in })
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
        processSearchQuery = ""
        refreshProcesses()
    }

    public func dismissAttachProcessDialog() {
        isAttachDialogOpen = false
        attachErrorMessage = nil
    }

    public func refreshProcesses() {
        guard backend != nil else {
            processList = []
            return
        }
        // One scan at a time; `filteredProcesses` applies the search text locally.
        guard !isScanningProcesses else {
            needsProcessRescan = true
            return
        }
        isScanningProcesses = true
        let dotnetOnly = processFilterDotNetOnly
        perform(.immediate, { $0.listProcesses(dotnetOnly: dotnetOnly, searchQuery: nil) }) { controller, processes in
            controller.isScanningProcesses = false
            controller.processList = processes
            if controller.needsProcessRescan {
                controller.needsProcessRescan = false
                controller.refreshProcesses()
            }
        }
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
        let generation = attachGeneration
        isLaunchingSession = true
        isAttachingSession = true
        attachErrorMessage = nil
        backend.callExecutor.run(.immediate, { backend.attach(request) }) { [weak self] result in
            guard let self, self.attachGeneration == generation else { return }
            self.isLaunchingSession = false
            self.isAttachingSession = false
            self.applyAttachResult(result)
        }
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
        clearInspectionForResume()
        markAIContextPreviewStale()
        let id = current.sessionId
        backend.callExecutor.run(.control(id), { backend.continueExecution(sessionID: id) }, then: { _ in })
    }

    /// Break All rule shared by the toolbar, menu and shortcut: running with no
    /// request pending. A running step does not block it (#840).
    public var canPause: Bool {
        guard !isHistoricalMode, let session = activeSession, session.stage == .running else { return false }
        return effectiveInFlightCommand(for: session) == nil
    }

    public func pauseExecution() {
        guard canPause, let session = activeSession, let backend else { return }
        localInFlightCommand = "pause"
        localInFlightSessionID = session.sessionId
        let id = session.sessionId
        backend.callExecutor.run(.immediate, { backend.pause(sessionID: id) }, then: { _ in })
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
        action: @escaping @Sendable (any DebugBackend, UInt64) -> Void
    ) {
        guard let session = activeSession, session.stage == .paused else { return }
        if isHistoricalMode { exitHistoricalModeForExecution() }
        guard let current = activeSession, current.stage == .paused else { return }
        guard effectiveInFlightCommand(for: current) == nil else { return }
        guard let backend else { return }
        localInFlightCommand = command
        localInFlightSessionID = current.sessionId
        clearInspectionForResume()
        markAIContextPreviewStale()
        let id = current.sessionId
        backend.callExecutor.run(.control(id), { action(backend, id) }, then: { _ in })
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
            openRunningLine(line, in: file, column: frame.sourceColumn)
            return
        }
        if let session = activeSession, let file = session.currentFile, let line = session.currentLine {
            openRunningLine(line, in: file, column: session.currentColumn)
            return
        }
        // Paused in framework code: the next statement to show is in the caller.
        if activeSession?.stopReason == .pause,
           let frame = Self.nearestUserFrame(in: callStack),
           let file = frame.sourceFile, let line = frame.sourceLine {
            openRunningLine(line, in: file, column: frame.sourceColumn)
        }
    }

    public func runToClick(filePath: String, line: UInt32) {
        runToLocation(filePath: filePath, line: line)
    }

    public func runToCursor(filePath: String, line: UInt32) {
        runToLocation(filePath: filePath, line: line)
    }

    /// Run to Cursor from a Call Stack row. A caller's line is already partly
    /// run, so a breakpoint on it would not fire on return (#1055).
    public func runToCursor(frame: DebugStackFrame) {
        guard frame.frameID != callStack.first?.frameID else {
            if let file = frame.sourceFile, let line = frame.sourceLine {
                runToCursor(filePath: file, line: line)
            }
            return
        }
        guard backend != nil else {
            lastErrorMessage = "The debugger is unavailable."
            return
        }
        if isHistoricalMode { exitHistoricalModeForExecution() }
        guard let current = activeSession, current.stage == .paused else {
            lastErrorMessage = "Run to cursor requires a paused debug session."
            return
        }
        guard effectiveInFlightCommand(for: current) == nil else { return }
        let sessionID = current.sessionId
        let frameID = frame.frameID
        dispatchRunTo(sessionID: sessionID) { $0.runToFrame(sessionID: sessionID, frameID: frameID) }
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
        guard backend != nil else {
            lastErrorMessage = "The debugger is unavailable."
            return
        }
        if let current = activeSession, !current.stage.isTerminal {
            if isHistoricalMode { exitHistoricalModeForExecution() }
            guard current.stage == .paused else {
                lastErrorMessage = "Run to cursor requires a paused debug session."
                return
            }
            guard effectiveInFlightCommand(for: current) == nil else { return }
            dispatchRunToLocation(sessionID: current.sessionId, canonicalPath: canonical, line: line)
            return
        }
        guard lastLaunchRequest != nil || defaultLaunchRequest != nil else {
            lastErrorMessage = "Select a .NET project to debug."
            return
        }
        pendingTransientStop = PendingTransientStop(sessionID: nil, canonicalPath: canonical, line: line)
        if !startDebugging(stopAtEntry: true) {
            pendingTransientStop = nil
        }
    }

    private func applyPendingTransientStopIfNeeded(for snapshot: DebugSessionSnapshot) {
        guard let pending = pendingTransientStop,
              pending.sessionID == snapshot.sessionId,
              snapshot.stage == .paused,
              snapshot.sessionId == activeSessionID,
              let backend else { return }
        guard effectiveInFlightCommand(for: snapshot) == nil else { return }
        pendingTransientStop = nil
        dispatchRunToLocation(sessionID: snapshot.sessionId, canonicalPath: pending.canonicalPath, line: pending.line)
    }

    private func dispatchRunToLocation(sessionID: UInt64, canonicalPath: String, line: UInt32) {
        dispatchRunTo(sessionID: sessionID) {
            $0.runToLocation(sessionID: sessionID, canonicalPath: canonicalPath, line: line)
        }
    }

    private func dispatchRunTo(
        sessionID: UInt64,
        _ start: @escaping @Sendable (any DebugBackend) -> DebugStartResult
    ) {
        localInFlightCommand = "runToLocation"
        localInFlightSessionID = sessionID
        clearInspectionForResume()
        markAIContextPreviewStale()
        perform(.control(sessionID), start) { controller, result in
            guard controller.activeSessionID == sessionID else { return }
            if result.started {
                controller.lastErrorMessage = nil
                return
            }
            controller.lastErrorMessage = controller.trimmedOrNil(result.message) ?? "Run to cursor could not start."
            controller.localInFlightCommand = nil
            controller.localInFlightSessionID = nil
            controller.loadInspectionForActiveSession(preserveSelection: false)
        }
    }

    /// Clears the paused view before the resume call is sent, so it never looks current.
    private func clearInspectionForResume() {
        perfTipIntervalMessage = nil
        rememberExpandedRoots()
        clearTransientExecutionState()
        stackRevision &+= 1
        frameRevision &+= 1
        callStack = []
        selectedFrameID = nil
        locals = []
        autos = []
        expandedVariableChildren.removeAll()
        expandingVariableRefs.removeAll()
        variableExpansionErrors.removeAll()
        loadedInspectionStop = nil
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
        if let session = activeSession {
            returnBackendToLive(sessionID: session.sessionId)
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

    /// Pass `isEditorLine: false` for a line numbered for the running code,
    /// such as a Call Stack frame's.
    public func toggleSourceBreakpoint(filePath: String, line: UInt32, isEditorLine: Bool = true) {
        let canonical = DiagnosticTargetIdentity.canonicalPath(filePath)
        let bufferText = isEditorLine ? sourceTextForFile?(canonical) : nil
        mutateBreakpoints { $0.toggleSourceBreakpoint(path: canonical, line: line, bufferText: bufferText) }
    }

    private func mutateBreakpoints(_ work: @escaping @Sendable (any DebugBackend) -> BreakpointUpdateEvent) {
        perform(.workspace, work) { $0.applyBreakpointUpdate($1) }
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
        let path = record.canonicalPath ?? ""
        let line = record.boundLine ?? record.requestedLine ?? 0
        guard record.kind == .source, !path.isEmpty, line > 0 else {
            populateBreakpointPeek(from: record)
            editingBreakpointError = "This breakpoint has no source location to open."
            return
        }
        onOpenLocation?(path, line, nil)
        populateBreakpointPeek(from: record)
        let hasInMemorySource = sourceTextForFile?(path) != nil
        if !hasInMemorySource, !FileManager.default.fileExists(atPath: path) {
            editingBreakpointError = "The source file for this breakpoint could not be found."
        }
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
        guard backend != nil else {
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
        editingBreakpointError = nil
        // Only a new breakpoint takes its line from the editor buffer; an
        // existing one keeps the line it was stored with.
        let bufferText = existing == nil ? sourceTextForFile?(location.filePath) : nil
        mutateBreakpoints { $0.upsertSourceBreakpoint(spec, bufferText: bufferText) }
        dismissBreakpointSettingsPeek()
    }

    public func openNewFunctionBreakpointSheet() {
        editingFunctionBreakpointID = nil
        isNewFunctionBreakpointOpen = true
        newFunctionBreakpointFocusRequest &+= 1
        newFunctionBreakpointName = ""
        newFunctionBreakpointCondition = ""
        newFunctionBreakpointError = nil
    }

    public func editFunctionBreakpoint(id: String) {
        guard let record = breakpoints.first(where: { $0.id == id && $0.kind == .function }) else { return }
        editingFunctionBreakpointID = id
        isNewFunctionBreakpointOpen = true
        newFunctionBreakpointFocusRequest &+= 1
        newFunctionBreakpointName = record.functionName ?? ""
        newFunctionBreakpointCondition = record.condition ?? ""
        newFunctionBreakpointError = nil
    }

    public func dismissNewFunctionBreakpointSheet() {
        editingFunctionBreakpointID = nil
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
        guard backend != nil else {
            newFunctionBreakpointError = "The debugger is unavailable."
            return
        }
        let condition = trimmedOrNil(newFunctionBreakpointCondition)
        let editingID = editingFunctionBreakpointID
        let existing = editingID.flatMap { id in breakpoints.first(where: { $0.id == id }) }
        let spec = FunctionBreakpointSpec(
            id: editingID,
            functionName: name,
            enabled: existing?.enabled ?? true,
            condition: condition
        )
        newFunctionBreakpointError = nil
        perform(.workspace, { $0.upsertFunctionBreakpoint(spec) }) { controller, event in
            controller.applyBreakpointUpdate(event)
            if let warning = controller.trimmedOrNil(event.warningMessage ?? "") {
                controller.newFunctionBreakpointError = warning
                return
            }
            controller.dismissNewFunctionBreakpointSheet()
        }
    }

    public func setBreakpointEnabled(id: String, enabled: Bool) {
        mutateBreakpoints { $0.setBreakpointEnabled(id: id, enabled: enabled) }
    }

    public func setAllBreakpointsEnabled(_ enabled: Bool) {
        mutateBreakpoints { $0.setAllBreakpointsEnabled(enabled: enabled) }
    }

    public func deleteBreakpoint(id: String) {
        guard backend != nil else { return }
        mutateBreakpoints { $0.deleteBreakpoint(id: id) }
        if editingBreakpointID == id {
            dismissBreakpointSettingsPeek()
        }
    }

    public func deleteAllBreakpoints() {
        guard backend != nil else { return }
        mutateBreakpoints { $0.deleteAllBreakpoints() }
        dismissBreakpointSettingsPeek()
    }

    public func breakpointSourceLocation(for record: SessionBreakpoint) -> (path: String, line: UInt32)? {
        switch record.kind {
        case .function:
            guard let path = trimmedOrNil(record.resolvedSourcePath ?? ""),
                  let line = record.boundLine, line > 0 else { return nil }
            return (path, line)
        case .source:
            guard let path = trimmedOrNil(record.canonicalPath ?? ""),
                  let line = record.boundLine ?? record.requestedLine, line > 0 else { return nil }
            return (path, line)
        }
    }

    public func canNavigateToBreakpoint(_ record: SessionBreakpoint) -> Bool {
        breakpointSourceLocation(for: record) != nil
    }

    public func navigateToBreakpoint(_ record: SessionBreakpoint) {
        guard let location = breakpointSourceLocation(for: record) else { return }
        onOpenLocation?(location.path, location.line, nil)
    }

    /// Opens a breakpoint's line for a list that keeps keyboard focus.
    public func showBreakpoint(_ record: SessionBreakpoint) async {
        guard let location = breakpointSourceLocation(for: record) else { return }
        if let onShowLocation {
            await onShowLocation(location.path, location.line)
        } else {
            onOpenLocation?(location.path, location.line, nil)
        }
    }

    // MARK: - Exceptions

    public func setExceptionRule(
        exceptionType: String,
        breakWhenThrown: Bool,
        breakOnUserUnhandled: Bool
    ) {
        guard backend != nil else { return }
        mutateExceptionRules {
            $0.setExceptionRule(
                exceptionType: exceptionType,
                breakWhenThrown: breakWhenThrown,
                breakOnUserUnhandled: breakOnUserUnhandled
            )
        }
        if var helper = activeExceptionHelper, helper.exceptionType == exceptionType {
            helper.breakWhenThrownEnabled = breakWhenThrown
            activeExceptionHelper = helper
            updateCache(helper.sessionId) { $0.exceptionHelper = helper }
        }
    }

    /// `completion` gets false when the type was refused, with the reason in `exceptionAddError`.
    public func addCustomExceptionRule(_ exceptionType: String, completion: @escaping @MainActor (Bool) -> Void = { _ in }) {
        let trimmed = exceptionType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        exceptionAddError = nil
        perform(.workspace, { $0.addCustomExceptionRule(exceptionType: trimmed) }) { controller, result in
            controller.exceptionRules = result.rules
            controller.exceptionAddError = result.errorMessage
            completion(result.errorMessage == nil)
        }
    }

    /// A category checkbox on an adapter without per-type filters sets every rule in it (#846).
    public func setExceptionCategory(_ category: String, breakWhenThrown: Bool, breakOnUserUnhandled: Bool) {
        mutateExceptionRules(syncingHelpers: true) {
            $0.setExceptionCategory(
                category: category,
                breakWhenThrown: breakWhenThrown,
                breakOnUserUnhandled: breakOnUserUnhandled
            )
        }
    }

    /// Restoring or removing rules changes what an open or cached helper's checkbox should say.
    private func syncExceptionHelpers() {
        func enabled(_ type: String) -> Bool {
            exceptionRules.first { $0.exceptionType == type }?.breakWhenThrown ?? false
        }
        if var helper = activeExceptionHelper {
            helper.breakWhenThrownEnabled = enabled(helper.exceptionType)
            activeExceptionHelper = helper
        }
        for sessionID in Array(sessionCaches.keys) {
            guard var helper = sessionCaches[sessionID]?.exceptionHelper else { continue }
            helper.breakWhenThrownEnabled = enabled(helper.exceptionType)
            updateCache(sessionID) { $0.exceptionHelper = helper }
        }
    }

    private func mutateExceptionRules(
        syncingHelpers: Bool,
        _ work: @escaping @Sendable (any DebugBackend) -> [ExceptionRule]
    ) {
        perform(.workspace, work) { controller, rules in
            controller.exceptionRules = rules
            if syncingHelpers { controller.syncExceptionHelpers() }
        }
    }

    private func mutateExceptionRules(_ work: @escaping @Sendable (any DebugBackend) -> [ExceptionRule]) {
        perform(.workspace, work) { $0.exceptionRules = $1 }
    }

    public func removeCustomExceptionRule(_ exceptionType: String) {
        mutateExceptionRules(syncingHelpers: true) { $0.removeCustomExceptionRule(exceptionType: exceptionType) }
    }

    public func restoreDefaultExceptionRules() {
        mutateExceptionRules(syncingHelpers: true) { $0.restoreDefaultExceptionRules() }
    }

    public func toggleBreakWhenActiveExceptionThrown() {
        guard var helper = activeExceptionHelper, backend != nil else { return }
        let newValue = !helper.breakWhenThrownEnabled
        let existing = exceptionRules.first(where: { $0.exceptionType == helper.exceptionType })
        let breakOnUserUnhandled = existing?.breakOnUserUnhandled ?? true
        let exceptionType = helper.exceptionType
        mutateExceptionRules {
            $0.setExceptionRule(
                exceptionType: exceptionType,
                breakWhenThrown: newValue,
                breakOnUserUnhandled: breakOnUserUnhandled
            )
        }
        helper.breakWhenThrownEnabled = newValue
        activeExceptionHelper = helper
        updateCache(helper.sessionId) { $0.exceptionHelper = helper }
    }

    public func dismissExceptionHelper() {
        if let helper = activeExceptionHelper {
            dismissedExceptionStops[helper.sessionId] = helper.stopGeneration
            updateCache(helper.sessionId) { $0.exceptionHelper = nil }
        }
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
        // A reply asked for before this point must not bring live values back.
        frameRevision &+= 1
        dimLiveValues()
        perfTipIntervalMessage = nil
    }

    private var canShowLiveValues: Bool {
        !isHistoricalMode && localInFlightCommand == nil && activeSession?.stage == .paused
    }

    /// Keeps Watch rows and pinned DataTips on screen, marked as no longer current (#842).
    private func dimLiveValues() {
        for index in watches.indices where !watches[index].isStale {
            watches[index].isStale = true
        }
        for index in pinnedDataTips.indices {
            pinnedDataTips[index].isAvailable = false
            pinnedDataTips[index].changed = false
            pinnedDataTips[index].variablesReference = 0
            pinnedDataTips[index].hasChildren = false
        }
    }

    /// The rows as saved, each keeping the value already shown for its ID.
    private static func pins(
        _ rows: [PinnedDataTipRecord],
        liveValuesFrom live: [PinnedDataTipRecord]
    ) -> [PinnedDataTipRecord] {
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.map { row in
            guard let shown = byID[row.id] else { return row }
            var row = row
            row.value = shown.value
            row.typeName = shown.typeName
            row.variablesReference = shown.variablesReference
            row.hasChildren = shown.hasChildren
            row.changed = shown.changed
            row.isAvailable = shown.isAvailable
            row.errorMessage = shown.errorMessage
            return row
        }
    }

    /// Automatic evaluation is off: keep last shown values only as unavailable context (#871).
    private static func pinsWithoutEvaluation(
        _ rows: [PinnedDataTipRecord],
        keeping live: [PinnedDataTipRecord]
    ) -> [PinnedDataTipRecord] {
        let byID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.map { row in
            var row = row
            if let shown = byID[row.id] {
                row.value = shown.value
                row.typeName = shown.typeName
            }
            row.isAvailable = false
            row.changed = false
            row.variablesReference = 0
            row.hasChildren = false
            return row
        }
    }

    /// Evaluates pins with the stop context, or asks only for saved anchors without a stop (#871).
    private nonisolated static func listPins(
        on backend: any DebugBackend,
        evaluate: Bool,
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64?,
        currentFile: String?,
        currentMethod: String?
    ) -> [PinnedDataTipRecord] {
        if evaluate {
            return backend.listPinnedDatatips(
                sessionID: sessionID, stopGeneration: stopGeneration, frameID: frameID,
                currentFile: currentFile, currentMethod: currentMethod
            )
        }
        return backend.listPinnedDatatips(
            sessionID: sessionID, stopGeneration: nil, frameID: nil,
            currentFile: nil, currentMethod: nil
        )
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

    private static func nearestUserFrame(in stack: [DebugStackFrame]) -> DebugStackFrame? {
        stack.first {
            $0.frameID >= 0 && !$0.isExternalCode
                && $0.sourceFile?.isEmpty == false && ($0.sourceLine ?? 0) > 0
        }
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
        // Break All often lands inside a framework call, which has no line to
        // show: select the nearest user-code frame, as Visual Studio does (#1084).
        if session.stopReason == .pause, session.currentFile == nil,
           let userFrame = Self.nearestUserFrame(in: loadedStack) {
            return userFrame.frameID
        }
        // A source-less top frame can be folded into an `[External Code]` row, whose
        // negative ID must never reach the backend, so keep the real frame (#840).
        if let activeFrameID = session.activeFrameId,
           loadedStack.contains(where: { $0.frameID == activeFrameID }) || (loadedStack.first?.frameID ?? 0) < 0 {
            return activeFrameID
        }
        if let firstFrame = loadedStack.first(where: { $0.frameID >= 0 }) {
            return firstFrame.frameID
        }
        return selectedThreadID == session.activeThreadId ? session.activeFrameId : nil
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

    private func loadInspectionForActiveSession(preserveSelection: Bool) {
        guard backend != nil, let session = activeSession,
              !isHistoricalMode, session.stage == .paused else {
            clearLiveInspectionState()
            return
        }
        stackRevision &+= 1
        let revision = stackRevision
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
            return session.stopReason == .exception && dismissedExceptionStops[sessionID] != stopGeneration
        }()
        if !shouldFetchExceptionHelper,
           session.stopReason != .exception,
           activeExceptionHelper?.stopGeneration != stopGeneration || activeExceptionHelper?.sessionId != sessionID {
            activeExceptionHelper = nil
            selectedInnerExceptionIndex = nil
        }

        loadedInspectionStop = InspectionStop(sessionID: sessionID, stopGeneration: stopGeneration)

        let progress = CallProgress()
        perform(.inspection(sessionID), { backend in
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
            let loadedStack = backend.getCallStack(
                sessionID: sessionID,
                stopGeneration: stopGeneration,
                threadID: chosenThreadID ?? activeThreadFallback ?? 0,
                justMyCode: useJustMyCode,
                showExternalCode: useShowExternalCode
            )
            let helper = shouldFetchExceptionHelper
                ? backend.getExceptionHelper(sessionID: sessionID, stopGeneration: stopGeneration)
                : nil
            return (
                loadedThreads,
                chosenThreadID,
                loadedStack,
                helper,
                backend.historicalNavigationState(sessionID: sessionID),
                backend.exceptionCapabilities(sessionID: sessionID)
            )
        }) { controller, loaded in
            guard controller.stackRevision == revision,
                  controller.matchesActivePausedContext(sessionID: sessionID, stopGeneration: stopGeneration) else {
                return
            }
            let (loadedThreads, chosenThreadID, loadedStack, helper, navigation, capabilities) = loaded
            controller.threads = loadedThreads
            controller.selectedThreadID = chosenThreadID
            controller.callStack = loadedStack
            let chosenFrameID = controller.resolveChosenFrameID(
                loadedStack: loadedStack,
                session: session,
                preserveSelection: preserveSelection
            )
            controller.selectedFrameID = chosenFrameID
            // A caller that is still running navigates by itself once the frames are in.
            if progress.returned && session.currentFile == nil && !controller.hasPendingTransientStop(for: session.sessionId) {
                controller.navigateToActivePausedLocation(for: session)
            }
            controller.loadFrameScopedInspection(session: session, frameID: chosenFrameID)
            if shouldFetchExceptionHelper {
                controller.commitFetchedExceptionHelper(helper, sessionID: sessionID, stopGeneration: stopGeneration)
            }
            controller.historicalNavigationState = navigation
            controller.exceptionCapabilities = capabilities
        }
        progress.returned = true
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
        guard backend != nil else { return }
        frameRevision &+= 1
        let revision = frameRevision
        let watches = watchRevision
        let pins = pinRevision
        let evaluatePins = autoEvaluatePinnedValues
        let sessionID = session.sessionId
        let stop = session.stopGeneration
        expandedVariableChildren.removeAll()
        expandingVariableRefs.removeAll()
        variableExpansionErrors.removeAll()
        setVariableError = nil
        let frame = callStack.first { $0.frameID == frameID }
        let file = frame == nil ? session.currentFile : frame?.sourceFile
        let line = frame == nil ? session.currentLine : frame?.sourceLine
        // Read the open editor buffer here: the fetch runs off the main actor.
        let sourceText = frameID == nil ? nil : file.flatMap { sourceTextForFile?($0) }
        perform(.inspection(sessionID), { backend in
            (
                frameID.flatMap {
                    backend.getVariables(sessionID: sessionID, stopGeneration: stop, frameID: $0, sourceFile: file, pausedLine: line, sourceText: sourceText)
                },
                backend.listWatches(sessionID: sessionID, stopGeneration: stop, frameID: frameID),
                Self.listPins(
                    on: backend,
                    evaluate: evaluatePins,
                    sessionID: sessionID,
                    stopGeneration: stop,
                    frameID: frameID,
                    currentFile: frame == nil ? nil : file,
                    currentMethod: frame?.methodSignature
                )
            )
        }) { controller, result in
            guard controller.frameRevision == revision,
                  controller.matchesActivePausedContext(sessionID: sessionID, stopGeneration: stop, frameID: frameID) else { return }
            if let variables = result.0, variables.sessionID == sessionID,
               variables.stopGeneration == stop, variables.frameID == frameID {
                controller.locals = variables.locals
                controller.autos = variables.autos
            } else {
                controller.locals = []
                controller.autos = []
            }
            // A watch or pin edit made meanwhile is newer than this read.
            if controller.watchRevision == watches {
                controller.watches = result.1
            }
            if evaluatePins {
                controller.pinnedDataTips = controller.pinRevision == pins
                    ? result.2
                    : Self.pins(controller.pinnedDataTips, liveValuesFrom: result.2)
            } else {
                controller.pinnedDataTips = controller.pinRevision == pins
                    ? Self.pinsWithoutEvaluation(result.2, keeping: controller.pinnedDataTips)
                    : Self.pinsWithoutEvaluation(controller.pinnedDataTips, keeping: controller.pinnedDataTips)
            }
            defer { controller.expandedRoots = nil }
            if let roots = controller.expandedRoots, roots.session == sessionID, roots.method == frame?.methodSignature {
                for root in controller.inspectionRoots where root.reference != 0 && roots.names.contains(root.name)
                    && controller.expandedVariableChildren[root.reference] == nil {
                    controller.expandVariable(reference: root.reference, ancestors: [])
                }
            }
        }
    }

    private func refreshCallStackPreservingSelection() {
        guard backend != nil, let session = activeSession, !isHistoricalMode, session.stage == .paused else { return }
        stackRevision &+= 1
        let revision = stackRevision
        let threadID = selectedThreadID ?? session.activeThreadId ?? 0
        let justMine = justMyCode
        let external = showExternalCode
        perform(.inspection(session.sessionId), { backend in
            backend.getCallStack(sessionID: session.sessionId, stopGeneration: session.stopGeneration,
                                 threadID: threadID, justMyCode: justMine, showExternalCode: external)
        }) { controller, stack in
            guard controller.stackRevision == revision,
                  controller.matchesActivePausedContext(sessionID: session.sessionId, stopGeneration: session.stopGeneration) else { return }
            controller.callStack = stack
            let chosen = controller.resolveChosenFrameID(loadedStack: stack, session: session, preserveSelection: true)
            controller.selectedFrameID = chosen
            controller.loadFrameScopedInspection(session: session, frameID: chosen)
            controller.invalidateAIContextPreviewIfContextChanged(previousSignature: controller.aiContextSignature)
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
        guard frameID >= 0, let frame = callStack.first(where: { $0.frameID == frameID }) else { return }
        if !isHistoricalMode && selectedFrameID != frameID {
            locals = []
            autos = []
            activeVisualizerRequest = nil
        }
        selectedFrameID = frameID
        activeHoverDataTip = nil
        hoverDataTipAnchor = nil
        if navigateToSource, let file = frame.sourceFile, let line = frame.sourceLine {
            openRunningLine(line, in: file, column: frame.sourceColumn)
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

    public static let variableSearchExpandBudget = 200
    public static let variableSearchNodeBudget = 2_000

    // Keep speculative expansions private until the search has a matching path.
    func searchVariables(_ roots: [DebugVariableNode], query: String, depth: Int) async -> [String]? {
        await searchVariablesWithOutcome(roots, query: query, depth: depth)?.matches
    }

    func searchVariablesWithOutcome(
        _ roots: [DebugVariableNode],
        query: String,
        depth: Int
    ) async -> DebugVariableSearchOutcome? {
        let context = currentLiveStopContext()
        let revision = frameRevision
        let generation = attachGeneration
        func valid() -> Bool {
            !Task.isCancelled && generation == attachGeneration && revision == frameRevision
                && currentLiveStopContext() == context
        }
        let search = DebugVariableSearch(query: query, hexadecimal: hexadecimalDisplay, expanded: [:])
        var children = expandedVariableChildren
        var limitMessage: String?
        var nodesVisited = 0
        var countedRefs = Set<UInt64>()
        func consumeNodes(_ count: Int) -> Bool {
            guard count > 0 else { return true }
            if nodesVisited + count > Self.variableSearchNodeBudget {
                nodesVisited = Self.variableSearchNodeBudget
                limitMessage = "Search limit reached (2,000 nodes)."
                return false
            }
            nodesVisited += count
            return true
        }
        _ = consumeNodes(roots.count)
        if limitMessage == nil, let context, let backend, depth > 1 {
            var level = [(roots, [UInt64]())]
            var visited = Set<UInt64>()
            var expandCalls = 0
            searchLoop: for _ in 1..<depth {
                var next = [([DebugVariableNode], [UInt64])]()
                for (nodes, ancestors) in level {
                    for node in nodes where node.hasChildren {
                        if limitMessage != nil { break searchLoop }
                        let ref = node.variablesReference
                        guard ref != 0, visited.insert(ref).inserted else { continue }
                        if node.id.hasPrefix("raw:") || node.id.hasPrefix("more:") { continue }
                        let isSkippedGroup = node.name == "Non-Public members" || node.name == "Static members"
                        if isSkippedGroup, children[ref] == nil { continue }
                        if children[ref] == nil {
                            guard valid() else { return nil }
                            guard expandCalls < Self.variableSearchExpandBudget else {
                                limitMessage = "Search limit reached (200 expansions)."
                                break searchLoop
                            }
                            expandCalls += 1
                            let result = await withCheckedContinuation { continuation in
                                backend.callExecutor.run(.inspection(context.sessionID), {
                                    backend.expandVariable(sessionID: context.sessionID, stopGeneration: context.stopGeneration,
                                                           variablesReference: ref, ancestorRefs: ancestors)
                                }, then: { continuation.resume(returning: $0) })
                            }
                            guard valid() else { return nil }
                            if result.count == 1, let only = result.first, only.errorMessage != nil,
                               !only.hasChildren, only.variablesReference == 0 { continue }
                            guard consumeNodes(result.count) else { break searchLoop }
                            children[ref] = result
                            countedRefs.insert(ref)
                        } else if countedRefs.insert(ref).inserted {
                            guard consumeNodes(children[ref]?.count ?? 0) else { break searchLoop }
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
        return DebugVariableSearchOutcome(matches: hits.map(\.id), limitMessage: limitMessage)
    }

    public func expandVariable(reference: UInt64, ancestors: [UInt64]) {
        guard !isHistoricalMode, let session = activeSession, session.stage == .paused, backend != nil else { return }
        guard !expandingVariableRefs.contains(reference) else { return }
        let sessionID = session.sessionId
        let stopGeneration = session.stopGeneration
        let frameID = selectedFrameID ?? session.activeFrameId ?? callStack.first?.frameID
        expandingVariableRefs.insert(reference)
        variableExpansionErrors.removeValue(forKey: reference)
        let revision = frameRevision
        perform(.inspection(sessionID), {
            $0.expandVariable(
                sessionID: sessionID,
                stopGeneration: stopGeneration,
                variablesReference: reference,
                ancestorRefs: ancestors
            )
        }) { controller, nodes in
            guard controller.frameRevision == revision else { return }
            controller.expandingVariableRefs.remove(reference)
            controller.applyExpandedVariableNodes(
                nodes,
                reference: reference,
                sessionID: sessionID,
                stopGeneration: stopGeneration,
                frameID: frameID
            )
        }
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
        value: String,
        onCommitted: @escaping @MainActor () -> Void = {}
    ) -> DebugVariableNode? {
        guard !isHistoricalMode else {
            setVariableError = "Variables cannot be changed while viewing historical snapshots."
            return nil
        }
        guard let session = activeSession, session.stage == .paused, backend != nil else {
            setVariableError = "Variables can only be changed while paused in a live debug session."
            return nil
        }
        guard let frameID = selectedFrameID else {
            setVariableError = "Select a paused frame before editing a variable."
            return nil
        }
        setVariableError = nil
        let sessionID = session.sessionId
        let stopGeneration = session.stopGeneration
        let progress = CallProgress()
        perform(.control(sessionID), {
            $0.setVariable(
                sessionID: sessionID,
                stopGeneration: stopGeneration,
                frameID: frameID,
                parentVariablesReference: parentReference,
                name: name,
                value: value
            )
        }) { controller, node in
            guard controller.matchesActivePausedContext(
                sessionID: session.sessionId,
                stopGeneration: session.stopGeneration,
                frameID: frameID
            ) else {
                controller.setVariableError = "The debugger state changed; the variable value was not changed."
                return
            }
            if let error = controller.trimmedOrNil(node.errorMessage ?? "") {
                controller.setVariableError = error
                return
            }
            controller.setVariableError = nil

            let hoverWasExpanded = controller.activeHoverDataTip.map { controller.expandedVariableChildren[$0.variablesReference] != nil } ?? false
            controller.rememberExpandedRoots()
            controller.loadFrameScopedInspection(session: session, frameID: frameID)
            if controller.isQuickWatchOpen { controller.reevaluateQuickWatch() }
            if parentReference == 0 {
                for index in controller.locals.indices where controller.locals[index].name == name { controller.locals[index].value = node.value }
                for index in controller.autos.indices where controller.autos[index].name == name { controller.autos[index].value = node.value }
                for index in controller.watches.indices where controller.watches[index].expression == name { controller.watches[index].value = node.value }
            } else if let tip = controller.activeHoverDataTip, let anchor = controller.hoverDataTipAnchor {
                controller.requestHoverDataTip(expression: tip.expression, filePath: anchor.filePath, line: anchor.line) { [weak controller] in
                    guard hoverWasExpanded, let controller, let ref = controller.activeHoverDataTip?.variablesReference,
                          ref != 0, controller.expandedVariableChildren[ref] == nil else { return }
                    controller.expandVariable(reference: ref, ancestors: [])
                }
            }
            if parentReference == 0, var tip = controller.activeHoverDataTip, tip.expression == name {
                tip.value = node.value
                if !node.typeName.isEmpty { tip.typeName = node.typeName }
                tip.variablesReference = node.variablesReference
                tip.hasChildren = node.hasChildren
                tip.errorMessage = nil
                controller.activeHoverDataTip = tip
            }
            progress.node = node
            onCommitted()
        }
        // nil while the call is still running; `onCommitted` reports success.
        return progress.node
    }

    // MARK: - Watches & QuickWatch

    public func addWatch(_ expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHistoricalMode else { return }
        mutateWatches { $0.addWatch(expression: trimmed) }
    }

    public func updateWatch(id: String, expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHistoricalMode else { return }
        mutateWatches { $0.updateWatch(id: id, expression: trimmed) }
    }

    public func removeWatch(id: String) {
        mutateWatches { $0.removeWatch(id: id) }
    }

    public func clearWatches() {
        mutateWatches { $0.clearWatches() }
    }

    /// The rows a change returns are ignored: values are read again for the selected frame (#843).
    private func mutateWatches(_ work: @escaping @Sendable (any DebugBackend) -> [DebugWatchEntry]) {
        watchRevision &+= 1
        perform(.workspace, work) { controller, _ in controller.reloadWatches() }
    }

    public func refreshWatch(id: String) {
        guard !isHistoricalMode else { return }
        reloadWatches()
    }

    private func reloadWatches() {
        let revision = watchRevision
        let frames = frameRevision
        let sessionID = activeSessionID
        if canShowLiveValues, let session = activeSession {
            let stopGeneration = session.stopGeneration
            let frameID = selectedFrameID ?? session.activeFrameId ?? callStack.first?.frameID
            perform(.inspection(session.sessionId), {
                $0.listWatches(sessionID: session.sessionId, stopGeneration: stopGeneration, frameID: frameID)
            }) { controller, loaded in
                guard controller.watchRevision == revision, controller.frameRevision == frames,
                      controller.matchesActivePausedContext(
                          sessionID: session.sessionId, stopGeneration: stopGeneration, frameID: frameID
                      ) else { return }
                controller.watches = loaded
            }
        } else {
            perform(.workspace, {
                $0.listWatches(sessionID: sessionID, stopGeneration: nil, frameID: nil)
            }) { controller, loaded in
                guard controller.watchRevision == revision, controller.activeSessionID == sessionID else { return }
                controller.watches = loaded
                if !controller.canShowLiveValues { controller.dimLiveValues() }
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
        guard let context = currentLiveStopContext(), backend != nil else {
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
        perform(.inspection(context.sessionID), {
            $0.evaluateQuickWatch(
                sessionID: context.sessionID,
                stopGeneration: context.stopGeneration,
                frameID: context.frameID,
                expression: expression
            )
        }) { controller, result in
            guard controller.isQuickWatchOpen,
                  controller.quickWatchExpression.trimmingCharacters(in: .whitespacesAndNewlines) == expression else {
                return
            }
            guard controller.currentLiveStopContext() == context,
                  result.sessionID == context.sessionID,
                  result.stopGeneration == context.stopGeneration,
                  result.frameID == context.frameID else {
                controller.quickWatchResult = nil
                return
            }
            controller.quickWatchResult = result
        }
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
        variableGridQuickWatchExpression = nil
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
        onPresented: (@MainActor () -> Void)? = nil
    ) {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let context = currentLiveStopContext(), backend != nil else {
            dismissHoverDataTip()
            return
        }
        hoverDataTipGeneration &+= 1
        let requestGeneration = hoverDataTipGeneration
        perform(.inspection(context.sessionID), {
            $0.evaluateHoverDatatip(
                sessionID: context.sessionID,
                stopGeneration: context.stopGeneration,
                frameID: context.frameID,
                expression: trimmed
            )
        }) { controller, result in
            guard controller.hoverDataTipGeneration == requestGeneration,
                  controller.currentLiveStopContext() == context else {
                return
            }
            guard let result,
                  result.sessionID == context.sessionID,
                  result.stopGeneration == context.stopGeneration,
                  result.frameID == context.frameID else {
                if !suppressErrors {
                    controller.activeHoverDataTip = nil
                }
                return
            }
            if suppressErrors, result.errorMessage != nil {
                return
            }
            controller.hoverDataTipAnchor = (filePath: filePath, line: line)
            controller.activeHoverDataTip = result
            onPresented?()
        }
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
        guard !trimmed.isEmpty, !isHistoricalMode else { return }
        let canonical = DiagnosticTargetIdentity.canonicalPath(filePath)
        // A pin belongs to the method it was made in, when that file is the one paused.
        let frame = canShowLiveValues ? callStack.first { $0.frameID == selectedFrameID } : nil
        let pausedHere = frame?.sourceFile.map(DiagnosticTargetIdentity.canonicalPath) == canonical
        let method = pausedHere ? frame?.methodSignature : nil
        mutatePins { $0.pinDatatip(canonicalPath: canonical, line: line, expression: trimmed, method: method) }
    }

    public func unpinDataTip(id: String) {
        mutatePins { $0.unpinDatatip(id: id) }
    }

    /// Editing a card keeps the shown values and evaluates nothing; only a new pin is read (#844).
    private func mutatePins(_ work: @escaping @Sendable (any DebugBackend) -> [PinnedDataTipRecord]) {
        pinRevision &+= 1
        perform(.workspace, work) { controller, rows in
            let known = Set(controller.pinnedDataTips.map(\.id))
            controller.pinnedDataTips = Self.pins(rows, liveValuesFrom: controller.pinnedDataTips)
            if rows.contains(where: { !known.contains($0.id) }) {
                controller.reloadPinValues()
            }
        }
    }

    private func reloadPinValues(forceEvaluation: Bool = false) {
        guard canShowLiveValues, let session = activeSession else { return }
        let evaluate = forceEvaluation || autoEvaluatePinnedValues
        let frames = frameRevision
        let stopGeneration = session.stopGeneration
        let frameID = selectedFrameID ?? session.activeFrameId ?? callStack.first?.frameID
        // A frame without source leaves every pin unavailable (#845).
        let frame = callStack.first { $0.frameID == frameID }
        perform(.inspection(session.sessionId), {
            Self.listPins(
                on: $0,
                evaluate: evaluate,
                sessionID: session.sessionId,
                stopGeneration: stopGeneration,
                frameID: frameID,
                currentFile: frame?.sourceFile,
                currentMethod: frame?.methodSignature
            )
        }) { controller, loaded in
            guard controller.frameRevision == frames,
                  controller.matchesActivePausedContext(
                      sessionID: session.sessionId, stopGeneration: stopGeneration, frameID: frameID
                  ) else { return }
            if evaluate {
                controller.pinnedDataTips = Self.pins(controller.pinnedDataTips, liveValuesFrom: loaded)
            } else {
                controller.pinnedDataTips = Self.pinsWithoutEvaluation(loaded, keeping: controller.pinnedDataTips)
            }
        }
    }

    /// Explicit refresh evaluates pinned values even when automatic evaluation is off (#871).
    public var canRefreshPinnedDataTipValues: Bool {
        canShowLiveValues && backend != nil && !pinnedDataTips.isEmpty
    }

    public func refreshPinnedDataTipValues() {
        reloadPinValues(forceEvaluation: true)
    }

    public func refreshPinnedDataTips() {
        refreshPinnedDataTipValues()
    }

    public func refreshPinnedValues() {
        refreshPinnedDataTipValues()
    }

    public func refreshPinnedDataTip(id: String) {
        _ = id
        reloadPinValues(forceEvaluation: true)
    }

    public func clearAllPinnedDataTips() {
        mutatePins { $0.clearPinnedDatatips() }
    }

    public func updatePinnedDataTipNote(id: String, note: String) {
        mutatePins {
            $0.updatePinnedDatatip(id: id, note: note, offsetX: nil, offsetY: nil, collapsed: nil)
        }
    }

    public func updatePinnedDataTipPosition(id: String, offsetX: Double, offsetY: Double) {
        mutatePins {
            $0.updatePinnedDatatip(id: id, note: nil, offsetX: offsetX, offsetY: offsetY, collapsed: nil)
        }
    }

    public func togglePinnedDataTipCollapsed(id: String) {
        let current = pinnedDataTips.first(where: { $0.id == id })?.collapsed ?? false
        mutatePins {
            $0.updatePinnedDatatip(id: id, note: nil, offsetX: nil, offsetY: nil, collapsed: !current)
        }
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
        // A second Return while evaluating keeps the typed text and sets no error.
        if isImmediatePromptAvailable, isImmediateEvaluationPending { return }
        guard isImmediatePromptEnabled, backend != nil, let context = currentLiveStopContext() else {
            immediatePromptError = "Immediate Window requires a paused debug session."
            return
        }
        let submittedInput = immediateInput
        pendingImmediateSessionIDs.insert(context.sessionID)
        immediatePromptError = nil
        if immediateHistory.last != trimmed {
            immediateHistory.append(trimmed)
        }
        let history = immediateHistory
        updateCache(context.sessionID) { $0.immediateHistory = history }
        perform(.inspection(context.sessionID), {
            $0.evaluateImmediate(
                sessionID: context.sessionID,
                stopGeneration: context.stopGeneration,
                frameID: context.frameID,
                expression: trimmed
            )
        }) { controller, entry in
            controller.pendingImmediateSessionIDs.remove(context.sessionID)
            guard controller.currentLiveStopContext() == context, entry.sessionId == context.sessionID else {
                if controller.activeSessionID == context.sessionID {
                    controller.immediatePromptError = "The debugger state changed before the expression was evaluated."
                }
                return
            }
            controller.appendConsoleEntry(entry)
            if entry.category == .replError {
                controller.immediatePromptError = controller.trimmedOrNil(entry.message)
                    ?? "The expression could not be evaluated."
                return
            }
            // Keep a next expression typed during the wait.
            if controller.immediateInput == submittedInput {
                controller.immediateInput = ""
            }
            controller.immediatePromptError = nil
            controller.immediateHistoryIndex = nil
        }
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
        if let sessionID = activeSessionID, backend != nil {
            // Drop the lines now; the cleared sequence then keeps late batches out.
            updateCache(sessionID) { $0.console = [] }
            perform(.workspace, { $0.clearConsole(sessionID: sessionID) }) { controller, cleared in
                controller.updateCache(sessionID) { cache in
                    cache.clearedConsoleSeq = max(cache.clearedConsoleSeq, cleared)
                    cache.console.removeAll { $0.seq <= cleared }
                }
                if controller.activeSessionID == sessionID {
                    controller.consoleEntries = controller.sessionCaches[sessionID]?.console ?? []
                }
            }
            consoleEntries = []
        } else {
            consoleEntries = []
        }
    }

    // MARK: - PerfTips

    public func focusDiagnosticToolsForPerfTip(sessionID: UInt64? = nil, stopGeneration: UInt64? = nil) {
        activeDiagnosticTab = .events
        guard let id = sessionID ?? activeSessionID, backend != nil else {
            onRequestDiagnosticTools?(sessionID ?? activeSessionID ?? 0)
            return
        }
        if activeSessionID != id {
            selectSession(sessionID: id) { [weak self] in self?.showPerfTipInterval(sessionID: id, stopGeneration: stopGeneration) }
        } else {
            showPerfTipInterval(sessionID: id, stopGeneration: stopGeneration)
        }
    }

    public func dismissPerfTipIntervalMessage() {
        perfTipIntervalMessage = nil
    }

    private func showPerfTipInterval(sessionID id: UInt64, stopGeneration requested: UInt64?) {
        guard activeSessionID == id else { return }
        activeDiagnosticTab = .events
        // While a past stop is on screen, its PerfTip means that stop, not the live one (#877).
        let viewed = activeHistoricalSnapshot?.stopGeneration
        guard let stop = viewed ?? requested ?? activeSession?.stopGeneration else { return }
        perform(.inspection(id), {
            $0.queryTimeline(sessionID: id, categories: [], search: nil, rangeStartMs: nil, rangeEndMs: nil)
        }) { controller, result in
            guard controller.activeSessionID == id else { return }
            controller.applyPerfTipInterval(sessionID: id, stopGeneration: stop, result: result)
            controller.onRequestDiagnosticTools?(id)
        }
    }

    /// The event carries its stop, so this works before that stop's history is captured.
    private func applyPerfTipInterval(sessionID id: UInt64, stopGeneration stop: UInt64, result: DebugTimelineQueryResult) {
        storeTimeline(result, sessionID: id)
        guard let event = result.events.last(where: { $0.sessionId == id && $0.stopGeneration == stop && $0.elapsedMs != nil }),
              let elapsed = event.elapsedMs else {
            setSelectedTimeRange(nil)
            selectedTimelineEventID = nil
            perfTipIntervalMessage = "The PerfTip interval is unavailable or has been evicted."
            return
        }
        // Clear the filters without each one querying again.
        suppressDiagnosticRefresh = true
        timelineCategoryFilters = []
        timelineSearchQuery = ""
        suppressDiagnosticRefresh = false
        let start = event.relativeMs >= elapsed ? event.relativeMs - elapsed : 0
        selectedTimeRangeMs = start...event.relativeMs
        timeRangeSessionID = id
        perfTipIntervalMessage = nil
        memorySnapshotNotice = nil
        applyTimelineFilters(sessionID: id)
        selectTimelineEvent(id: event.id)
        refreshMemorySnapshots()
        refreshTelemetry()
        refreshCPUProfile()
        if let retainedFrom = result.retainedFromMs, retainedFrom > start {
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
                || event.sourceFile?.localizedCaseInsensitiveContains(query) == true
            if !matchesText { return false }
        }
        if let range = selectedTimeRangeMs {
            if event.relativeMs < range.lowerBound || event.relativeMs > range.upperBound { return false }
        }
        return true
    }

    public func refreshTimeline() {
        guard let sessionID = activeSessionID, backend != nil else {
            timelineEvents = []
            sessionTimelineEvents = []
            timelineEvictedCount = 0
            timelineRetainedFromMs = nil
            timelineOutputEvictedCount = 0
        timelineOutputEvictedCount = 0
            selectedTimelineEventID = nil
            return
        }
        // Show what is already retained right away; the query fills in the rest.
        applyTimelineFilters(sessionID: sessionID)
        // Query unfiltered and replace the cache, so evicted events do not come back
        // and changing a filter cannot lose events.
        perform(.inspection(sessionID), {
            $0.queryTimeline(sessionID: sessionID, categories: [], search: nil, rangeStartMs: nil, rangeEndMs: nil)
        }) { controller, result in
            guard controller.activeSessionID == sessionID else { return }
            controller.storeTimeline(result, sessionID: sessionID)
        }
    }

    private func storeTimeline(_ result: DebugTimelineQueryResult, sessionID: UInt64) {
        let window = result.events.sorted { $0.id < $1.id }
        updateCache(sessionID) { cache in
            // Batches can arrive while the query runs.
            let last = window.last?.id ?? 0
            cache.timeline = window + cache.timeline.filter { $0.id > last }
            Self.trimTimeline(&cache.timeline)
        }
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

    /// Why a stop has no snapshot (#490). Snapshots dropped for the history
    /// limit are the oldest ones, so a stop that old gets no reason.
    public func missingSnapshotNotice(for event: DiagnosticTimelineEvent) -> String? {
        guard isMissingHistoricalSnapshot(event) else { return nil }
        if event.sessionId == activeSessionID, (historicalNavigationState?.evictedCount ?? 0) > 0 {
            let events = sessionCaches[event.sessionId]?.timeline ?? timelineEvents
            let oldestSaved = events.first { $0.snapshotId != nil && Self.isStopEvent($0) }
            if oldestSaved.map({ event.relativeMs < $0.relativeMs }) ?? true {
                return "No snapshot available"
            }
        }
        return "No snapshot: execution resumed first"
    }

    /// The timeline rows Rust records for a debugger stop.
    private static func isStopEvent(_ event: DiagnosticTimelineEvent) -> Bool {
        switch event.category {
        case .breakpoint, .step, .exception: true
        case .lifecycle: event.title == "Paused at entry" || event.title == "Debugger paused"
        default: false
        }
    }

    /// Typing in the timeline search filters retained events without a backend call.
    private func scheduleTimelineFilter() {
        timelineFilterTask?.cancel()
        guard let sessionID = activeSessionID, let delay = backend?.callExecutor.filterDebounce else { return }
        guard delay > .zero else {
            applyTimelineFilters(sessionID: sessionID)
            return
        }
        timelineFilterTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.activeSessionID == sessionID else { return }
            self.applyTimelineFilters(sessionID: sessionID)
        }
    }

    /// Read from the shown rows, so a filtered or evicted event leaves the pane empty.
    public var selectedTimelineEvent: DiagnosticTimelineEvent? {
        timelineEvents.first { $0.id == selectedTimelineEventID }
    }

    /// Process memory at the selected event, with the change since the previous stop (#849).
    /// `nil` hides the row.
    public var selectedTimelineEventMemory: String? {
        guard let event = selectedTimelineEvent else { return nil }
        // The sampler ticks once a second; anything older than two ticks is not "at" the event.
        func memory(at time: UInt64) -> Double? {
            telemetrySamples.last { !$0.isGap && $0.relativeMs <= time }
                .flatMap { time - $0.relativeMs <= 2_000 ? $0.processMemoryMB : nil }
        }
        guard let current = memory(at: event.relativeMs) else { return nil }
        let locale = Locale(identifier: "en_US_POSIX")
        let text = String(format: "%.1f MB", locale: locale, current)
        let previousStop = sessionTimelineEvents.last {
            $0.id < event.id && $0.relativeMs <= event.relativeMs && Self.isStopEvent($0)
        }
        guard let previous = previousStop.flatMap({ memory(at: $0.relativeMs) }) else { return text }
        return text + String(format: " (%+.1f MB)", locale: locale, current - previous)
    }

    /// `#12`, with the name only while the event belongs to the current stop (#849).
    public var selectedTimelineEventThread: String? {
        guard let event = selectedTimelineEvent, let threadID = event.threadId else { return nil }
        let isCurrentStop = activeSession?.stage == .paused && activeSession?.stopGeneration == event.stopGeneration
        guard isCurrentStop,
              let name = threads.first(where: { $0.id == threadID })?.name, !name.isEmpty,
              name != "Thread \(threadID)" else {
            return "#\(threadID)"
        }
        return "#\(threadID) · \(name)"
    }

    public func clearTimelineSelection() {
        selectedTimelineEventID = nil
    }

    public func selectTimelineEvent(id: UInt64) {
        selectedTimelineEventID = timelineEvents.contains(where: { $0.id == id }) ? id : nil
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
        guard let sessionID = activeSessionID, backend != nil else {
            telemetrySamples = []
            return
        }
        perform(.inspection(sessionID), {
            $0.telemetrySamples(sessionID: sessionID, rangeStartMs: nil, rangeEndMs: nil)
        }) { controller, loaded in
            guard controller.activeSessionID == sessionID else { return }
            let combined = controller.mergeTelemetrySamples((controller.sessionCaches[sessionID]?.telemetry ?? []) + loaded)
            controller.updateCache(sessionID) { $0.telemetry = combined }
            controller.telemetrySamples = combined
        }
    }

    public func toggleTelemetryRecording() {
        guard let session = activeSession else { return }
        let sessionID = session.sessionId
        let newValue = !isTelemetryRecording
        perform(.workspace, { $0.setTelemetryRecording(sessionID: sessionID, recording: newValue) }) { controller, _ in
            controller.updateCache(sessionID) { $0.isRecordingTelemetry = newValue }
            if controller.activeSessionID == sessionID {
                controller.isTelemetryRecording = newValue
            }
        }
    }

    public func setSelectedTimeRange(_ range: ClosedRange<UInt64>?) {
        selectedTimeRangeMs = range
        timeRangeSessionID = activeSessionID
        perfTipIntervalMessage = nil
        memorySnapshotNotice = nil
        refreshMemorySnapshots()
        refreshTimeline()
        refreshCPUProfile()
    }

    // MARK: - Diagnostic Tools: CPU

    public func toggleCPUProfiling() {
        guard let sessionID = activeSessionID else { return }
        let target = !isCPUProfilingRecording
        cpuProfilingError = nil
        perform(.inspection(sessionID), { $0.setCPUProfiling(sessionID: sessionID, enabled: target) }) { controller, enabled in
            guard controller.activeSessionID == sessionID else { return }
            controller.isCPUProfilingRecording = enabled && target
            if target && !enabled {
                controller.cpuProfilingError = "CPU profiling could not start for this session."
            }
            let recording = controller.isCPUProfilingRecording
            controller.updateCache(sessionID) { $0.isRecordingCPU = recording }
            controller.refreshCPUProfile(syncRecording: false)
        }
    }

    public func refreshCPUProfile() {
        refreshCPUProfile(syncRecording: true)
    }

    private func refreshCPUProfile(syncRecording: Bool) {
        guard let sessionID = activeSessionID, backend != nil else {
            cpuProfileSnapshot = nil
            if syncRecording { isCPUProfilingRecording = false }
            return
        }
        let range = selectedTimeRangeMs
        let mine = justMyCode
        let external = cpuShowExternalCode
        perform(.inspection(sessionID), {
            $0.getCPUProfile(
                sessionID: sessionID,
                rangeStartMs: range?.lowerBound,
                rangeEndMs: range?.upperBound,
                justMyCode: mine,
                showExternalCode: external
            )
        }) { controller, snapshot in
            guard controller.activeSessionID == sessionID, controller.selectedTimeRangeMs == range,
                  controller.cpuShowExternalCode == external else { return }
            controller.cpuProfileSnapshot = snapshot
            if syncRecording {
                controller.isCPUProfilingRecording = snapshot.isRecording
                controller.updateCache(sessionID) { $0.isRecordingCPU = snapshot.isRecording }
            } else {
                let recording = controller.isCPUProfilingRecording
                controller.updateCache(sessionID) { $0.isRecordingCPU = recording }
            }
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
        guard let sessionID = activeSessionID else { return }
        setMemorySnapshotFailure(nil, for: sessionID)
        perform(.inspection(sessionID), { $0.takeMemorySnapshot(sessionID: sessionID) }) { controller, summary in
            controller.setMemorySnapshotFailure(summary.failure, for: sessionID)
            guard controller.activeSessionID == sessionID else { return }
            controller.applyMemorySnapshotSummary(summary)
        }
    }

    private func setMemorySnapshotFailure(_ failure: MemorySnapshotFailure?, for sessionID: UInt64) {
        updateCache(sessionID) { $0.memoryFailure = failure }
        guard activeSessionID == sessionID else { return }
        memorySnapshotFailure = failure
    }

    /// "Continue first" guidance is stale once the app runs.
    private func clearRunningAppRequirement(for sessionID: UInt64) {
        guard sessionCaches[sessionID]?.memoryFailure?.requiresRunningApp == true else { return }
        setMemorySnapshotFailure(nil, for: sessionID)
    }

    private func applyMemorySnapshotSummary(_ summary: MemorySnapshotSummary) {
        // A refused request stored nothing, so it cannot have removed anything.
        guard summary.snapshotID != 0, summary.sessionID == activeSessionID else { return }
        removedMemorySnapshotID = summary.removedSnapshotID
        if let removed = summary.removedSnapshotID {
            memorySnapshots.removeAll { $0.snapshotID == removed }
            allMemorySnapshots.removeAll { $0.snapshotID == removed }
            if baselineMemorySnapshotID == removed { baselineMemorySnapshotID = nil }
        }
        guard summary.failure == nil else { return }
        if allMemorySnapshots.isEmpty {
            allMemorySnapshots = memorySnapshots
        }
        if let index = allMemorySnapshots.firstIndex(where: { $0.snapshotID == summary.snapshotID }) {
            allMemorySnapshots[index] = summary
        } else {
            allMemorySnapshots.append(summary)
        }
        allMemorySnapshots.sort { $0.snapshotID < $1.snapshotID }

        if let range = selectedTimeRangeMs, !range.contains(summary.relativeMs) {
            memorySnapshots = allMemorySnapshots.filter { range.contains($0.relativeMs) }
            memorySnapshotNotice = DiagnosticFormatting.memorySnapshotOutsideIntervalNotice(
                snapshotID: summary.snapshotID,
                relativeMs: summary.relativeMs,
                range: range
            )
            return
        }

        memorySnapshots = allMemorySnapshots.filter { snapshot in
            selectedTimeRangeMs.map { $0.contains(snapshot.relativeMs) } ?? true
        }
        memorySnapshotNotice = nil
        // The new card is drawn as selected, so its heap has to load too (#1115).
        showMemorySnapshot(summary.snapshotID)
    }

    /// Selects a snapshot against the default baseline its card menu offers.
    public func showMemorySnapshot(_ snapshotID: UInt64) {
        let baseline = memorySnapshots.last { $0.snapshotID < snapshotID }?.snapshotID
        compareMemorySnapshots(snapshotID: snapshotID, baselineID: baseline)
    }

    public func compareMemorySnapshots(snapshotID: UInt64, baselineID: UInt64?) {
        guard let sessionID = activeSessionID, backend != nil else {
            memoryComparison = nil
            return
        }
        selectedMemorySnapshotID = snapshotID
        baselineMemorySnapshotID = baselineID
        memoryComparison = nil
        let search = trimmedOrNil(memorySearchQuery)
        let hideSystemTypes = memoryHideSystemTypes
        perform(.inspection(sessionID), {
            $0.compareMemorySnapshots(
                sessionID: sessionID,
                snapshotID: snapshotID,
                baselineSnapshotID: baselineID,
                search: search,
                hideSystemTypes: hideSystemTypes
            )
        }) { controller, comparison in
            guard controller.trimmedOrNil(controller.memorySearchQuery) == search,
                  controller.memoryHideSystemTypes == hideSystemTypes,
                  controller.isCurrentMemoryComparison(
                      comparison,
                      sessionID: sessionID,
                      snapshotID: snapshotID,
                      baselineID: baselineID
                  ) else { return }
            var shown = comparison
            // With nothing to compare against no type is new, and the badges crowd out the names (#1033).
            if shown.baselineSnapshotID == nil {
                for index in shown.rows.indices { shown.rows[index].isNewType = false }
            }
            controller.memoryComparison = shown
        }
    }

    private func isCurrentMemoryComparison(
        _ comparison: MemorySnapshotComparison,
        sessionID: UInt64,
        snapshotID: UInt64,
        baselineID: UInt64?
    ) -> Bool {
        guard activeSessionID == sessionID,
              selectedMemorySnapshotID == snapshotID,
              baselineMemorySnapshotID == baselineID,
              comparison.sessionID == sessionID,
              comparison.snapshotID == snapshotID,
              comparison.baselineSnapshotID == baselineID,
              memorySnapshots.contains(where: { $0.snapshotID == snapshotID })
        else { return false }
        if let baselineID {
            guard memorySnapshots.contains(where: { $0.snapshotID == baselineID }) else { return false }
        }
        return true
    }

    public func refreshMemorySnapshots() {
        guard let sessionID = activeSessionID, backend != nil else {
            memorySnapshots = []
            allMemorySnapshots = []
            memorySnapshotNotice = nil
            selectedMemorySnapshotID = nil
            baselineMemorySnapshotID = nil
            removedMemorySnapshotID = nil
            memoryComparison = nil
            return
        }
        perform(.inspection(sessionID), { $0.listMemorySnapshots(sessionID: sessionID) }) { controller, loaded in
            guard controller.activeSessionID == sessionID else { return }
            controller.applyMemorySnapshotList(loaded)
        }
    }

    private func applyMemorySnapshotList(_ loaded: [MemorySnapshotSummary]) {
        guard let sessionID = activeSessionID else { return }
        allMemorySnapshots = loaded.filter { $0.failure == nil }.sorted { $0.snapshotID < $1.snapshotID }
        let previousBaseline = baselineMemorySnapshotID
        memorySnapshots = allMemorySnapshots.filter { snapshot in
            selectedTimeRangeMs.map { $0.contains(snapshot.relativeMs) } ?? true
        }
        if let selected = selectedMemorySnapshotID, !memorySnapshots.contains(where: { $0.snapshotID == selected }) {
            selectedMemorySnapshotID = nil
        }
        if selectedMemorySnapshotID == nil {
            memoryComparison = nil
        }
        if let baseline = baselineMemorySnapshotID, !memorySnapshots.contains(where: { $0.snapshotID == baseline }) {
            baselineMemorySnapshotID = nil
        }
        if let comparison = memoryComparison,
           let selected = selectedMemorySnapshotID,
           !isCurrentMemoryComparison(
               comparison,
               sessionID: sessionID,
               snapshotID: selected,
               baselineID: baselineMemorySnapshotID
           ) {
            memoryComparison = nil
        }
        if let selected = selectedMemorySnapshotID,
           previousBaseline != nil,
           baselineMemorySnapshotID == nil {
            compareMemorySnapshots(snapshotID: selected, baselineID: nil)
        }
        if selectedTimeRangeMs == nil {
            memorySnapshotNotice = nil
        }
    }

    /// Opens a CPU frame's definition, or says beside the row why it cannot.
    public func openCPUFrame(_ node: CpuProfileNode, rowID: String) {
        cpuFrameNotice = nil
        cpuFrameRevision &+= 1
        if let file = node.sourceFile, let line = node.sourceLine {
            onOpenLocation?(file, line, nil)
            return
        }
        guard let sessionID = activeSessionID else { return }
        let revision = cpuFrameRevision
        let identity = node.sourceIdentity
        let isExternalCode = node.isExternalCode
        let isUnresolved = node.isUnresolved
        perform(.inspection(sessionID), {
            $0.resolveCPUFrameSource(
                sessionID: sessionID,
                identity: identity,
                isExternalCode: isExternalCode,
                isUnresolved: isUnresolved
            )
        }) { controller, resolution in
            // A later activation or another session makes this answer stale.
            guard controller.activeSessionID == sessionID, controller.cpuFrameRevision == revision else { return }
            if resolution.resolved, let location = resolution.location {
                controller.onOpenLocation?(location.filePath, location.line, location.column)
            } else {
                controller.cpuFrameNotice = CpuFrameNotice(rowID: rowID, message: resolution.message)
            }
        }
    }

    // MARK: - Status bar

    /// The status bar line for a state the user has to act on or know about.
    public var statusNotice: String? {
        guard hasLiveSession, !isHistoricalMode, let session = activeSession else { return nil }
        let isPaused = session.stage == .paused
        let stage = isPaused ? "Paused" : "Running"
        let process = session.pid.map { "PID \($0)" }
        if isHotReloadOff {
            return "Hot Reload disabled for \(process ?? session.processName) · Rebuild and Restart required"
        }
        if lastHotReloadResult?.outcome == .rejected, lastHotReloadResult?.modules.isEmpty == false {
            return "Hot Reload · Validation failed · Zero changes applied"
        }
        // The latest Apply wins over an earlier success (#1117).
        if lastHotReloadResult?.outcome == .noChanges {
            return "\(stage) · Hot Reload · No code changes found"
        }
        if appliedWhilePausedAtCurrentStop {
            return "Paused · Code changes applied · Next call runs the new code"
        }
        if !isPaused, let count = appliedWhileRunningFileCounts[session.sessionId] {
            return "Running · Hot Reload applied · \(count) \(count == 1 ? "file" : "files")"
        }
        if let failure = memorySnapshotFailure {
            if failure.requiresRunningApp {
                return "\(stage) · Heap capture unavailable until the app runs"
            }
            if failure.message.hasPrefix("Timed out") {
                return "\(stage) · Snapshot timed out · Previous snapshots preserved"
            }
        }
        let name = [session.processName, process].compactMap { $0 }.joined(separator: " · ")
        switch applicationInputStatus?.state {
        case .available where !isPaused: return "\(name) · Running · Application Input available"
        case .closed: return "\(name) · Application input is closed"
        default: return nil
        }
    }

    // MARK: - Web launch

    /// Catches up on a state announced before the session was known here.
    private func loadWebLaunchState(sessionID: UInt64) {
        perform(.immediate, { $0.webLaunchState(sessionID: sessionID) }) { controller, state in
            guard let state, controller.webLaunchStates[sessionID] == nil,
                  !controller.evictedSessionIDs.contains(sessionID) else { return }
            controller.webLaunchStates[sessionID] = state
        }
    }

    public func recheckWebLaunchCertificate() {
        guard let sessionID = activeSessionID, !isRecheckingWebCertificate else { return }
        isRecheckingWebCertificate = true
        perform(.immediate, { $0.recheckWebLaunchCertificate(sessionID: sessionID) }) { controller, state in
            controller.isRecheckingWebCertificate = false
            guard let state, !controller.evictedSessionIDs.contains(sessionID) else { return }
            controller.webLaunchStates[sessionID] = state
        }
    }

    // MARK: - Application input

    public func refreshApplicationInput() {
        guard let sessionID = activeSessionID else { return }
        applicationInputRevision &+= 1
        let revision = applicationInputRevision
        perform(.immediate, { $0.applicationInput(sessionID: sessionID) }) { controller, status in
            guard controller.activeSessionID == sessionID,
                  controller.applicationInputRevision == revision else { return }
            controller.applicationInputStatus = status
            if status.state != .available { controller.applicationInputDrafts[sessionID] = nil }
        }
    }

    /// Sends the draft as one line, blank included, to the viewed process only.
    public func sendApplicationInput() {
        guard canSendApplicationInput, let sessionID = activeSessionID,
              let generation = applicationInputStatus?.processGeneration else { return }
        let line = applicationInputDraft
        guard line.utf8.count <= 1_000 else {
            applicationInputError = "One line can be up to 1,000 bytes."
            return
        }
        applicationInputError = nil
        sendingInputSessionIDs.insert(sessionID)
        perform(.immediate, {
            $0.sendApplicationInput(sessionID: sessionID, processGeneration: generation, line: line)
        }) { controller, result in
            controller.sendingInputSessionIDs.remove(sessionID)
            if result.accepted, controller.applicationInputDrafts[sessionID] == line {
                controller.applicationInputDrafts[sessionID] = nil
            }
            guard controller.activeSessionID == sessionID else { return }
            if !result.accepted { controller.applicationInputError = result.message }
            controller.refreshApplicationInput()
        }
    }

    // MARK: - Hot Reload

    public func applyCodeChanges(updatedFiles: [DebugEnvVar]) {
        guard let session = activeSession, !isHotReloadOff else { return }
        let sessionID = session.sessionId
        applyingCodeChangesSessionIDs.insert(sessionID)
        perform(.control(sessionID), {
            $0.applyHotReload(sessionID: sessionID, updatedFiles: updatedFiles)
        }) { controller, result in
            controller.applyingCodeChangesSessionIDs.remove(sessionID)
            controller.recordHotReload(result, for: sessionID)
            guard controller.activeSessionID == sessionID else { return }
            controller.lastHotReloadResult = result
            controller.applyHotReloadPromptState(result)
        }
    }

    private func recordHotReload(_ result: HotReloadApplyResult, for sessionID: UInt64) {
        updateCache(sessionID) { cache in
            cache.hotReload = result
            recordAppliedWhilePaused(result, for: sessionID)
            recordAppliedWhileRunning(result, for: sessionID)
            if result.outcome.turnsHotReloadOff { hotReloadOffSessionIDs.insert(sessionID) }
        }
    }

    private func recordAppliedWhileRunning(_ result: HotReloadApplyResult, for sessionID: UInt64) {
        guard result.outcome != .noChanges else { return }
        let isRunning = sessions.first(where: { $0.sessionId == sessionID })?.stage == .running
        appliedWhileRunningFileCounts[sessionID] =
            result.outcome == .applied && result.applied && isRunning ? result.appliedFileCount : nil
    }

    /// A later update that did not apply takes the success wording back.
    private func recordAppliedWhilePaused(_ result: HotReloadApplyResult, for sessionID: UInt64) {
        guard result.outcome != .noChanges else { return }
        guard result.applied, sessions.first(where: { $0.sessionId == sessionID })?.stage == .paused else {
            appliedWhilePausedSessionIDs.remove(sessionID)
            return
        }
        appliedWhilePausedSessionIDs.insert(sessionID)
        dismissedAppliedWhilePausedSessionIDs.remove(sessionID)
    }

    public func dismissAppliedWhilePausedNotice() {
        guard let sessionID = activeSessionID else { return }
        dismissedAppliedWhilePausedSessionIDs.insert(sessionID)
    }

    /// "Resume first" guidance is stale once the app runs.
    private func clearRunningRequiredResult(for sessionID: UInt64) {
        guard sessionCaches[sessionID]?.hotReload?.outcome == .runningRequired else { return }
        updateCache(sessionID) { $0.hotReload = nil }
        if activeSessionID == sessionID { lastHotReloadResult = nil }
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
        // Watches and pins hold live values, which are not this stop's (#851).
        frameRevision &+= 1
        dimLiveValues()
        if refreshNavigation, activeSessionID == snapshot.sessionID {
            let sessionID = snapshot.sessionID
            perform(.inspection(sessionID), { $0.historicalNavigationState(sessionID: sessionID) }) {
                guard $0.activeSessionID == sessionID else { return }
                $0.historicalNavigationState = $1
            }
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
        // A Break All stop in library code shows the nearest user frame, whose
        // locals the snapshot holds, as the live stop does (#1126).
        var shownFrame = snapshot.frames.first
        if snapshot.reason == .pause, shownFrame?.sourceFile == nil,
           let userFrame = Self.nearestUserFrame(in: snapshot.frames) {
            shownFrame = userFrame
        }
        selectedFrameID = shownFrame?.frameID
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
        if let frame = shownFrame,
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

    private func navigateHistory(
        _ move: @escaping @Sendable (any DebugBackend, UInt64) -> DebugHistoricalSnapshot?,
        then apply: @escaping @MainActor (DebugController, DebugHistoricalSnapshot?) -> Void
    ) {
        guard let session = activeSession else { return }
        let sessionID = session.sessionId
        let stopGeneration = session.stopGeneration
        perform(.control(sessionID), { backend in
            let snapshot = move(backend, sessionID)
            return (snapshot, backend.historicalNavigationState(sessionID: sessionID))
        }) { controller, result in
            guard controller.activeSessionID == sessionID,
                  controller.activeSession?.stopGeneration == stopGeneration else { return }
            controller.historicalNavigationState = result.1
            apply(controller, result.0)
        }
    }

    public func stepBackward() {
        navigateHistory({ $0.stepBackward(sessionID: $1) }) { controller, snapshot in
            guard let snapshot else { return }
            controller.applyHistoricalSnapshot(snapshot, refreshNavigation: false)
        }
    }

    public func stepForward() {
        let wasHistorical = isHistoricalMode
        navigateHistory({ $0.stepForward(sessionID: $1) }) { controller, snapshot in
            if let snapshot {
                controller.applyHistoricalSnapshot(snapshot, refreshNavigation: false)
                return
            }
            guard wasHistorical, let session = controller.activeSession else { return }
            let previous = controller.historicalNavigationState
            controller.historicalNavigationState = HistoricalNavigationState(
                activeSnapshotIndex: nil,
                totalSnapshots: previous?.totalSnapshots ?? 0,
                evictedCount: previous?.evictedCount ?? 0,
                liveReverseExecutionSupported: previous?.liveReverseExecutionSupported ?? false,
                liveReverseExplanation: previous?.liveReverseExplanation ?? ""
            )
            controller.showLiveState(of: session)
        }
    }

    public func activateHistoricalSnapshot(snapshotID: UInt64) {
        navigateHistory({ $0.selectHistoricalSnapshot(sessionID: $1, snapshotID: snapshotID) }) { controller, snapshot in
            guard let snapshot else { return }
            controller.applyHistoricalSnapshot(snapshot, refreshNavigation: false)
        }
    }

    public func returnToLiveDebugging() {
        guard isHistoricalMode else { return }
        guard let session = activeSession, backend != nil else {
            activeHistoricalSnapshot = nil
            return
        }
        returnBackendToLive(sessionID: session.sessionId)
        showLiveState(of: session)
    }

    private func returnBackendToLive(sessionID: UInt64) {
        perform(.control(sessionID), { $0.returnToLive(sessionID: sessionID) }) {
            guard $0.activeSessionID == sessionID else { return }
            $0.historicalNavigationState = $1
        }
    }

    private func showLiveState(of session: DebugSessionSnapshot) {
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
                aiProviderStatusReason = DebugAIContextPresentation.notAvailableYet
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
                aiContextErrorMessage = aiProviderStatusReason ?? DebugAIContextPresentation.notAvailableYet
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
        dismissAIContextPreview()
        return true
    }

    public func dismissHandedOffAgentContext() {
        handedOffAgentContext = nil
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
