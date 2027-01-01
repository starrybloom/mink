import Foundation
import MinkRuntime

/// Backend contract for target discovery, launch profiles, unsaved-input
/// resolution, operations, transcripts, and .NET events (#92–#99).
public protocol BuildRunBackend: AnyObject, Sendable {
    func discoverTargets() -> BuildRunTargetsSnapshot
    func selectTarget(
        targets: BuildRunTargetsSnapshot,
        current: BuildRunTargetSelection?,
        targetID: String,
        configuration: BuildConfiguration,
        framework: String?
    ) -> BuildRunTargetSelectionUpdate
    func inspectLaunchProfiles(projectPath: String) -> BuildRunLaunchProfilesReport
    func resolveUnsavedInputs(dirtyDocuments: [BuildRunDirtyDocument]) -> BuildRunUnsavedResolution
    func startRestore(targetPath: String, targetName: String, framework: String?) -> BuildRunStartResult
    func startBuild(
        targetPath: String,
        targetName: String,
        targetKind: BuildRunTargetKind,
        configuration: BuildConfiguration,
        framework: String?
    ) -> BuildRunStartResult
    func startRun(
        projectPath: String,
        configuration: BuildConfiguration,
        framework: String?,
        profileName: String?
    ) -> BuildRunStartResult
    func cancelOperation(id: UInt64)
    func stopOperation(id: UInt64)
    func transcript(forOperationID id: UInt64) -> BuildRunTranscript?
    func listOperations() -> [BuildRunOperation]
    func subscribeEvents(_ handler: @escaping @Sendable (BuildRunBackendEvent) -> Void) -> AnyObject
    func unsubscribeEvents(_ token: AnyObject)
}

/// Live bridge from the shared `MinkRuntime.WorkspaceTools` handle and the
/// Rust event bus into the app-facing `BuildRunBackend` contract.
public final class LiveBuildRunBackend: BuildRunBackend, @unchecked Sendable {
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
    private var handlers: [UInt64: @Sendable (BuildRunBackendEvent) -> Void] = [:]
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

    // MARK: - Discovery and selection

    public func discoverTargets() -> BuildRunTargetsSnapshot {
        let raw = tools.discoverTargets()
        return BuildRunTargetsSnapshot(
            targets: raw.targets.map(Self.convert(target:)),
            defaultSelection: raw.defaultSelection.map(Self.convert(selection:)),
            workspacePath: raw.workspacePath
        )
    }

    public func selectTarget(
        targets: BuildRunTargetsSnapshot,
        current: BuildRunTargetSelection?,
        targetID: String,
        configuration: BuildConfiguration,
        framework: String?
    ) -> BuildRunTargetSelectionUpdate {
        let result = tools.selectTarget(
            current: current.map(Self.convert(selection:)),
            targetId: targetID,
            configuration: Self.convert(configuration: configuration),
            framework: framework
        )
        return BuildRunTargetSelectionUpdate(
            selection: Self.convert(selection: result.selection),
            target: result.target.map(Self.convert(target:)),
            isValid: result.isValid,
            frameworkResetNotice: result.frameworkResetNotice,
            preservedConfiguration: result.preservedConfiguration
        )
    }

    public func inspectLaunchProfiles(projectPath: String) -> BuildRunLaunchProfilesReport {
        let report = tools.inspectLaunchProfiles(projectPath: projectPath)
        return Self.convert(report: report)
    }

    public func resolveUnsavedInputs(
        dirtyDocuments: [BuildRunDirtyDocument]
    ) -> BuildRunUnsavedResolution {
        let rawInputs = dirtyDocuments.map {
            MinkRuntime.DirtyDocumentInput(
                id: $0.id,
                path: $0.path,
                displayName: $0.displayName,
                relativeDetail: $0.relativeDetail,
                isUntitled: $0.isUntitled
            )
        }
        let resolution = tools.resolveUnsavedInputs(dirtyDocuments: rawInputs)
        return BuildRunUnsavedResolution(
            requiresConfirmation: resolution.requiresConfirmation,
            affectedFiles: resolution.affectedFiles.map {
                BuildRunAffectedFile(
                    id: $0.id,
                    path: $0.path,
                    displayName: $0.displayName,
                    relativeDetail: $0.relativeDetail
                )
            },
            ignoredExternalCount: Int(resolution.ignoredExternalCount),
            ignoredUntitledCount: Int(resolution.ignoredUntitledCount),
            summaryMessage: resolution.summaryMessage
        )
    }

    // MARK: - Operations

    public func startRestore(
        targetPath: String,
        targetName: String,
        framework: String?
    ) -> BuildRunStartResult {
        let result = tools.startRestore(request: MinkRuntime.DotnetRestoreRequest(
            targetPath: targetPath,
            targetName: targetName,
            framework: framework
        ))
        return Self.convert(startResult: result)
    }

    public func startBuild(
        targetPath: String,
        targetName: String,
        targetKind: BuildRunTargetKind,
        configuration: BuildConfiguration,
        framework: String?
    ) -> BuildRunStartResult {
        let result = tools.startBuild(request: MinkRuntime.DotnetBuildRequest(
            targetPath: targetPath,
            targetName: targetName,
            targetKind: Self.convert(kind: targetKind),
            configuration: Self.convert(configuration: configuration),
            framework: framework
        ))
        return Self.convert(startResult: result)
    }

    public func startRun(
        projectPath: String,
        configuration: BuildConfiguration,
        framework: String?,
        profileName: String?
    ) -> BuildRunStartResult {
        let result = tools.startRun(request: MinkRuntime.DotnetRunRequest(
            projectPath: projectPath,
            configuration: Self.convert(configuration: configuration),
            framework: framework,
            profileName: profileName
        ))
        return Self.convert(startResult: result)
    }

    public func cancelOperation(id: UInt64) {
        tools.cancelOperation(id: id)
    }

    public func stopOperation(id: UInt64) {
        tools.stopOperation(id: id)
    }

    public func transcript(forOperationID id: UInt64) -> BuildRunTranscript? {
        tools.getOperationTranscript(id: id).map(Self.convert(transcript:))
    }

    public func listOperations() -> [BuildRunOperation] {
        tools.listOperations().map(Self.convert(operation:))
    }

    // MARK: - Events

    public func subscribeEvents(
        _ handler: @escaping @Sendable (BuildRunBackendEvent) -> Void
    ) -> AnyObject {
        lock.withLock {
            let id = nextHandlerID
            nextHandlerID += 1
            handlers[id] = handler
            return SubscriptionToken(id: id)
        }
    }

    public func unsubscribeEvents(_ token: AnyObject) {
        guard let token = token as? SubscriptionToken else { return }
        _ = lock.withLock { handlers.removeValue(forKey: token.id) }
    }

    private func receive(_ event: BackendEvent) {
        switch event {
        case let .dotnetOperationChanged(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.operationChanged(Self.convert(operation: payload)))
        case let .dotnetOutputAppended(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.outputAppended(
                workspacePath: payload.workspacePath,
                operationID: payload.operationId,
                line: BuildRunTranscriptLine(
                    seq: payload.seq,
                    stream: Self.convert(stream: payload.stream),
                    text: payload.line
                ),
                isTruncated: payload.isTruncated,
                omittedLines: payload.omittedLines,
                truncationNotice: payload.truncationNotice
            ))
        case let .dotnetBuildProblemsUpdated(payload):
            guard workspaceMatches(payload.workspacePath) else { return }
            deliver(.buildProblemsUpdated(Self.convert(problems: payload)))
        default:
            break
        }
    }

    private func deliver(_ event: BuildRunBackendEvent) {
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

    private static func convert(configuration: String?) -> BuildConfiguration? {
        guard let configuration else { return nil }
        switch configuration.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "debug": return .debug
        case "release": return .release
        default: return nil
        }
    }

    private static func convert(kind: BuildRunTargetKind) -> MinkRuntime.DotnetTargetKind {
        switch kind {
        case .solution: return .solution
        case .project: return .project
        }
    }

    private static func convert(kind: MinkRuntime.DotnetTargetKind) -> BuildRunTargetKind {
        switch kind {
        case .solution: return .solution
        case .project: return .project
        }
    }

    private static func convert(stream: MinkRuntime.OutputStreamKind) -> BuildRunOutputStream {
        stream == .stderr ? .stderr : .stdout
    }

    private static func convert(target: MinkRuntime.DotnetTargetDescriptor) -> BuildRunTarget {
        BuildRunTarget(
            id: target.id,
            name: target.name,
            path: target.path,
            kind: convert(kind: target.kind),
            frameworks: target.frameworks,
            isRunnable: target.isRunnable,
            outputType: target.outputType,
            sdk: target.sdk,
            assemblyName: target.assemblyName,
            isTestProject: target.isTestProject,
            memberProjectPaths: target.memberProjectPaths,
            unavailableReason: target.unavailableReason
        )
    }

    private static func convert(selection: MinkRuntime.DotnetTargetSelection) -> BuildRunTargetSelection {
        BuildRunTargetSelection(
            targetID: selection.targetId,
            configuration: selection.configuration == .release ? .release : .debug,
            framework: selection.framework
        )
    }

    private static func convert(selection: BuildRunTargetSelection) -> MinkRuntime.DotnetTargetSelection {
        MinkRuntime.DotnetTargetSelection(
            targetId: selection.targetID,
            configuration: convert(configuration: selection.configuration),
            framework: selection.framework
        )
    }

    private static func convert(operation: MinkRuntime.DotnetOperationSnapshot) -> BuildRunOperation {
        BuildRunOperation(
            id: operation.operationId,
            workspacePath: operation.workspacePath,
            kind: convert(operationKind: operation.kind),
            state: convert(operationState: operation.state),
            capturedTargetName: operation.capturedTargetName,
            capturedTargetPath: operation.capturedTargetPath,
            capturedConfiguration: convert(configuration: operation.capturedConfiguration),
            capturedFramework: operation.capturedFramework,
            capturedProfileName: operation.capturedProfileName,
            sessionTag: operation.sessionTag,
            pid: operation.pid,
            exitCode: operation.exitCode,
            elapsedMs: operation.elapsedMs,
            errorCount: Int(operation.errorCount),
            warningCount: Int(operation.warningCount),
            summaryMessage: operation.summaryMessage
        )
    }

    private static func convert(operationKind: MinkRuntime.DotnetOperationKind) -> BuildRunOperationKind {
        switch operationKind {
        case .restore: return .restore
        case .build: return .build
        case .run: return .run
        }
    }

    private static func convert(operationState: MinkRuntime.DotnetOperationState) -> BuildRunOperationState {
        switch operationState {
        case .running: return .running
        case .succeeded: return .succeeded
        case .failed: return .failed
        case .cancelled: return .cancelled
        case .exited: return .exited
        case .stopped: return .stopped
        case .launchFailed: return .launchFailed
        }
    }

    private static func convert(validationError: MinkRuntime.LaunchProfileValidationError) -> BuildRunLaunchProfileError {
        BuildRunLaunchProfileError(
            profileName: validationError.profileName,
            fieldPath: validationError.fieldPath,
            invalidValue: validationError.invalidValue,
            expected: validationError.expected,
            message: validationError.message
        )
    }

    private static func convert(profile: MinkRuntime.LaunchProfileSummary) -> BuildRunLaunchProfile {
        BuildRunLaunchProfile(
            name: profile.name,
            commandName: profile.commandName,
            isDefault: profile.isDefault,
            detail: profile.detail,
            workingDirectory: profile.workingDirectory,
            workingDirectoryDisplay: profile.workingDirectoryDisplay,
            rawCommandLineArgs: profile.rawCommandLineArgs,
            args: profile.args,
            argsDisplay: profile.argsDisplay,
            applicationUrl: profile.applicationUrl,
            launchBrowser: profile.launchBrowser,
            launchUrl: profile.launchUrl,
            executablePath: profile.executablePath,
            environment: profile.environment.map {
                BuildRunEnvEntry(
                    key: $0.key,
                    displayValue: $0.displayValue,
                    isMasked: $0.isMasked
                )
            },
            maskedEnvCount: Int(profile.maskedEnvCount),
            validationError: profile.validationError.map(convert(validationError:))
        )
    }

    private static func convert(report: MinkRuntime.DotnetLaunchProfilesReport) -> BuildRunLaunchProfilesReport {
        BuildRunLaunchProfilesReport(
            projectPath: report.projectPath,
            settingsFilePath: report.settingsFilePath,
            settingsFileExists: report.settingsFileExists,
            profiles: report.profiles.map(convert(profile:)),
            errors: report.errors.map(convert(validationError:)),
            defaultProfileName: report.defaultProfileName
        )
    }

    private static func convert(transcript: MinkRuntime.OperationTranscriptSnapshot) -> BuildRunTranscript {
        BuildRunTranscript(
            operationID: transcript.operationId,
            lines: transcript.lines.map {
                BuildRunTranscriptLine(
                    seq: $0.seq,
                    stream: $0.stream == .stderr ? .stderr : .stdout,
                    text: $0.text
                )
            },
            totalLinesSeen: transcript.totalLinesSeen,
            omittedLines: transcript.omittedLines,
            omittedBytes: transcript.omittedBytes,
            isTruncated: transcript.isTruncated,
            truncationNotice: transcript.truncationNotice,
            finalOutcome: transcript.finalOutcome
        )
    }

    private static func convert(diagnostic: MinkRuntime.ParsedBuildDiagnostic) -> BuildRunDiagnosticItem {
        let severity: WorkbenchDiagnosticSeverity
        switch diagnostic.severity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "error": severity = .error
        case "warning": severity = .warning
        default: severity = .info
        }
        return BuildRunDiagnosticItem(
            id: diagnostic.id,
            severity: severity,
            code: diagnostic.code,
            message: diagnostic.message,
            filePath: diagnostic.filePath,
            fileName: diagnostic.fileName,
            line: Int(diagnostic.line),
            column: Int(diagnostic.column),
            endLine: Int(diagnostic.endLine),
            endColumn: Int(diagnostic.endColumn),
            projectName: diagnostic.projectName,
            projectPath: diagnostic.projectPath,
            framework: diagnostic.framework,
            targetDisplay: diagnostic.targetDisplay
        )
    }

    private static func convert(problems: MinkRuntime.DotnetBuildProblemsUpdated) -> BuildRunProblemsUpdate {
        BuildRunProblemsUpdate(
            workspacePath: problems.workspacePath,
            operationID: problems.operationId,
            targetPath: problems.targetPath,
            targetDisplay: problems.targetDisplay,
            framework: problems.framework,
            isFinal: problems.isFinal,
            clearedPreviousCount: Int(problems.clearedPreviousCount),
            diagnostics: problems.diagnostics.map(convert(diagnostic:))
        )
    }

    private static func convert(startResult: MinkRuntime.DotnetOperationStartResult) -> BuildRunStartResult {
        BuildRunStartResult(
            started: startResult.started,
            operationID: startResult.operationId,
            operation: startResult.snapshot.map(Self.convert(operation:)),
            rejectionReason: startResult.rejectionReason,
            profileError: startResult.profileError.map(convert(validationError:))
        )
    }
}
