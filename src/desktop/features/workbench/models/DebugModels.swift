import Foundation

// App-facing Swift value models for the .NET debugger surface (#115–#126,
// #242, #248, #250–#252, #259, #490, #819, #821–#824). These types never
// import the generated UniFFI module; `LiveDebugBackend` converts to/from
// `MinkRuntime` types at the service boundary.

// MARK: - Enum aliases & display helpers

extension DebugSessionOwnership {
    public var isAttached: Bool { self == .attached }
}

extension DebugSessionStage {
    public var isTerminal: Bool { self == .exited || self == .failed }
    public var isPaused: Bool { self == .paused }
    public var displayName: String {
        switch self {
        case .ready: return "Ready"
        case .starting: return "Starting"
        case .running: return "Running"
        case .paused: return "Paused"
        case .stopping: return "Stopping"
        case .exited: return "Exited"
        case .failed: return "Failed"
        }
    }
}

extension DebugStopReason {
    public var displayName: String {
        switch self {
        case .entry: return "Entry point"
        case .breakpoint: return "Breakpoint"
        case .functionBreakpoint: return "Function breakpoint"
        case .step: return "Step"
        case .pause: return "Pause"
        case .exception: return "Exception"
        case .runToCursor: return "Run to cursor"
        case .other: return "Other"
        }
    }
}

extension DebugBreakpointVerificationState {
    public var isVerified: Bool { self == .verified }
}

extension DebugHitCountOperator {
    public var displayName: String {
        switch self {
        case .equal: return "= equals"
        case .greaterOrEqual: return ">= is greater than or equal to"
        case .multipleOf: return "% is a multiple of"
        }
    }
}

extension DebugConsoleCategory {
    public var label: String {
        switch self {
        case .stdout: return "stdout"
        case .stderr: return "stderr"
        case .debugWrite: return "debug"
        case .module: return "module"
        case .pause: return "pause"
        case .exception: return "exception"
        case .hotReload: return "hot reload"
        case .replInput: return "repl"
        case .replOutput: return "result"
        case .replError: return "error"
        }
    }
}

extension DiagnosticEventCategory {
    public var id: String { displayName }
    public var displayName: String {
        switch self {
        case .breakpoint: return "Breakpoints"
        case .step: return "Steps"
        case .exception: return "Exceptions"
        case .output: return "Output"
        case .lifecycle: return "Lifecycle"
        case .garbageCollection: return "GC"
        case .memorySnapshot: return "Memory"
        case .hotReload: return "Hot Reload"
        }
    }
}

extension DebugSessionSnapshot {
    public var id: UInt64 { sessionId }
}

/// Tool-window tabs in the Debug tool window (`e0QWm`).
public enum DebugToolWindowTab: String, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case autos
    case locals
    case watch
    case callStack
    case threads
    case breakpoints
    case exceptionSettings
    case diagnosticTools

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .autos: return "Autos"
        case .locals: return "Locals"
        case .watch: return "Watch"
        case .callStack: return "Call Stack"
        case .threads: return "Threads"
        case .breakpoints: return "Breakpoints"
        case .exceptionSettings: return "Exception Settings"
        case .diagnosticTools: return "Diagnostic Tools"
        }
    }

    public var accessibilityIdentifier: String {
        "workbench.debug.tab.\(rawValue)"
    }
}

/// The eight Pencil variants of the debug toolbar (`e0QWm`).
public enum DebugToolbarDisplayState: String, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case paused
    case running
    case starting
    case stepping
    case stopping
    case attached
    case unavailable
    case historical

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .paused: return "Paused"
        case .running: return "Running"
        case .starting: return "Starting"
        case .stepping: return "Stepping"
        case .stopping: return "Stopping"
        case .attached: return "Attached"
        case .unavailable: return "Unavailable"
        case .historical: return "Historical"
        }
    }

    public var allowsContinue: Bool {
        self == .paused || self == .attached
    }

    public var allowsPause: Bool {
        self == .running || self == .attached
    }

    public var allowsStepping: Bool {
        self == .paused || self == .attached
    }
}

// MARK: - #142 AI debugging assistance

public enum DebugAIContextSource: String, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case activeFrame
    case exception
    case locals
    case callStack
    case breakpoints
    case console
    case timeline
    case diagnostics
    case pinnedDataTips
    case sourceCode

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .activeFrame: return "Active frame"
        case .exception: return "Exception"
        case .locals: return "Locals & Autos"
        case .callStack: return "Call Stack"
        case .breakpoints: return "Breakpoints"
        case .console: return "Debug Console"
        case .timeline: return "Timeline"
        case .diagnostics: return "Diagnostic Tools"
        case .pinnedDataTips: return "Pinned DataTips"
        case .sourceCode: return "Source Code"
        }
    }
}

public enum DebugAIProviderStatus: String, Sendable, Equatable, Hashable, CaseIterable {
    case available
    case notConfigured
    case disabled
    case offline
    case unavailable

    public var isAvailable: Bool { self == .available }

    public var displayName: String {
        switch self {
        case .available: return "Available"
        case .notConfigured: return "Not configured"
        case .disabled: return "Disabled"
        case .offline: return "Offline"
        case .unavailable: return "Unavailable"
        }
    }
}

public struct DebugAIContextItem: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var source: DebugAIContextSource
    public var title: String
    public var detail: String
    public var isEnabled: Bool
    public var isTruncated: Bool

    public init(
        id: String,
        source: DebugAIContextSource,
        title: String,
        detail: String = "",
        isEnabled: Bool = true,
        isTruncated: Bool = false
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.detail = detail
        self.isEnabled = isEnabled
        self.isTruncated = isTruncated
    }
}

public struct DebugAIContextPreview: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var title: String
    public var summary: String
    public var includedSources: [DebugAIContextSource]
    public var estimatedTokens: Int?
    public var isTruncated: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        summary: String = "",
        includedSources: [DebugAIContextSource] = [],
        estimatedTokens: Int? = nil,
        isTruncated: Bool = false
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.includedSources = includedSources
        self.estimatedTokens = estimatedTokens
        self.isTruncated = isTruncated
    }
}

// MARK: - Resolution & session requests

public struct DebugAdapterResolution: Sendable, Equatable, Hashable {
    public var available: Bool
    public var programPath: String?
    public var source: String
    public var version: String?
    public var hotReloadDir: String?
    public var state: String
    public var message: String

    public init(
        available: Bool,
        programPath: String? = nil,
        source: String = "none",
        version: String? = nil,
        hotReloadDir: String? = nil,
        state: String = "missing",
        message: String = ""
    ) {
        self.available = available
        self.programPath = programPath
        self.source = source
        self.version = version
        self.hotReloadDir = hotReloadDir
        self.state = state
        self.message = message
    }
}

public struct DebugEnvVar: Sendable, Equatable, Hashable {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// Pure identifier/member-expression extraction for debugger hover DataTips,
/// context-menu watches, QuickWatch, and command-palette caret actions.
public enum DebugExpressionExtractor {
    public static func expression(in text: String, utf16Offset: Int) -> String? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        func isExpressionChar(_ c: unichar) -> Bool {
            (c >= 48 && c <= 57)
                || (c >= 65 && c <= 90)
                || (c >= 97 && c <= 122)
                || c == 95
                || c == 46
        }
        var index = min(max(utf16Offset, 0), ns.length - 1)
        if !isExpressionChar(ns.character(at: index)) {
            if index > 0, isExpressionChar(ns.character(at: index - 1)) {
                index -= 1
            } else {
                return nil
            }
        }
        var start = index
        while start > 0, isExpressionChar(ns.character(at: start - 1)) { start -= 1 }
        var end = index + 1
        while end < ns.length, isExpressionChar(ns.character(at: end)) { end += 1 }
        let trimmed = ns.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func expression(in text: String, selectionRange: NSRange) -> String? {
        guard selectionRange.length > 0 else { return nil }
        let ns = text as NSString
        let location = min(max(0, selectionRange.location), ns.length)
        let length = min(max(0, selectionRange.length), ns.length - location)
        let raw = ns.substring(with: NSRange(location: location, length: length))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains("\n"), !raw.contains("\r") else { return nil }
        return raw
    }

    /// Extracts from a 1-based line/column caret position in plain text.
    public static func expression(in text: String, line: Int, column: Int) -> String? {
        let lines = text.components(separatedBy: CharacterSet.newlines)
        let index = min(max(line - 1, 0), max(0, lines.count - 1))
        guard index < lines.count else { return nil }
        let lineText = lines[index]
        let ns = lineText as NSString
        guard ns.length > 0 else { return nil }
        let offset = min(max(column - 1, 0), ns.length - 1)
        return expression(in: lineText, utf16Offset: offset)
    }
}

public struct DebugLaunchRequest: Sendable, Equatable, Hashable {
    /// Gives a console target a standard input the IDE can write to (#542).
    public var applicationInput: Bool
    /// Web launch profile values; Rust waits for the server and opens the browser (#825).
    public var applicationUrl: String?
    public var launchBrowser: Bool
    public var launchUrl: String?
    public var projectPath: String
    public var targetPath: String
    public var programPath: String
    public var workingDir: String
    public var args: [String]
    public var env: [DebugEnvVar]
    public var configuration: String
    public var framework: String?
    public var profileName: String?
    public var stopAtEntry: Bool
    public var justMyCode: Bool
    public var stepOverPropertiesAndOperators: Bool
    public var hotReloadEnabled: Bool
    public var diagnosticToolsEnabled: Bool
    public var bundledDebuggerDir: String?
    public var bundledHotReloadDir: String?

    public init(
        projectPath: String,
        targetPath: String,
        programPath: String,
        workingDir: String,
        args: [String] = [],
        env: [DebugEnvVar] = [],
        configuration: String = "Debug",
        framework: String? = nil,
        profileName: String? = nil,
        stopAtEntry: Bool = false,
        justMyCode: Bool = true,
        stepOverPropertiesAndOperators: Bool = true,
        hotReloadEnabled: Bool = false,
        diagnosticToolsEnabled: Bool = false,
        bundledDebuggerDir: String? = nil,
        bundledHotReloadDir: String? = nil,
        applicationInput: Bool = false,
        applicationUrl: String? = nil,
        launchBrowser: Bool = false,
        launchUrl: String? = nil
    ) {
        self.applicationUrl = applicationUrl
        self.launchBrowser = launchBrowser
        self.launchUrl = launchUrl
        self.applicationInput = applicationInput
        self.projectPath = projectPath
        self.targetPath = targetPath
        self.programPath = programPath
        self.workingDir = workingDir
        self.args = args
        self.env = env
        self.configuration = configuration
        self.framework = framework
        self.profileName = profileName
        self.stopAtEntry = stopAtEntry
        self.justMyCode = justMyCode
        self.stepOverPropertiesAndOperators = stepOverPropertiesAndOperators
        self.hotReloadEnabled = hotReloadEnabled
        self.diagnosticToolsEnabled = diagnosticToolsEnabled
        self.bundledDebuggerDir = bundledDebuggerDir
        self.bundledHotReloadDir = bundledHotReloadDir
    }
}

public struct DebugAttachRequest: Sendable, Equatable, Hashable {
    public var pid: UInt32
    public var processName: String?
    public var justMyCode: Bool
    public var stepOverPropertiesAndOperators: Bool
    public var diagnosticToolsEnabled: Bool
    public var bundledDebuggerDir: String?

    public init(
        pid: UInt32,
        processName: String? = nil,
        justMyCode: Bool = true,
        stepOverPropertiesAndOperators: Bool = true,
        diagnosticToolsEnabled: Bool = false,
        bundledDebuggerDir: String? = nil
    ) {
        self.pid = pid
        self.processName = processName
        self.justMyCode = justMyCode
        self.stepOverPropertiesAndOperators = stepOverPropertiesAndOperators
        self.diagnosticToolsEnabled = diagnosticToolsEnabled
        self.bundledDebuggerDir = bundledDebuggerDir
    }
}

public struct DebugStartResult: Sendable, Equatable, Hashable {
    public var started: Bool
    public var sessionID: UInt64?
    public var errorState: String?
    public var message: String

    public init(
        started: Bool,
        sessionID: UInt64? = nil,
        errorState: String? = nil,
        message: String = ""
    ) {
        self.started = started
        self.sessionID = sessionID
        self.errorState = errorState
        self.message = message
    }
}

public struct LocalProcessInfo: Identifiable, Sendable, Equatable, Hashable {
    public var pid: UInt32
    public var name: String
    public var commandLine: String
    public var architecture: String
    public var isDotnet: Bool
    public var diagnosticSocketPath: String?
    public var user: String

    public var id: UInt32 { pid }

    public init(
        pid: UInt32,
        name: String,
        commandLine: String,
        architecture: String,
        isDotnet: Bool,
        diagnosticSocketPath: String? = nil,
        user: String
    ) {
        self.pid = pid
        self.name = name
        self.commandLine = commandLine
        self.architecture = architecture
        self.isDotnet = isDotnet
        self.diagnosticSocketPath = diagnosticSocketPath
        self.user = user
    }
}

// MARK: - Session snapshots


// MARK: - Breakpoints

/// A saved breakpoint as the active debug session sees it.
public struct SessionBreakpoint: Identifiable, Sendable, Hashable {
    public var id: String
    public var kind: BreakpointKind
    public var canonicalPath: String?
    public var requestedLine: UInt32?
    public var boundLine: UInt32?
    public var functionName: String?
    public var enabled: Bool
    public var condition: String?
    public var hitCountOperator: DebugHitCountOperator?
    public var hitCountValue: UInt32?
    public var verificationState: DebugBreakpointVerificationState
    public var verificationMessage: String?
    public var sessionId: UInt64?
    /// Source file the active session's binding resolved to, if any (#854).
    public var resolvedSourcePath: String?

    public init(
        id: String,
        kind: BreakpointKind,
        canonicalPath: String?,
        requestedLine: UInt32?,
        boundLine: UInt32?,
        functionName: String?,
        enabled: Bool,
        condition: String?,
        hitCountOperator: DebugHitCountOperator?,
        hitCountValue: UInt32?,
        verificationState: DebugBreakpointVerificationState,
        verificationMessage: String?,
        sessionId: UInt64?,
        resolvedSourcePath: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.canonicalPath = canonicalPath
        self.requestedLine = requestedLine
        self.boundLine = boundLine
        self.functionName = functionName
        self.enabled = enabled
        self.condition = condition
        self.hitCountOperator = hitCountOperator
        self.hitCountValue = hitCountValue
        self.verificationState = verificationState
        self.verificationMessage = verificationMessage
        self.sessionId = sessionId
        self.resolvedSourcePath = resolvedSourcePath
    }

    /// `sessionID` is the live session being shown, if any. Without its binding
    /// the breakpoint is disabled, rejected, unbound in that session, or
    /// pending when nothing is being debugged.
    public init(definition: BreakpointRecord, binding: BreakpointBinding?, sessionID: UInt64?) {
        let fallback: DebugBreakpointVerificationState
        if !definition.enabled {
            fallback = .disabled
        } else if definition.validationError != nil {
            fallback = .rejected
        } else {
            fallback = sessionID == nil ? .pending : .unbound
        }
        self.init(
            id: definition.id,
            kind: definition.kind,
            canonicalPath: definition.canonicalPath,
            requestedLine: definition.requestedLine,
            boundLine: binding?.boundLine,
            functionName: definition.functionName,
            enabled: definition.enabled,
            condition: definition.condition,
            hitCountOperator: definition.hitCountOperator,
            hitCountValue: definition.hitCountValue,
            verificationState: binding?.state ?? fallback,
            verificationMessage: binding?.message ?? definition.validationError,
            sessionId: binding?.sessionId,
            resolvedSourcePath: binding?.sourcePath
        )
    }
}

public struct SourceBreakpointSpec: Sendable, Equatable, Hashable {
    public var id: String?
    public var canonicalPath: String
    public var requestedLine: UInt32
    public var enabled: Bool
    public var condition: String?
    public var hitCountOperator: DebugHitCountOperator?
    public var hitCountValue: UInt32?

    public init(
        id: String? = nil,
        canonicalPath: String,
        requestedLine: UInt32,
        enabled: Bool = true,
        condition: String? = nil,
        hitCountOperator: DebugHitCountOperator? = nil,
        hitCountValue: UInt32? = nil
    ) {
        self.id = id
        self.canonicalPath = canonicalPath
        self.requestedLine = requestedLine
        self.enabled = enabled
        self.condition = condition
        self.hitCountOperator = hitCountOperator
        self.hitCountValue = hitCountValue
    }
}

public struct FunctionBreakpointSpec: Sendable, Equatable, Hashable {
    public var id: String?
    public var functionName: String
    public var enabled: Bool
    public var condition: String?

    public init(
        id: String? = nil,
        functionName: String,
        enabled: Bool = true,
        condition: String? = nil
    ) {
        self.id = id
        self.functionName = functionName
        self.enabled = enabled
        self.condition = condition
    }
}



// MARK: - Exception settings & helper

public struct ExceptionRule: Identifiable, Sendable, Equatable, Hashable {
    public var exceptionType: String
    public var category: String
    public var breakWhenThrown: Bool
    public var breakOnUserUnhandled: Bool
    public var isCustom: Bool

    public var id: String { exceptionType }

    public init(
        exceptionType: String,
        category: String = "Common Language Runtime Exceptions",
        breakWhenThrown: Bool = false,
        breakOnUserUnhandled: Bool = true,
        isCustom: Bool = false
    ) {
        self.exceptionType = exceptionType
        self.category = category
        self.breakWhenThrown = breakWhenThrown
        self.breakOnUserUnhandled = breakOnUserUnhandled
        self.isCustom = isCustom
    }
}

public struct ExceptionCapabilities: Sendable, Equatable, Hashable {
    public var supportsThrown: Bool
    public var supportsUserUnhandled: Bool
    public var supportsPerTypeFilters: Bool
    public var explanation: String
    /// False with no session or before the adapter has initialised: unknown is not unsupported (#846).
    public var isKnown: Bool

    public init(
        supportsThrown: Bool,
        supportsUserUnhandled: Bool,
        supportsPerTypeFilters: Bool,
        explanation: String,
        isKnown: Bool = true
    ) {
        self.isKnown = isKnown
        self.supportsThrown = supportsThrown
        self.supportsUserUnhandled = supportsUserUnhandled
        self.supportsPerTypeFilters = supportsPerTypeFilters
        self.explanation = explanation
    }
}



// MARK: - Inspection

public struct DebugThreadInfo: Identifiable, Sendable, Equatable, Hashable {
    public var id: Int64
    public var name: String
    public var topFrameLocation: String?
    public var isActive: Bool

    public init(
        id: Int64,
        name: String,
        topFrameLocation: String? = nil,
        isActive: Bool = false
    ) {
        self.id = id
        self.name = name
        self.topFrameLocation = topFrameLocation
        self.isActive = isActive
    }
}

public struct DebugStackFrame: Identifiable, Sendable, Equatable, Hashable {
    public var stopGeneration: UInt64
    public var threadID: Int64
    public var frameID: Int64
    public var moduleName: String
    public var methodSignature: String
    public var sourceFile: String?
    public var sourceLine: UInt32?
    public var sourceColumn: UInt32?
    public var isExternalCode: Bool
    public var hasSource: Bool
    /// Frames folded into this `[External Code]` row; 0 for a real frame.
    public var collapsedFrameCount: UInt32

    public var id: String {
        "\(stopGeneration)|\(threadID)|\(frameID)"
    }

    public init(
        stopGeneration: UInt64,
        threadID: Int64,
        frameID: Int64,
        moduleName: String,
        methodSignature: String,
        sourceFile: String? = nil,
        sourceLine: UInt32? = nil,
        sourceColumn: UInt32? = nil,
        isExternalCode: Bool = false,
        hasSource: Bool = false,
        collapsedFrameCount: UInt32 = 0
    ) {
        self.stopGeneration = stopGeneration
        self.threadID = threadID
        self.frameID = frameID
        self.moduleName = moduleName
        self.methodSignature = methodSignature
        self.sourceFile = sourceFile
        self.sourceLine = sourceLine
        self.sourceColumn = sourceColumn
        self.isExternalCode = isExternalCode
        self.hasSource = hasSource
        self.collapsedFrameCount = collapsedFrameCount
    }
}

public struct DebugVariableNode: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var value: String
    public var typeName: String
    public var evaluateName: String?
    public var variablesReference: UInt64
    public var hasChildren: Bool
    public var changed: Bool
    public var errorMessage: String?
    public var canSetValue: Bool

    public init(
        id: String,
        name: String,
        value: String,
        typeName: String = "",
        evaluateName: String? = nil,
        variablesReference: UInt64 = 0,
        hasChildren: Bool = false,
        changed: Bool = false,
        errorMessage: String? = nil,
        canSetValue: Bool = false
    ) {
        self.id = id
        self.name = name
        self.value = value
        self.typeName = typeName
        self.evaluateName = evaluateName
        self.variablesReference = variablesReference
        self.hasChildren = hasChildren
        self.changed = changed
        self.errorMessage = errorMessage
        self.canSetValue = canSetValue
    }
}

public struct DebugVariablesSnapshot: Sendable, Equatable, Hashable {
    public var sessionID: UInt64
    public var stopGeneration: UInt64
    public var frameID: Int64
    public var locals: [DebugVariableNode]
    public var autos: [DebugVariableNode]

    public init(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        locals: [DebugVariableNode] = [],
        autos: [DebugVariableNode] = []
    ) {
        self.sessionID = sessionID
        self.stopGeneration = stopGeneration
        self.frameID = frameID
        self.locals = locals
        self.autos = autos
    }
}

public struct DebugWatchEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var expression: String
    public var value: String
    public var typeName: String
    public var variablesReference: UInt64
    public var hasChildren: Bool
    public var changed: Bool
    public var isStale: Bool
    public var errorMessage: String?

    public init(
        id: String,
        expression: String,
        value: String = "",
        typeName: String = "",
        variablesReference: UInt64 = 0,
        hasChildren: Bool = false,
        changed: Bool = false,
        isStale: Bool = true,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.expression = expression
        self.value = value
        self.typeName = typeName
        self.variablesReference = variablesReference
        self.hasChildren = hasChildren
        self.changed = changed
        self.isStale = isStale
        self.errorMessage = errorMessage
    }
}

public struct DebugEvaluateResult: Identifiable, Sendable, Equatable, Hashable {
    public var sessionID: UInt64
    public var stopGeneration: UInt64
    public var frameID: Int64
    public var expression: String
    public var value: String
    public var typeName: String
    public var variablesReference: UInt64
    public var hasChildren: Bool
    public var errorMessage: String?

    public var id: String {
        "\(sessionID)|\(stopGeneration)|\(frameID)|\(expression)"
    }

    public init(
        sessionID: UInt64,
        stopGeneration: UInt64,
        frameID: Int64,
        expression: String,
        value: String = "",
        typeName: String = "",
        variablesReference: UInt64 = 0,
        hasChildren: Bool = false,
        errorMessage: String? = nil
    ) {
        self.sessionID = sessionID
        self.stopGeneration = stopGeneration
        self.frameID = frameID
        self.expression = expression
        self.value = value
        self.typeName = typeName
        self.variablesReference = variablesReference
        self.hasChildren = hasChildren
        self.errorMessage = errorMessage
    }
}

public struct PinnedDataTipRecord: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var canonicalPath: String
    public var line: UInt32
    public var expression: String
    public var note: String
    public var offsetX: Double
    public var offsetY: Double
    public var collapsed: Bool
    public var value: String
    public var typeName: String
    public var variablesReference: UInt64
    public var hasChildren: Bool
    public var changed: Bool
    public var isAvailable: Bool
    public var errorMessage: String?

    public init(
        id: String,
        canonicalPath: String,
        line: UInt32,
        expression: String,
        note: String = "",
        offsetX: Double = 0,
        offsetY: Double = 0,
        collapsed: Bool = false,
        value: String = "",
        typeName: String = "",
        variablesReference: UInt64 = 0,
        hasChildren: Bool = false,
        changed: Bool = false,
        isAvailable: Bool = false,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.canonicalPath = canonicalPath
        self.line = line
        self.expression = expression
        self.note = note
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.collapsed = collapsed
        self.value = value
        self.typeName = typeName
        self.variablesReference = variablesReference
        self.hasChildren = hasChildren
        self.changed = changed
        self.isAvailable = isAvailable
        self.errorMessage = errorMessage
    }
}

// MARK: - Debug Console


// MARK: - Historical snapshots

public struct DebugHistoricalSnapshot: Identifiable, Sendable, Equatable, Hashable {
    public var snapshotID: UInt64
    public var sessionID: UInt64
    public var stopGeneration: UInt64
    public var timestampMs: UInt64
    public var reason: DebugStopReason
    public var sourceFile: String?
    public var sourceLine: UInt32?
    public var elapsedMs: UInt64?
    public var activeThreadID: Int64?
    public var frames: [DebugStackFrame]
    public var locals: [DebugVariableNode]
    public var autos: [DebugVariableNode]

    public var id: UInt64 { snapshotID }

    public init(
        snapshotID: UInt64,
        sessionID: UInt64,
        stopGeneration: UInt64,
        timestampMs: UInt64,
        reason: DebugStopReason,
        sourceFile: String? = nil,
        sourceLine: UInt32? = nil,
        elapsedMs: UInt64? = nil,
        activeThreadID: Int64? = nil,
        frames: [DebugStackFrame] = [],
        locals: [DebugVariableNode] = [],
        autos: [DebugVariableNode] = []
    ) {
        self.snapshotID = snapshotID
        self.sessionID = sessionID
        self.stopGeneration = stopGeneration
        self.timestampMs = timestampMs
        self.reason = reason
        self.sourceFile = sourceFile
        self.sourceLine = sourceLine
        self.elapsedMs = elapsedMs
        self.activeThreadID = activeThreadID
        self.frames = frames
        self.locals = locals
        self.autos = autos
    }
}

public struct HistoricalNavigationState: Sendable, Equatable, Hashable {
    public var activeSnapshotIndex: UInt32?
    public var totalSnapshots: UInt32
    public var evictedCount: UInt32
    public var liveReverseExecutionSupported: Bool
    public var liveReverseExplanation: String

    public init(
        activeSnapshotIndex: UInt32? = nil,
        totalSnapshots: UInt32 = 0,
        evictedCount: UInt32 = 0,
        liveReverseExecutionSupported: Bool = false,
        liveReverseExplanation: String = ""
    ) {
        self.activeSnapshotIndex = activeSnapshotIndex
        self.totalSnapshots = totalSnapshots
        self.evictedCount = evictedCount
        self.liveReverseExecutionSupported = liveReverseExecutionSupported
        self.liveReverseExplanation = liveReverseExplanation
    }
}

// MARK: - Diagnostic Tools


public struct DebugTimelineEvictionInfo: Sendable, Equatable, Hashable {
    public var evictedCount: UInt64
    public var retainedFromMs: UInt64?
    /// The output events included in `evictedCount`.
    public var outputEvictedCount: UInt64

    public init(evictedCount: UInt64 = 0, retainedFromMs: UInt64? = nil, outputEvictedCount: UInt64 = 0) {
        self.evictedCount = evictedCount
        self.retainedFromMs = retainedFromMs
        self.outputEvictedCount = outputEvictedCount
    }
}

public struct DebugTimelineQueryResult: Sendable, Equatable, Hashable {
    public var events: [DiagnosticTimelineEvent]
    public var evictedCount: UInt64
    public var retainedFromMs: UInt64?
    public var outputEvictedCount: UInt64

    public init(
        events: [DiagnosticTimelineEvent] = [],
        evictedCount: UInt64 = 0,
        retainedFromMs: UInt64? = nil,
        outputEvictedCount: UInt64 = 0
    ) {
        self.events = events
        self.evictedCount = evictedCount
        self.retainedFromMs = retainedFromMs
        self.outputEvictedCount = outputEvictedCount
    }
}


public struct CpuProfileNode: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var functionName: String
    public var moduleName: String
    public var totalCpuMs: Double
    public var totalCpuPercent: Double
    public var selfCpuMs: Double
    public var selfCpuPercent: Double
    public var isExternalCode: Bool
    public var isUnresolved: Bool
    public var sourceFile: String?
    public var sourceLine: UInt32?
    /// Resolved to a source definition only when the frame is opened.
    public var sourceIdentity: CpuFrameSourceIdentity?
    public var children: [CpuProfileNode]

    public init(
        id: String,
        functionName: String,
        moduleName: String = "",
        totalCpuMs: Double = 0,
        totalCpuPercent: Double = 0,
        selfCpuMs: Double = 0,
        selfCpuPercent: Double = 0,
        isExternalCode: Bool = false,
        isUnresolved: Bool = false,
        sourceFile: String? = nil,
        sourceLine: UInt32? = nil,
        sourceIdentity: CpuFrameSourceIdentity? = nil,
        children: [CpuProfileNode] = []
    ) {
        self.id = id
        self.functionName = functionName
        self.moduleName = moduleName
        self.totalCpuMs = totalCpuMs
        self.totalCpuPercent = totalCpuPercent
        self.selfCpuMs = selfCpuMs
        self.selfCpuPercent = selfCpuPercent
        self.isExternalCode = isExternalCode
        self.isUnresolved = isUnresolved
        self.sourceFile = sourceFile
        self.sourceLine = sourceLine
        self.sourceIdentity = sourceIdentity
        self.children = children
    }
}

public struct CpuProfileSnapshot: Sendable, Equatable, Hashable {
    public var sessionID: UInt64
    public var isRecording: Bool
    public var rangeStartMs: UInt64
    public var rangeEndMs: UInt64
    public var totalSamples: UInt64
    /// All samples the session holds, ignoring the selected interval (#879).
    public var sessionSampleCount: UInt64
    public var hotPaths: [CpuProfileNode]
    public var callTree: [CpuProfileNode]

    public init(
        sessionID: UInt64,
        isRecording: Bool = false,
        rangeStartMs: UInt64 = 0,
        rangeEndMs: UInt64 = 0,
        totalSamples: UInt64 = 0,
        sessionSampleCount: UInt64 = 0,
        hotPaths: [CpuProfileNode] = [],
        callTree: [CpuProfileNode] = []
    ) {
        self.sessionID = sessionID
        self.isRecording = isRecording
        self.rangeStartMs = rangeStartMs
        self.rangeEndMs = rangeEndMs
        self.totalSamples = totalSamples
        self.sessionSampleCount = sessionSampleCount
        self.hotPaths = hotPaths
        self.callTree = callTree
    }
}

public struct MemoryHeapTypeRow: Identifiable, Sendable, Equatable, Hashable {
    public var typeName: String
    public var count: UInt64
    public var shallowSizeBytes: UInt64
    public var inclusiveSizeBytes: UInt64
    public var inclusiveIsPartial: Bool
    public var countDiff: Int64
    public var sizeDiff: Int64
    public var isNewType: Bool
    public var isSystemType: Bool
    public var pathsToRoot: [String]

    public var id: String { typeName }

    public init(
        typeName: String,
        count: UInt64 = 0,
        shallowSizeBytes: UInt64 = 0,
        inclusiveSizeBytes: UInt64 = 0,
        inclusiveIsPartial: Bool = false,
        countDiff: Int64 = 0,
        sizeDiff: Int64 = 0,
        isNewType: Bool = false,
        isSystemType: Bool = false,
        pathsToRoot: [String] = []
    ) {
        self.typeName = typeName
        self.count = count
        self.shallowSizeBytes = shallowSizeBytes
        self.inclusiveSizeBytes = inclusiveSizeBytes
        self.inclusiveIsPartial = inclusiveIsPartial
        self.countDiff = countDiff
        self.sizeDiff = sizeDiff
        self.isNewType = isNewType
        self.isSystemType = isSystemType
        self.pathsToRoot = pathsToRoot
    }
}

/// The viewed ended session was evicted because another one ended (#860).
public struct ClearedDebugSession: Sendable, Equatable {
    public var cleared: DebugSessionSnapshot
    /// The ended session Rust kept instead. Nil until Swift has seen it end.
    public var kept: DebugSessionSnapshot?

    public static let title = "Session data cleared"

    public var message: String {
        let reason = kept.map { "\(Self.name($0)) ended" } ?? "another session ended"
        return "\(Self.name(cleared)) was cleared because \(reason). Mink keeps data for one ended session."
    }

    /// Includes the PID because a restart gives two sessions the same name.
    public static func name(_ session: DebugSessionSnapshot) -> String {
        let project = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = project.isEmpty ? session.processName : project
        return session.pid.map { "\(name) (PID \($0))" } ?? name
    }
}

extension HotReloadApplyOutcome {
    var turnsHotReloadOff: Bool { self == .partiallyApplied || self == .uncertain }
}

/// Why opening a CPU frame did nothing, shown beside that row.
public struct CpuFrameNotice: Sendable, Equatable {
    public var rowID: String
    public var message: String
}

/// A capture request that produced no snapshot. Kept apart from the history.
public struct MemorySnapshotFailure: Sendable, Equatable {
    public var status: String
    public var message: String

    public var requiresRunningApp: Bool {
        status == "blocked" && message.contains("need a running app")
    }

    public var title: String {
        if requiresRunningApp { return "Heap capture requires a running app" }
        if message.hasPrefix("Timed out") { return "Snapshot timed out · no snapshot created" }
        return "Snapshot failed · no snapshot created"
    }

    public var detail: String {
        message + (requiresRunningApp
            ? " The current stop and previous snapshots are preserved."
            : " Previous snapshots are preserved.")
    }
}

public struct MemorySnapshotSummary: Identifiable, Sendable, Equatable, Hashable {
    public var snapshotID: UInt64
    public var sessionID: UInt64
    public var timestampMs: UInt64
    public var relativeMs: UInt64
    public var totalObjects: UInt64
    public var totalHeapBytes: UInt64
    public var objectsDiff: Int64
    public var heapBytesDiff: Int64
    public var status: String
    public var errorMessage: String?
    /// The snapshot Rust dropped to stay at the per-session cap. Set only on the
    /// result of the capture that dropped it.
    public var removedSnapshotID: UInt64?

    public var id: UInt64 { snapshotID }

    /// Rust also stores failed and timed out captures; they hold no heap data.
    public var failure: MemorySnapshotFailure? {
        let normalized = status.lowercased()
        guard snapshotID == 0 || !["complete", "ok", "ready"].contains(normalized) else { return nil }
        let message = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MemorySnapshotFailure(
            status: normalized,
            message: message.isEmpty ? "The capture returned status \(status)." : message
        )
    }

    public init(
        snapshotID: UInt64,
        sessionID: UInt64,
        timestampMs: UInt64 = 0,
        relativeMs: UInt64 = 0,
        totalObjects: UInt64 = 0,
        totalHeapBytes: UInt64 = 0,
        objectsDiff: Int64 = 0,
        heapBytesDiff: Int64 = 0,
        status: String = "failed",
        errorMessage: String? = nil,
        removedSnapshotID: UInt64? = nil
    ) {
        self.snapshotID = snapshotID
        self.sessionID = sessionID
        self.timestampMs = timestampMs
        self.relativeMs = relativeMs
        self.totalObjects = totalObjects
        self.totalHeapBytes = totalHeapBytes
        self.objectsDiff = objectsDiff
        self.heapBytesDiff = heapBytesDiff
        self.status = status
        self.errorMessage = errorMessage
        self.removedSnapshotID = removedSnapshotID
    }
}

public struct MemorySnapshotComparison: Sendable, Equatable, Hashable {
    public var sessionID: UInt64
    public var snapshotID: UInt64
    public var baselineSnapshotID: UInt64?
    public var rows: [MemoryHeapTypeRow]
    public var errorMessage: String?

    public init(
        sessionID: UInt64,
        snapshotID: UInt64,
        baselineSnapshotID: UInt64? = nil,
        rows: [MemoryHeapTypeRow] = [],
        errorMessage: String? = nil
    ) {
        self.sessionID = sessionID
        self.snapshotID = snapshotID
        self.baselineSnapshotID = baselineSnapshotID
        self.rows = rows
        self.errorMessage = errorMessage
    }
}

// MARK: - Hot Reload



// MARK: - Backend events

public enum DebugBackendEvent: Sendable, Equatable {
    case sessionUpdated(DebugSessionSnapshot)
    case breakpointsUpdated(BreakpointUpdateEvent)
    case sessionEvicted(sessionID: UInt64)
    case historicalSnapshotRecorded(
        sessionID: UInt64,
        snapshotID: UInt64,
        timelineEventID: UInt64,
        navigation: HistoricalNavigationState
    )
    case consoleBatchAppended(sessionID: UInt64, entries: [DebugConsoleEntry], evictedCount: UInt64)
    case exceptionPaused(ExceptionHelperInfo)
    case timelineBatchAppended(
        sessionID: UInt64,
        entries: [DiagnosticTimelineEvent],
        evictedCount: UInt64,
        outputEvictedCount: UInt64 = 0
    )
    case telemetrySampled(DiagnosticTelemetrySample)
    case hotReloadUpdated(HotReloadApplyResult)
    case webLaunchUpdated(DebugWebLaunchSnapshot)
}

// MARK: - Extensions on re-exported backend payloads

extension DiagnosticTelemetrySample {
    public var processMemoryMB: Double {
        Double(processMemoryBytes) / 1_048_576.0
    }

    public var gcHeapMB: Double {
        Double(gcHeapBytes) / 1_048_576.0
    }

    public var cpuPercent: Double {
        Double(cpuPercentHundredths) / 100.0
    }
}

extension DebugConsoleEntry {
    public var categoryLabel: String {
        switch category {
        case .stdout: return "stdout"
        case .stderr: return "stderr"
        case .debugWrite: return "debug"
        case .module: return "module"
        case .pause: return "pause"
        case .exception: return "exception"
        case .hotReload: return "hot reload"
        case .replInput: return "repl"
        case .replOutput: return "result"
        case .replError: return "error"
        }
    }
}
