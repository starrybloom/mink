import Foundation

// Swift value models for the .NET build, restore, and run surface (#92–#99).
// UI views consume these types without importing the generated UniFFI module.

public enum BuildRunTargetKind: String, Sendable, Equatable {
    case solution
    case project
}

public struct BuildRunTarget: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let path: String
    public let kind: BuildRunTargetKind
    public let frameworks: [String]
    public let isRunnable: Bool
    public let outputType: String?
    public let sdk: String?
    public let assemblyName: String
    public let isTestProject: Bool
    public let memberProjectPaths: [String]
    public let unavailableReason: String?

    public init(
        id: String,
        name: String,
        path: String,
        kind: BuildRunTargetKind,
        frameworks: [String] = [],
        isRunnable: Bool = false,
        outputType: String? = nil,
        sdk: String? = nil,
        assemblyName: String = "",
        isTestProject: Bool = false,
        memberProjectPaths: [String] = [],
        unavailableReason: String? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.kind = kind
        self.frameworks = frameworks
        self.isRunnable = isRunnable
        self.outputType = outputType
        self.sdk = sdk
        self.assemblyName = assemblyName
        self.isTestProject = isTestProject
        self.memberProjectPaths = memberProjectPaths
        self.unavailableReason = unavailableReason
    }
}

public struct BuildRunTargetSelection: Sendable, Equatable {
    public let targetID: String
    public let configuration: BuildConfiguration
    public let framework: String?

    public init(
        targetID: String,
        configuration: BuildConfiguration,
        framework: String?
    ) {
        self.targetID = targetID
        self.configuration = configuration
        self.framework = framework
    }
}

public struct BuildRunTargetSelectionUpdate: Sendable, Equatable {
    public let selection: BuildRunTargetSelection
    public let target: BuildRunTarget?
    public let isValid: Bool
    public let frameworkResetNotice: String?
    public let preservedConfiguration: Bool

    public init(
        selection: BuildRunTargetSelection,
        target: BuildRunTarget?,
        isValid: Bool,
        frameworkResetNotice: String? = nil,
        preservedConfiguration: Bool = false
    ) {
        self.selection = selection
        self.target = target
        self.isValid = isValid
        self.frameworkResetNotice = frameworkResetNotice
        self.preservedConfiguration = preservedConfiguration
    }
}

public struct BuildRunTargetsSnapshot: Sendable, Equatable {
    public let targets: [BuildRunTarget]
    public let defaultSelection: BuildRunTargetSelection?
    public let workspacePath: String?

    public init(
        targets: [BuildRunTarget],
        defaultSelection: BuildRunTargetSelection?,
        workspacePath: String? = nil
    ) {
        self.targets = targets
        self.defaultSelection = defaultSelection
        self.workspacePath = workspacePath
    }
}

public struct BuildRunFrameworkResetNotice: Sendable, Equatable {
    public let message: String
    public let newFramework: String?
    public let oldFramework: String?
    public let projectName: String
    public let configuration: BuildConfiguration

    public init(
        message: String,
        newFramework: String?,
        oldFramework: String?,
        projectName: String,
        configuration: BuildConfiguration
    ) {
        self.message = message
        self.newFramework = newFramework
        self.oldFramework = oldFramework
        self.projectName = projectName
        self.configuration = configuration
    }
}

public struct BuildRunDirtyDocument: Sendable, Equatable, Identifiable {
    public let id: String
    public let path: String?
    public let displayName: String
    public let relativeDetail: String
    public let isUntitled: Bool

    public init(
        id: String,
        path: String?,
        displayName: String,
        relativeDetail: String,
        isUntitled: Bool
    ) {
        self.id = id
        self.path = path
        self.displayName = displayName
        self.relativeDetail = relativeDetail
        self.isUntitled = isUntitled
    }
}

public struct BuildRunAffectedFile: Sendable, Equatable, Identifiable {
    public let id: String
    public let path: String
    public let displayName: String
    public let relativeDetail: String

    public init(
        id: String,
        path: String,
        displayName: String,
        relativeDetail: String
    ) {
        self.id = id
        self.path = path
        self.displayName = displayName
        self.relativeDetail = relativeDetail
    }
}

public struct BuildRunUnsavedResolution: Sendable, Equatable {
    public let requiresConfirmation: Bool
    public let affectedFiles: [BuildRunAffectedFile]
    public let ignoredExternalCount: Int
    public let ignoredUntitledCount: Int
    public let summaryMessage: String

    public init(
        requiresConfirmation: Bool,
        affectedFiles: [BuildRunAffectedFile],
        ignoredExternalCount: Int,
        ignoredUntitledCount: Int,
        summaryMessage: String
    ) {
        self.requiresConfirmation = requiresConfirmation
        self.affectedFiles = affectedFiles
        self.ignoredExternalCount = ignoredExternalCount
        self.ignoredUntitledCount = ignoredUntitledCount
        self.summaryMessage = summaryMessage
    }
}

public enum BuildRunGuardedAction: String, Sendable, Equatable {
    case restore
    case build
    case run

    public var title: String {
        switch self {
        case .restore: return "Restore"
        case .build: return "Build"
        case .run: return "Run"
        }
    }
}

public enum BuildRunSaveGuardState: Sendable, Equatable {
    case confirm(
        action: BuildRunGuardedAction,
        affectedFiles: [BuildRunAffectedFile],
        summaryMessage: String,
        isSaving: Bool
    )
    case saveFailed(
        action: BuildRunGuardedAction,
        failedFile: BuildRunAffectedFile,
        cause: String,
        savedFileNames: [String],
        remainingFiles: [BuildRunAffectedFile],
        isRetrying: Bool
    )
}

public struct BuildRunEnvEntry: Sendable, Equatable, Identifiable {
    public let key: String
    public let displayValue: String
    public let isMasked: Bool

    public var id: String { key }

    public init(key: String, displayValue: String, isMasked: Bool) {
        self.key = key
        self.displayValue = displayValue
        self.isMasked = isMasked
    }
}

public struct BuildRunLaunchProfileError: Sendable, Equatable {
    public let profileName: String?
    public let fieldPath: String
    public let invalidValue: String
    public let expected: String
    public let message: String

    public init(
        profileName: String?,
        fieldPath: String,
        invalidValue: String,
        expected: String,
        message: String
    ) {
        self.profileName = profileName
        self.fieldPath = fieldPath
        self.invalidValue = invalidValue
        self.expected = expected
        self.message = message
    }
}

public struct BuildRunLaunchProfile: Sendable, Equatable, Identifiable {
    public let name: String
    public let commandName: String
    public let isDefault: Bool
    public let detail: String
    public let workingDirectory: String
    public let workingDirectoryDisplay: String
    public let rawCommandLineArgs: String
    public let args: [String]
    public let argsDisplay: String
    public let applicationUrl: String?
    public let launchBrowser: Bool
    public let launchUrl: String?
    public let executablePath: String?
    public let environment: [BuildRunEnvEntry]
    public let maskedEnvCount: Int
    public let validationError: BuildRunLaunchProfileError?

    public var id: String { name }

    public init(
        name: String,
        commandName: String,
        isDefault: Bool,
        detail: String,
        workingDirectory: String,
        workingDirectoryDisplay: String,
        rawCommandLineArgs: String,
        args: [String],
        argsDisplay: String,
        applicationUrl: String?,
        launchBrowser: Bool = false,
        launchUrl: String? = nil,
        executablePath: String?,
        environment: [BuildRunEnvEntry],
        maskedEnvCount: Int,
        validationError: BuildRunLaunchProfileError?
    ) {
        self.name = name
        self.commandName = commandName
        self.isDefault = isDefault
        self.detail = detail
        self.workingDirectory = workingDirectory
        self.workingDirectoryDisplay = workingDirectoryDisplay
        self.rawCommandLineArgs = rawCommandLineArgs
        self.args = args
        self.argsDisplay = argsDisplay
        self.applicationUrl = applicationUrl
        self.launchBrowser = launchBrowser
        self.launchUrl = launchUrl
        self.executablePath = executablePath
        self.environment = environment
        self.maskedEnvCount = maskedEnvCount
        self.validationError = validationError
    }
}

public struct BuildRunLaunchProfilesReport: Sendable, Equatable {
    public let projectPath: String
    public let settingsFilePath: String
    public let settingsFileExists: Bool
    public let profiles: [BuildRunLaunchProfile]
    public let errors: [BuildRunLaunchProfileError]
    public let defaultProfileName: String?

    public init(
        projectPath: String,
        settingsFilePath: String,
        settingsFileExists: Bool,
        profiles: [BuildRunLaunchProfile],
        errors: [BuildRunLaunchProfileError],
        defaultProfileName: String?
    ) {
        self.projectPath = projectPath
        self.settingsFilePath = settingsFilePath
        self.settingsFileExists = settingsFileExists
        self.profiles = profiles
        self.errors = errors
        self.defaultProfileName = defaultProfileName
    }
}

public enum BuildRunOperationKind: String, Sendable, Equatable {
    case restore
    case build
    case run

    public var title: String {
        switch self {
        case .restore: return "Restore"
        case .build: return "Build"
        case .run: return "Run"
        }
    }
}

public enum BuildRunOperationState: String, Sendable, Equatable {
    case running
    case succeeded
    case failed
    case cancelled
    case exited
    case stopped
    case launchFailed

    public var isTerminal: Bool { self != .running }

    public var title: String {
        switch self {
        case .running: return "Running"
        case .succeeded: return "Succeeded"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .exited: return "Exited"
        case .stopped: return "Stopped"
        case .launchFailed: return "Launch failed"
        }
    }
}

public struct BuildRunOperation: Sendable, Equatable, Identifiable {
    public let id: UInt64
    public let workspacePath: String
    public let kind: BuildRunOperationKind
    public let state: BuildRunOperationState
    public let capturedTargetName: String
    public let capturedTargetPath: String
    public let capturedConfiguration: BuildConfiguration?
    public let capturedFramework: String?
    public let capturedProfileName: String?
    public let sessionTag: String?
    public let pid: UInt32?
    public let exitCode: Int32?
    public let elapsedMs: UInt64
    public let errorCount: Int
    public let warningCount: Int
    public let summaryMessage: String
    public var isCancelRequested: Bool

    public init(
        id: UInt64,
        workspacePath: String = "",
        kind: BuildRunOperationKind,
        state: BuildRunOperationState = .running,
        capturedTargetName: String = "",
        capturedTargetPath: String = "",
        capturedConfiguration: BuildConfiguration? = nil,
        capturedFramework: String? = nil,
        capturedProfileName: String? = nil,
        sessionTag: String? = nil,
        pid: UInt32? = nil,
        exitCode: Int32? = nil,
        elapsedMs: UInt64 = 0,
        errorCount: Int = 0,
        warningCount: Int = 0,
        summaryMessage: String = "",
        isCancelRequested: Bool = false
    ) {
        self.id = id
        self.workspacePath = workspacePath
        self.kind = kind
        self.state = state
        self.capturedTargetName = capturedTargetName
        self.capturedTargetPath = capturedTargetPath
        self.capturedConfiguration = capturedConfiguration
        self.capturedFramework = capturedFramework
        self.capturedProfileName = capturedProfileName
        self.sessionTag = sessionTag
        self.pid = pid
        self.exitCode = exitCode
        self.elapsedMs = elapsedMs
        self.errorCount = errorCount
        self.warningCount = warningCount
        self.summaryMessage = summaryMessage
        self.isCancelRequested = isCancelRequested
    }
}

public enum BuildRunOutputStream: String, Sendable, Equatable {
    case stdout
    case stderr
}

public struct BuildRunTranscriptLine: Sendable, Equatable, Identifiable {
    public let seq: UInt64
    public let stream: BuildRunOutputStream
    public let text: String

    public var id: UInt64 { seq }

    public init(seq: UInt64, stream: BuildRunOutputStream, text: String) {
        self.seq = seq
        self.stream = stream
        self.text = text
    }
}

public struct BuildRunTranscript: Sendable, Equatable {
    public let operationID: UInt64
    public var lines: [BuildRunTranscriptLine]
    public var totalLinesSeen: UInt64
    public var omittedLines: UInt64
    public var omittedBytes: UInt64
    public var isTruncated: Bool
    public var truncationNotice: String?
    public var finalOutcome: String?

    public init(
        operationID: UInt64,
        lines: [BuildRunTranscriptLine] = [],
        totalLinesSeen: UInt64 = 0,
        omittedLines: UInt64 = 0,
        omittedBytes: UInt64 = 0,
        isTruncated: Bool = false,
        truncationNotice: String? = nil,
        finalOutcome: String? = nil
    ) {
        self.operationID = operationID
        self.lines = lines
        self.totalLinesSeen = totalLinesSeen
        self.omittedLines = omittedLines
        self.omittedBytes = omittedBytes
        self.isTruncated = isTruncated
        self.truncationNotice = truncationNotice
        self.finalOutcome = finalOutcome
    }
}

public struct BuildRunStartResult: Sendable, Equatable {
    public let started: Bool
    public let operationID: UInt64
    public let operation: BuildRunOperation?
    public let rejectionReason: String?
    public let profileError: BuildRunLaunchProfileError?

    public init(
        started: Bool,
        operationID: UInt64,
        operation: BuildRunOperation?,
        rejectionReason: String?,
        profileError: BuildRunLaunchProfileError?
    ) {
        self.started = started
        self.operationID = operationID
        self.operation = operation
        self.rejectionReason = rejectionReason
        self.profileError = profileError
    }
}

public struct BuildRunDiagnosticItem: Sendable, Equatable {
    public let id: String
    public let severity: WorkbenchDiagnosticSeverity
    public let code: String
    public let message: String
    public let filePath: String
    public let fileName: String
    public let line: Int
    public let column: Int
    public let endLine: Int
    public let endColumn: Int
    public let projectName: String
    public let projectPath: String?
    public let framework: String?
    public let targetDisplay: String

    public init(
        id: String,
        severity: WorkbenchDiagnosticSeverity,
        code: String,
        message: String,
        filePath: String,
        fileName: String,
        line: Int,
        column: Int,
        endLine: Int,
        endColumn: Int,
        projectName: String,
        projectPath: String?,
        framework: String?,
        targetDisplay: String
    ) {
        self.id = id
        self.severity = severity
        self.code = code
        self.message = message
        self.filePath = filePath
        self.fileName = fileName
        self.line = line
        self.column = column
        self.endLine = endLine
        self.endColumn = endColumn
        self.projectName = projectName
        self.projectPath = projectPath
        self.framework = framework
        self.targetDisplay = targetDisplay
    }
}

public struct BuildRunProblemsUpdate: Sendable, Equatable {
    public let workspacePath: String
    public let operationID: UInt64
    public let targetPath: String
    public let targetDisplay: String
    public let framework: String?
    public let isFinal: Bool
    public let clearedPreviousCount: Int
    public let diagnostics: [BuildRunDiagnosticItem]

    public init(
        workspacePath: String,
        operationID: UInt64,
        targetPath: String,
        targetDisplay: String,
        framework: String?,
        isFinal: Bool,
        clearedPreviousCount: Int,
        diagnostics: [BuildRunDiagnosticItem]
    ) {
        self.workspacePath = workspacePath
        self.operationID = operationID
        self.targetPath = targetPath
        self.targetDisplay = targetDisplay
        self.framework = framework
        self.isFinal = isFinal
        self.clearedPreviousCount = clearedPreviousCount
        self.diagnostics = diagnostics
    }
}

public struct BuildRunClearedNotice: Sendable, Equatable {
    public let targetDisplay: String
    public let clearedCount: Int
    public let message: String

    public init(targetDisplay: String, clearedCount: Int, message: String) {
        self.targetDisplay = targetDisplay
        self.clearedCount = clearedCount
        self.message = message
    }
}

public enum BuildRunToolbarStatus: String, Sendable, Equatable {
    case ready
    case library
    case restoring
    case restoreFailed
    case restoreCancelled
    case building
    case buildFailed
    case buildCancelled
    case running
    case runEnded
    case launchFailed

    public var label: String {
        switch self {
        case .ready: return "Ready"
        case .library: return "Library"
        case .restoring: return "Restoring"
        case .restoreFailed: return "Restore failed"
        case .restoreCancelled: return "Cancelled"
        case .building: return "Building"
        case .buildFailed: return "Build failed"
        case .buildCancelled: return "Cancelled"
        case .running: return "Running"
        case .runEnded: return "Run ended"
        case .launchFailed: return "Launch failed"
        }
    }
}

public enum BuildRunBackendEvent: Sendable {
    case operationChanged(BuildRunOperation)
    case outputAppended(
        workspacePath: String,
        operationID: UInt64,
        line: BuildRunTranscriptLine,
        isTruncated: Bool,
        omittedLines: UInt64,
        truncationNotice: String?
    )
    case buildProblemsUpdated(BuildRunProblemsUpdate)
}

public enum BuildRunSaveResult: Sendable, Equatable {
    case saved
    case failed(reason: String)
}
