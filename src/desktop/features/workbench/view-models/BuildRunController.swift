import Foundation
import Observation

/// Owns the .NET build, restore, run, launch profile, save-guard, and
/// multi-operation transcript state for one workspace visit (#92–#99).
@Observable
@MainActor
public final class BuildRunController {
    public static let maximumTranscriptLines = 4096
    public static let maximumTranscriptBytes = 2 * 1024 * 1024
    public static let maximumRetainedCompletedOperations = 32

    public let workspacePath: String
    public let autoRestoreOnOpen: Bool

    @ObservationIgnored private let backend: any BuildRunBackend
    @ObservationIgnored private let workspaceTools: WorkspaceToolsController?
    @ObservationIgnored private var eventToken: AnyObject?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var targetsSnapshot: BuildRunTargetsSnapshot
    @ObservationIgnored private var completedOperationOrder: [UInt64] = []
    @ObservationIgnored private var retainedBytesByOperationID: [UInt64: Int] = [:]
    @ObservationIgnored private var removedLinesByOperationID: [UInt64: UInt64] = [:]
    @ObservationIgnored private var removedBytesByOperationID: [UInt64: UInt64] = [:]
    @ObservationIgnored private var byteCapHitOperations: Set<UInt64> = []
    @ObservationIgnored private var lineCapHitOperations: Set<UInt64> = []
    @ObservationIgnored private var hasTriggeredAutoRestore = false
    @ObservationIgnored private var pendingAutoRestoreTarget: BuildRunTarget?
    @ObservationIgnored private var restoredTargetPaths: Set<String> = []
    @ObservationIgnored private var solutionRestored = false

    private struct PendingDebugBuild {
        let id = UUID()
        let target: BuildRunTarget
        let configuration: BuildConfiguration
        let framework: String?
        let completion: @MainActor (Bool, String?) -> Void
    }
    @ObservationIgnored private var saveGeneration: UInt64 = 0
    @ObservationIgnored private var pendingDebugBuild: PendingDebugBuild?
    @ObservationIgnored private var debugBuildOperationID: UInt64?

    private struct PendingRunPipeline {
        enum Stage {
            case waitingForRestore(UInt64)
            case waitingForBuild(UInt64)
        }
        let targetPath: String
        let targetName: String
        let configuration: BuildConfiguration
        let framework: String?
        let profileName: String?
        var stage: Stage
    }

    // MARK: - Host hooks

    @ObservationIgnored public var dirtyDocumentsProvider: (() -> [BuildRunDirtyDocument])?
    @ObservationIgnored public var saveDocumentHandler: ((String) async -> BuildRunSaveResult)?
    @ObservationIgnored public var openFileHandler: ((String) -> Void)?
    @ObservationIgnored public var onBuildProblemsUpdated: ((BuildRunProblemsUpdate) -> Void)?
    @ObservationIgnored public var onBuildSucceeded: ((_ targetPath: String, _ framework: String?) -> Void)?
    @ObservationIgnored public var onShowOutputRequested: (() -> Void)?
    @ObservationIgnored public var onShowIssuesRequested: (() -> Void)?
    @ObservationIgnored public var onSelectionChanged: (() -> Void)?

    // MARK: - Target selection (#92)

    public private(set) var targets: [BuildRunTarget] = []
    public private(set) var selection: BuildRunTargetSelection?
    public private(set) var frameworkResetNotice: String?
    public private(set) var pickerChangedDuringActiveBuild = false

    // MARK: - Launch profiles (#98)

    public private(set) var launchProfilesReport: BuildRunLaunchProfilesReport?
    public private(set) var selectedProfileName: String?
    public private(set) var malformedProfileError: BuildRunLaunchProfileError?
    public var isLaunchProfilePopoverOpen = false
    public var isTargetPickerOpen = false

    // MARK: - Save guard (#94)

    public private(set) var lastUnsavedResolution: BuildRunUnsavedResolution?
    public private(set) var saveGuardState: BuildRunSaveGuardState?
    public private(set) var pendingActionAfterTrust: BuildRunGuardedAction?

    // MARK: - Operations & transcripts (#93, #95, #96, #99)

    public private(set) var operations: [BuildRunOperation] = []
    public private(set) var transcriptsByOperationID: [UInt64: BuildRunTranscript] = [:]
    public private(set) var selectedTranscriptOperationID: UInt64?
    public private(set) var lastClearedBuildRowsNotice: BuildRunClearedNotice?
    public private(set) var lastStartError: String?
    public private(set) var lastProfileError: BuildRunLaunchProfileError?
    private var pendingRunPipeline: PendingRunPipeline?

    public init(
        workspacePath: String,
        backend: any BuildRunBackend,
        workspaceTools: WorkspaceToolsController? = nil,
        autoRestoreOnOpen: Bool = false
    ) {
        self.workspacePath = workspacePath
        self.autoRestoreOnOpen = autoRestoreOnOpen
        self.backend = backend
        self.workspaceTools = workspaceTools
        self.targetsSnapshot = BuildRunTargetsSnapshot(
            targets: [],
            defaultSelection: nil,
            workspacePath: workspacePath
        )
        self.eventToken = backend.subscribeEvents { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleBackendEvent(event)
            }
        }
    }

    // MARK: - Derived state

    public var selectedTarget: BuildRunTarget? {
        guard let selection else { return nil }
        return targets.first { $0.id == selection.targetID || $0.path == selection.targetID }
    }

    public var selectedProfile: BuildRunLaunchProfile? {
        guard let name = selectedProfileName,
              let report = launchProfilesReport else { return nil }
        return report.profiles.first { $0.name == name }
    }

    public var isPreparingRun: Bool {
        pendingRunPipeline != nil
    }

    public var canRunSelectedTarget: Bool {
        selectedTarget?.isRunnable == true
            && malformedProfileError == nil
            && activeRunOperation == nil
            && pendingRunPipeline == nil
    }

    public var runUnavailableReason: String? {
        guard let target = selectedTarget else { return nil }
        if target.kind == .solution {
            return "Solution · select a runnable project"
        }
        guard target.isRunnable else {
            let reason = target.unavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return reason.isEmpty ? "Library · not runnable" : reason
        }
        if malformedProfileError != nil {
            return "Launch profile is invalid"
        }
        if activeRunOperation != nil {
            return "Run is already active"
        }
        return nil
    }

    public var activeRestoreOperation: BuildRunOperation? {
        operations.first { $0.kind == .restore && !$0.state.isTerminal }
    }

    public var activeBuildOperation: BuildRunOperation? {
        operations.first { $0.kind == .build && !$0.state.isTerminal }
    }

    public var activeRunOperation: BuildRunOperation? {
        operations.first { $0.kind == .run && !$0.state.isTerminal }
    }

    public var concurrentOperations: [BuildRunOperation] {
        operations.filter { !$0.state.isTerminal }
    }

    public var recentOperations: [BuildRunOperation] {
        operations.filter { $0.state.isTerminal }
    }

    public var selectedOperation: BuildRunOperation? {
        guard let selectedTranscriptOperationID else { return nil }
        return operations.first { $0.id == selectedTranscriptOperationID }
    }

    public var selectedTranscript: BuildRunTranscript? {
        guard let selectedTranscriptOperationID else { return nil }
        return transcriptsByOperationID[selectedTranscriptOperationID]
    }

    public var hasActiveOperations: Bool {
        activeRestoreOperation != nil || activeBuildOperation != nil || activeRunOperation != nil
    }

    public var toolbarStatus: BuildRunToolbarStatus {
        if activeRestoreOperation != nil { return .restoring }
        if activeBuildOperation != nil { return .building }
        if activeRunOperation != nil { return .running }
        if let latest = recentOperations.first {
            switch latest.kind {
            case .restore:
                if latest.state == .failed { return .restoreFailed }
                if latest.state == .cancelled { return .restoreCancelled }
            case .build:
                if latest.state == .failed { return .buildFailed }
                if latest.state == .cancelled { return .buildCancelled }
            case .run:
                if latest.state == .launchFailed || latest.state == .failed { return .launchFailed }
                if latest.state == .exited || latest.state == .stopped || latest.state == .cancelled {
                    return .runEnded
                }
            }
        }
        if let target = selectedTarget, target.kind == .project, !target.isRunnable {
            return .library
        }
        return .ready
    }

    // MARK: - Target discovery (#92)

    /// Discovers targets strictly offline; never starts a restore or build.
    public func loadTargets() async {
        guard !isClosed else { return }
        let backend = self.backend
        let snapshot = await Task.detached(priority: .userInitiated) {
            backend.discoverTargets()
        }.value
        guard !isClosed else { return }
        targetsSnapshot = snapshot
        targets = snapshot.targets
        frameworkResetNotice = nil
        pickerChangedDuringActiveBuild = false
        hasTriggeredAutoRestore = false
        pendingAutoRestoreTarget = nil
        restoredTargetPaths = []
        solutionRestored = false
        selection = snapshot.defaultSelection
        if let selection,
           let target = targets.first(where: {
               $0.id == selection.targetID || $0.path == selection.targetID
           }) {
            if target.isRunnable {
                loadLaunchProfiles(for: target.path)
            } else {
                clearLaunchProfiles()
            }
        } else {
            clearLaunchProfiles()
        }
        onSelectionChanged?()

        guard autoRestoreOnOpen else { return }
        let restoreTarget = targets.first(where: { $0.kind == .solution }) ?? selectedTarget
        guard let restoreTarget else { return }
        if let tools = workspaceTools {
            await tools.ensureTrustLoaded()
            guard !isClosed, !hasTriggeredAutoRestore, activeRestoreOperation == nil else { return }
            if tools.isTrusted {
                hasTriggeredAutoRestore = true
                launchAutomaticRestore(target: restoreTarget)
            } else {
                pendingAutoRestoreTarget = restoreTarget
            }
        } else {
            guard !isClosed, !hasTriggeredAutoRestore, activeRestoreOperation == nil else { return }
            hasTriggeredAutoRestore = true
            launchAutomaticRestore(target: restoreTarget)
        }
    }

    private func launchAutomaticRestore(target: BuildRunTarget) {
        guard !isClosed else { return }
        let framework = target.kind == .solution ? nil : selection?.framework
        let result = backend.startRestore(
            targetPath: target.path,
            targetName: target.name,
            framework: framework
        )
        handleStartResult(result, action: .restore, openOutputPanel: false)
    }

    public func selectTarget(id: String) {
        guard !isClosed else { return }
        let configuration = selection?.configuration
            ?? targetsSnapshot.defaultSelection?.configuration
            ?? .debug
        applySelectionRequest(
            targetID: id,
            configuration: configuration,
            framework: selection?.framework
        )
    }

    public func selectConfiguration(_ configuration: BuildConfiguration) {
        guard !isClosed, let selection else { return }
        applySelectionRequest(
            targetID: selection.targetID,
            configuration: configuration,
            framework: selection.framework
        )
    }

    public func selectFramework(_ framework: String) {
        guard !isClosed, let selection else { return }
        applySelectionRequest(
            targetID: selection.targetID,
            configuration: selection.configuration,
            framework: framework
        )
    }

    public func dismissFrameworkResetNotice() {
        frameworkResetNotice = nil
    }

    private func applySelectionRequest(
        targetID: String,
        configuration: BuildConfiguration,
        framework: String?
    ) {
        let update = backend.selectTarget(
            targets: targetsSnapshot,
            current: selection,
            targetID: targetID,
            configuration: configuration,
            framework: framework
        )
        applySelectionUpdate(update)
    }

    private func applySelectionUpdate(_ update: BuildRunTargetSelectionUpdate) {
        let hadActiveBuild = activeBuildOperation != nil || activeRestoreOperation != nil
        let previousTargetID = selection?.targetID
        let changed = update.selection != selection
        selection = update.selection
        frameworkResetNotice = update.frameworkResetNotice
        if hadActiveBuild && changed {
            pickerChangedDuringActiveBuild = true
        }
        if let target = update.target
            ?? targets.first(where: {
                $0.id == update.selection.targetID || $0.path == update.selection.targetID
            }) {
            let targetChanged = previousTargetID != target.id
                || launchProfilesReport?.projectPath != target.path
            if targetChanged {
                if target.isRunnable {
                    loadLaunchProfiles(for: target.path)
                } else {
                    clearLaunchProfiles()
                    isLaunchProfilePopoverOpen = false
                }
            }
        } else {
            clearLaunchProfiles()
            isLaunchProfilePopoverOpen = false
        }
        onSelectionChanged?()
    }

    // MARK: - Launch profiles (#98)

    public func loadLaunchProfiles(for projectPath: String) {
        guard !isClosed else { return }
        let report = backend.inspectLaunchProfiles(projectPath: projectPath)
        launchProfilesReport = report
        if let current = selectedProfileName,
           report.profiles.contains(where: { $0.name == current }) {
            // Preserve the user's chosen profile across reloads of the same project.
        } else if let defaultName = report.defaultProfileName,
                  report.profiles.contains(where: { $0.name == defaultName }) {
            selectedProfileName = defaultName
        } else {
            selectedProfileName = report.profiles.first?.name
        }
        updateMalformedProfileError()
        onSelectionChanged?()
    }

    /// `launchSettings.json` can change outside Mink, so each launch reads it again (#1012).
    /// Returns `false`, and shows why, when the file can no longer be used.
    @discardableResult
    public func reloadLaunchProfiles() -> Bool {
        if let target = selectedTarget, target.isRunnable {
            loadLaunchProfiles(for: target.path)
        }
        guard let error = malformedProfileError else { return true }
        lastProfileError = error
        isLaunchProfilePopoverOpen = true
        return false
    }

    public func selectLaunchProfile(_ name: String) {
        guard let report = launchProfilesReport,
              report.profiles.contains(where: { $0.name == name }) else { return }
        selectedProfileName = name
        updateMalformedProfileError()
        onSelectionChanged?()
    }

    public func toggleLaunchProfilePopover() {
        let next = !isLaunchProfilePopoverOpen
        if next {
            isTargetPickerOpen = false
            reloadLaunchProfiles()
        }
        isLaunchProfilePopoverOpen = next
    }

    public func dismissLaunchProfilePopover() {
        isLaunchProfilePopoverOpen = false
    }

    public func toggleTargetPicker() {
        let next = !isTargetPickerOpen
        if next { isLaunchProfilePopoverOpen = false }
        isTargetPickerOpen = next
    }

    public func dismissTargetPicker() {
        isTargetPickerOpen = false
    }

    public func openLaunchSettings() {
        guard let path = launchProfilesReport?.settingsFilePath, !path.isEmpty else { return }
        isLaunchProfilePopoverOpen = false
        openFileHandler?(path)
    }

    public func dismissClearedBuildRowsNotice() {
        lastClearedBuildRowsNotice = nil
    }

    private func clearLaunchProfiles() {
        launchProfilesReport = nil
        selectedProfileName = nil
        malformedProfileError = nil
        lastProfileError = nil
    }

    private func updateMalformedProfileError() {
        guard let report = launchProfilesReport else {
            malformedProfileError = nil
            return
        }
        if let error = selectedProfile?.validationError {
            malformedProfileError = error
        } else if report.profiles.isEmpty,
                  let rootError = report.errors.first(where: { $0.profileName == nil })
                    ?? report.errors.first {
            malformedProfileError = rootError
        } else {
            malformedProfileError = nil
        }
    }

    // MARK: - Guarded actions (#94)

    public func requestRestore() {
        performGuardedAction(.restore)
    }

    public func requestBuild() {
        performGuardedAction(.build)
    }

    public func requestRun() {
        performGuardedAction(.run)
    }

    private func performGuardedAction(_ action: BuildRunGuardedAction) {
        guard !isClosed else { return }
        switch action {
        case .run:
            guard let target = selectedTarget, target.isRunnable else { return }
            if let error = malformedProfileError {
                lastProfileError = error
                isLaunchProfilePopoverOpen = true
                return
            }
        case .restore, .build:
            guard selectedTarget != nil else { return }
        }
        lastStartError = nil
        guard let tools = workspaceTools else {
            prepareLaunch(action)
            return
        }
        if tools.isClosed { return }
        if !tools.hasLoadedTrust {
            pendingActionAfterTrust = action
            Task { [weak self] in
                await tools.ensureTrustLoaded()
                guard let self, !self.isClosed, self.pendingActionAfterTrust == action else { return }
                self.resumeTrustDependentAction(action)
            }
            return
        }
        resumeTrustDependentAction(action)
    }

    private func resumeTrustDependentAction(_ action: BuildRunGuardedAction) {
        guard !isClosed else { return }
        guard let tools = workspaceTools else {
            pendingActionAfterTrust = nil
            prepareLaunch(action)
            return
        }
        if tools.isTrusted {
            pendingActionAfterTrust = nil
            prepareLaunch(action)
        } else {
            pendingActionAfterTrust = action
            tools.requestWorkspaceTrust()
        }
    }

    /// Called when workspace trust changes so a queued guarded action or
    /// deferred automatic restore can resume.
    public func workspaceTrustDidChange() {
        guard !isClosed else { return }
        guard let tools = workspaceTools, tools.isTrusted else {
            pendingActionAfterTrust = nil
            pendingAutoRestoreTarget = nil
            pendingRunPipeline = nil
            if let pending = pendingDebugBuild {
                pendingDebugBuild = nil
                debugBuildOperationID = nil
                pending.completion(false, "Trust the workspace before debugging.")
            }
            return
        }
        if pendingDebugBuild != nil {
            startDebugBuildPhase()
            return
        }
        if let action = pendingActionAfterTrust {
            pendingActionAfterTrust = nil
            pendingAutoRestoreTarget = nil
            if action == .restore {
                hasTriggeredAutoRestore = true
            }
            prepareLaunch(action)
        } else if !hasTriggeredAutoRestore, let target = pendingAutoRestoreTarget {
            pendingAutoRestoreTarget = nil
            hasTriggeredAutoRestore = true
            launchAutomaticRestore(target: target)
        }
    }

    public func cancelPendingActionAfterTrust() {
        pendingActionAfterTrust = nil
        if let pending = pendingDebugBuild {
            pendingDebugBuild = nil
            debugBuildOperationID = nil
            pending.completion(false, "Workspace trust is required to debug.")
        }
    }

    private func prepareLaunch(_ action: BuildRunGuardedAction) {
        guard !isClosed else { return }
        let dirty = dirtyDocumentsProvider?() ?? []
        let resolution = backend.resolveUnsavedInputs(dirtyDocuments: dirty)
        lastUnsavedResolution = resolution
        if resolution.requiresConfirmation {
            saveGuardState = .confirm(
                action: action,
                affectedFiles: resolution.affectedFiles,
                summaryMessage: resolution.summaryMessage,
                isSaving: false
            )
            return
        }
        if action == .run, let error = malformedProfileError {
            lastProfileError = error
            isLaunchProfilePopoverOpen = true
            return
        }
        launch(action)
    }

    public func confirmSaveAffectedAndContinue() async {
        guard case let .confirm(action, files, summary, isSaving) = saveGuardState,
              !isSaving else { return }
        saveGuardState = .confirm(
            action: action,
            affectedFiles: files,
            summaryMessage: summary,
            isSaving: true
        )
        await saveFiles(files, action: action, savedFileNames: [])
    }

    public func retryFailedSaves() async {
        guard case let .saveFailed(
            action,
            failedFile,
            cause,
            savedFileNames,
            remainingFiles,
            isRetrying
        ) = saveGuardState, !isRetrying else { return }
        saveGuardState = .saveFailed(
            action: action,
            failedFile: failedFile,
            cause: cause,
            savedFileNames: savedFileNames,
            remainingFiles: remainingFiles,
            isRetrying: true
        )
        await saveFiles(remainingFiles, action: action, savedFileNames: savedFileNames)
    }

    public func cancelSaveGuard() {
        saveGeneration &+= 1
        saveGuardState = nil
        if let pending = pendingDebugBuild {
            pendingDebugBuild = nil
            debugBuildOperationID = nil
            pending.completion(false, "Debug launch cancelled.")
        }
    }

    private func saveFiles(
        _ files: [BuildRunAffectedFile],
        action: BuildRunGuardedAction,
        savedFileNames: [String]
    ) async {
        let generation = saveGeneration
        var saved = savedFileNames
        for (index, file) in files.enumerated() {
            guard !isClosed else { return }
            let result: BuildRunSaveResult
            if let handler = saveDocumentHandler {
                result = await handler(file.path)
            } else {
                result = .saved
            }
            guard !isClosed, saveGeneration == generation, saveGuardState != nil else { return }
            switch result {
            case .saved:
                saved.append(file.displayName)
            case .failed(let reason):
                saveGuardState = .saveFailed(
                    action: action,
                    failedFile: file,
                    cause: reason,
                    savedFileNames: saved,
                    remainingFiles: Array(files[index...]),
                    isRetrying: false
                )
                return
            }
        }
        saveGuardState = nil
        if pendingDebugBuild != nil {
            startDebugBuildPhase()
        } else {
            launch(action)
        }
    }

    // MARK: - Debug pre-launch build (#116)

    /// Builds the selected target before the debugger launches, respecting
    /// workspace trust, the unsaved-files save guard, selected target,
    /// configuration, framework and launch profile.
    public func requestBuildForDebugLaunch(
        projectPath: String,
        targetPath: String,
        framework: String?,
        completion: @escaping @MainActor (Bool, String?) -> Void
    ) {
        guard !isClosed else {
            completion(false, "The build service is unavailable.")
            return
        }
        guard let selection, let selected = selectedTarget else {
            completion(false, "Select a .NET project to debug.")
            return
        }
        let resolved = targets.first(where: {
            DiagnosticTargetIdentity.pathsMatch($0.path, targetPath)
        }) ?? selected
        guard resolved.kind == .project, resolved.isRunnable else {
            completion(false, "Select a runnable .NET project to debug.")
            return
        }
        let effectiveFramework = framework
            ?? selection.framework
            ?? resolved.frameworks.first
        pendingDebugBuild = PendingDebugBuild(
            target: resolved,
            configuration: selection.configuration,
            framework: effectiveFramework,
            completion: completion
        )
        guard let tools = workspaceTools else {
            startDebugBuildPhase()
            return
        }
        if tools.isClosed {
            pendingDebugBuild = nil
            completion(false, "Workspace tools are closed.")
            return
        }
        if !tools.hasLoadedTrust {
            let requestID = pendingDebugBuild?.id
            Task { [weak self] in
                await tools.ensureTrustLoaded()
                guard let self, !self.isClosed, self.pendingDebugBuild?.id == requestID else { return }
                self.resumeDebugBuildTrustGate()
            }
            return
        }
        resumeDebugBuildTrustGate()
    }

    public func cancelDebugLaunchBuild() {
        guard pendingDebugBuild != nil else { return }
        let operationID = debugBuildOperationID
        cancelSaveGuard()
        if let operationID { cancelOperation(id: operationID) }
    }

    private func resumeDebugBuildTrustGate() {
        guard let tools = workspaceTools else {
            startDebugBuildPhase()
            return
        }
        if tools.isTrusted {
            startDebugBuildPhase()
        } else {
            tools.requestWorkspaceTrust()
        }
    }

    private func startDebugBuildPhase() {
        guard !isClosed, debugBuildOperationID == nil, let pending = pendingDebugBuild else { return }
        let dirty = dirtyDocumentsProvider?() ?? []
        let resolution = backend.resolveUnsavedInputs(dirtyDocuments: dirty)
        lastUnsavedResolution = resolution
        if resolution.requiresConfirmation {
            saveGuardState = .confirm(
                action: .build,
                affectedFiles: resolution.affectedFiles,
                summaryMessage: resolution.summaryMessage,
                isSaving: false
            )
            return
        }
        startDebugBuildOperation(pending)
    }

    private func startDebugBuildOperation(_ pending: PendingDebugBuild) {
        guard !isClosed else {
            pendingDebugBuild = nil
            pending.completion(false, "The workspace closed before building.")
            return
        }
        lastStartError = nil
        let result = backend.startBuild(
            targetPath: pending.target.path,
            targetName: pending.target.name,
            targetKind: .project,
            configuration: pending.configuration,
            framework: pending.framework
        )
        if let operation = result.operation {
            upsertOperation(operation, select: true)
        }
        guard result.started else {
            let message = result.rejectionReason ?? lastStartError ?? "Build could not start."
            pendingDebugBuild = nil
            debugBuildOperationID = nil
            pending.completion(false, message)
            return
        }
        lastStartError = nil
        onShowOutputRequested?()
        if let operation = result.operation {
            if operation.state.isTerminal {
                finishDebugBuild(operation: operation)
            } else {
                debugBuildOperationID = operation.id
            }
        } else {
            // Backends that complete synchronously without an operation snapshot.
            pendingDebugBuild = nil
            pending.completion(true, nil)
        }
    }

    private func finishDebugBuild(operation: BuildRunOperation) {
        guard let pending = pendingDebugBuild else { return }
        guard debugBuildOperationID == operation.id || operation.state.isTerminal else { return }
        debugBuildOperationID = nil
        pendingDebugBuild = nil
        if operation.state == .succeeded {
            pending.completion(true, nil)
        } else {
            let summary = operation.summaryMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = !summary.isEmpty
                ? summary
                : (lastStartError ?? "Build \(operation.state.title.lowercased()).")
            pending.completion(false, message)
        }
    }

    // MARK: - Launching operations

    private func launch(_ action: BuildRunGuardedAction) {
        guard !isClosed, let selection, let target = selectedTarget else { return }
        switch action {
        case .restore:
            let result = backend.startRestore(
                targetPath: target.path,
                targetName: target.name,
                framework: selection.framework
            )
            handleStartResult(result, action: .restore)
        case .build:
            let framework = target.kind == .solution ? nil : selection.framework
            let result = backend.startBuild(
                targetPath: target.path,
                targetName: target.name,
                targetKind: target.kind,
                configuration: selection.configuration,
                framework: framework
            )
            handleStartResult(result, action: .build)
        case .run:
            guard target.isRunnable, activeRunOperation == nil, pendingRunPipeline == nil else { return }
            guard reloadLaunchProfiles() else { return }
            var pipeline = PendingRunPipeline(
                targetPath: target.path,
                targetName: target.name,
                configuration: selection.configuration,
                framework: selection.framework,
                profileName: selectedProfileName,
                stage: .waitingForRestore(0)
            )
            let canonicalTarget = DiagnosticTargetIdentity.canonicalPath(target.path)
            if let activeRestore = activeRestoreOperation {
                pipeline.stage = .waitingForRestore(activeRestore.id)
                pendingRunPipeline = pipeline
                selectedTranscriptOperationID = activeRestore.id
                onShowOutputRequested?()
                return
            }
            if solutionRestored || restoredTargetPaths.contains(canonicalTarget) {
                startBuildStageForPendingRun(pipeline)
                return
            }
            let restoreResult = backend.startRestore(
                targetPath: target.path,
                targetName: target.name,
                framework: selection.framework
            )
            handleStartResult(restoreResult, action: .restore)
            guard restoreResult.started else { return }
            if restoreResult.operation?.state == .succeeded {
                restoredTargetPaths.insert(canonicalTarget)
                startBuildStageForPendingRun(pipeline)
            } else if restoreResult.operation?.state.isTerminal != true {
                pipeline.stage = .waitingForRestore(restoreResult.operationID)
                pendingRunPipeline = pipeline
            }
        }
    }

    private func startBuildStageForPendingRun(_ pipeline: PendingRunPipeline) {
        guard !isClosed else { return }
        if let activeBuild = activeBuildOperation,
           DiagnosticTargetIdentity.pathsMatch(activeBuild.capturedTargetPath, pipeline.targetPath),
           activeBuild.capturedConfiguration == pipeline.configuration,
           activeBuild.capturedFramework == pipeline.framework {
            var updated = pipeline
            updated.stage = .waitingForBuild(activeBuild.id)
            pendingRunPipeline = updated
            selectedTranscriptOperationID = activeBuild.id
            onShowOutputRequested?()
            return
        }
        let buildResult = backend.startBuild(
            targetPath: pipeline.targetPath,
            targetName: pipeline.targetName,
            targetKind: .project,
            configuration: pipeline.configuration,
            framework: pipeline.framework
        )
        handleStartResult(buildResult, action: .build)
        guard buildResult.started else {
            pendingRunPipeline = nil
            return
        }
        if buildResult.operation?.state == .succeeded {
            startRunStageForPendingRun(pipeline)
        } else if buildResult.operation?.state.isTerminal != true {
            var updated = pipeline
            updated.stage = .waitingForBuild(buildResult.operationID)
            pendingRunPipeline = updated
        } else {
            pendingRunPipeline = nil
        }
    }

    private func startRunStageForPendingRun(_ pipeline: PendingRunPipeline) {
        pendingRunPipeline = nil
        guard !isClosed else { return }
        if let error = malformedProfileError {
            lastProfileError = error
            isLaunchProfilePopoverOpen = true
            return
        }
        let result = backend.startRun(
            projectPath: pipeline.targetPath,
            configuration: pipeline.configuration,
            framework: pipeline.framework,
            profileName: pipeline.profileName
        )
        handleStartResult(result, action: .run)
    }

    private func handleStartResult(
        _ result: BuildRunStartResult,
        action: BuildRunGuardedAction,
        openOutputPanel: Bool = true
    ) {
        guard !isClosed else { return }
        if let profileError = result.profileError {
            malformedProfileError = profileError
            lastProfileError = profileError
            isLaunchProfilePopoverOpen = true
            lastStartError = result.rejectionReason ?? profileError.message
            if let operation = result.operation {
                upsertOperation(operation, select: true)
            }
            return
        }
        if let operation = result.operation {
            upsertOperation(operation, select: true)
        }
        if !result.started {
            if result.rejectionReason != nil {
                lastStartError = result.rejectionReason
            }
            return
        }
        lastStartError = nil
        switch action {
        case .build:
            lastClearedBuildRowsNotice = nil
            pickerChangedDuringActiveBuild = false
        case .restore:
            pickerChangedDuringActiveBuild = false
        case .run:
            break
        }
        if openOutputPanel {
            onShowOutputRequested?()
        }
    }

    public func cancelOperation(id: UInt64) {
        guard !isClosed,
              let index = operations.firstIndex(where: { $0.id == id }),
              operations[index].state == .running,
              !operations[index].isCancelRequested else { return }
        operations[index].isCancelRequested = true
        if let pipeline = pendingRunPipeline {
            switch pipeline.stage {
            case .waitingForRestore(let opID), .waitingForBuild(let opID):
                if opID == id { pendingRunPipeline = nil }
            }
        }
        let backend = self.backend
        Task.detached(priority: .userInitiated) {
            backend.cancelOperation(id: id)
        }
    }

    public func stopActiveRun() {
        guard !isClosed, let run = activeRunOperation else { return }
        let backend = self.backend
        Task.detached(priority: .userInitiated) {
            backend.stopOperation(id: run.id)
        }
    }

    /// Re-runs a previous restore, build, or run through the same guarded flow.
    public func retryOperation(id: UInt64) {
        guard !isClosed, let operation = operations.first(where: { $0.id == id }) else {
            return
        }
        let action: BuildRunGuardedAction
        switch operation.kind {
        case .restore: action = .restore
        case .build: action = .build
        case .run: action = .run
        }
        if let target = targets.first(where: {
            $0.path == operation.capturedTargetPath
                || $0.id == operation.capturedTargetPath
                || $0.name == operation.capturedTargetName
        }) {
            let configuration = operation.capturedConfiguration
                ?? selection?.configuration
                ?? .debug
            let framework = operation.capturedFramework
            let update = backend.selectTarget(
                targets: targetsSnapshot,
                current: selection,
                targetID: target.id,
                configuration: configuration,
                framework: framework
            )
            applySelectionUpdate(update)
            if action == .run,
               let profile = operation.capturedProfileName,
               launchProfilesReport?.profiles.contains(where: { $0.name == profile }) == true {
                selectedProfileName = profile
                updateMalformedProfileError()
            }
        }
        performGuardedAction(action)
    }

    public func selectTranscript(id: UInt64) {
        selectedTranscriptOperationID = id
        if transcriptsByOperationID[id] == nil,
           let snapshot = backend.transcript(forOperationID: id) {
            transcriptsByOperationID[id] = snapshot
            retainedBytesByOperationID[id] = snapshot.lines.reduce(0) {
                $0 + $1.text.utf8.count
            }
            removedLinesByOperationID[id] = snapshot.omittedLines
            removedBytesByOperationID[id] = snapshot.omittedBytes
        }
    }

    // MARK: - Event handling

    private func handleBackendEvent(_ event: BuildRunBackendEvent) {
        guard !isClosed else { return }
        switch event {
        case let .operationChanged(operation):
            guard workspaceMatches(operation.workspacePath) else { return }
            upsertOperation(operation, select: false)
        case let .outputAppended(
            workspacePath,
            operationID,
            line,
            isTruncated,
            omittedLines,
            truncationNotice
        ):
            guard workspaceMatches(workspacePath) else { return }
            appendOutput(
                operationID: operationID,
                line: line,
                isTruncated: isTruncated,
                omittedLines: omittedLines,
                truncationNotice: truncationNotice
            )
        case let .buildProblemsUpdated(update):
            guard workspaceMatches(update.workspacePath) else { return }
            handleProblemsUpdate(update)
        }
    }

    private func upsertOperation(_ incoming: BuildRunOperation, select: Bool) {
        let didTransitionToBuildSuccess = incoming.kind == .build && incoming.state == .succeeded
        if let index = operations.firstIndex(where: { $0.id == incoming.id }) {
            let existing = operations[index]
            // A terminal outcome settles once; late or duplicate snapshots are ignored.
            if existing.state.isTerminal { return }
            var updated = incoming
            updated.isCancelRequested = existing.isCancelRequested && incoming.state == .running
            operations[index] = updated
            if incoming.state.isTerminal {
                recordCompletedOperation(operationID: incoming.id)
                settleTranscript(for: incoming)
            }
        } else {
            operations.insert(incoming, at: 0)
            if select || selectedTranscriptOperationID == nil {
                selectedTranscriptOperationID = incoming.id
            }
            if incoming.state.isTerminal {
                recordCompletedOperation(operationID: incoming.id)
                settleTranscript(for: incoming)
            }
        }
        if didTransitionToBuildSuccess {
            onBuildSucceeded?(incoming.capturedTargetPath, incoming.capturedFramework)
        }
        if activeBuildOperation == nil && activeRestoreOperation == nil {
            pickerChangedDuringActiveBuild = false
        }
        if incoming.state == .succeeded && (incoming.kind == .restore || incoming.kind == .build) {
            restoredTargetPaths.insert(DiagnosticTargetIdentity.canonicalPath(incoming.capturedTargetPath))
            if targets.contains(where: {
                $0.kind == .solution
                    && DiagnosticTargetIdentity.pathsMatch($0.path, incoming.capturedTargetPath)
            }) {
                solutionRestored = true
            }
        }
        if debugBuildOperationID == incoming.id, incoming.state.isTerminal {
            finishDebugBuild(operation: incoming)
        }
        if incoming.state.isTerminal, let pipeline = pendingRunPipeline {
            switch pipeline.stage {
            case .waitingForRestore(let waitingID) where waitingID == incoming.id:
                pendingRunPipeline = nil
                if incoming.state == .succeeded {
                    startBuildStageForPendingRun(pipeline)
                }
            case .waitingForBuild(let waitingID) where waitingID == incoming.id:
                pendingRunPipeline = nil
                if incoming.state == .succeeded {
                    startRunStageForPendingRun(pipeline)
                }
            default:
                break
            }
        }
        trimOperationsIfNeeded()
    }

    private func settleTranscript(for operation: BuildRunOperation) {
        var transcript = transcriptsByOperationID[operation.id]
            ?? BuildRunTranscript(operationID: operation.id)
        let outcome = operation.summaryMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript.finalOutcome = outcome.isEmpty ? operation.state.title : operation.summaryMessage
        transcriptsByOperationID[operation.id] = transcript
    }

    private func recordCompletedOperation(operationID: UInt64) {
        guard !completedOperationOrder.contains(operationID) else { return }
        completedOperationOrder.append(operationID)
        while completedOperationOrder.count > Self.maximumRetainedCompletedOperations {
            let evicted = completedOperationOrder.removeFirst()
            transcriptsByOperationID.removeValue(forKey: evicted)
            retainedBytesByOperationID.removeValue(forKey: evicted)
            removedLinesByOperationID.removeValue(forKey: evicted)
            removedBytesByOperationID.removeValue(forKey: evicted)
            byteCapHitOperations.remove(evicted)
            lineCapHitOperations.remove(evicted)
        }
    }

    private func trimOperationsIfNeeded() {
        let maximumRetained = 50
        guard operations.count > maximumRetained else { return }
        var terminalToRemove = operations.count - maximumRetained
        guard terminalToRemove > 0 else { return }
        operations.removeAll { operation in
            guard terminalToRemove > 0, operation.state.isTerminal else { return false }
            terminalToRemove -= 1
            return true
        }
    }

    private func appendOutput(
        operationID: UInt64,
        line: BuildRunTranscriptLine,
        isTruncated: Bool,
        omittedLines: UInt64,
        truncationNotice: String?
    ) {
        var transcript = transcriptsByOperationID[operationID]
            ?? BuildRunTranscript(operationID: operationID)
        let isDuplicate: Bool
        if let last = transcript.lines.last, line.seq <= last.seq {
            isDuplicate = true
        } else {
            isDuplicate = false
            transcript.lines.append(line)
            transcript.totalLinesSeen = max(transcript.totalLinesSeen + 1, line.seq)
            retainedBytesByOperationID[operationID, default: 0] += line.text.utf8.count
        }

        var locallyTrimmed = false
        var locallyRemovedLines: UInt64 = 0
        var locallyRemovedBytes: UInt64 = 0
        while transcript.lines.count > Self.maximumTranscriptLines {
            let removed = transcript.lines.removeFirst()
            let bytes = removed.text.utf8.count
            retainedBytesByOperationID[operationID, default: 0] =
                max(0, (retainedBytesByOperationID[operationID] ?? 0) - bytes)
            locallyRemovedLines += 1
            locallyRemovedBytes += UInt64(bytes)
            locallyTrimmed = true
            lineCapHitOperations.insert(operationID)
        }
        while (retainedBytesByOperationID[operationID] ?? 0) > Self.maximumTranscriptBytes,
              transcript.lines.count > 1 {
            let removed = transcript.lines.removeFirst()
            let bytes = removed.text.utf8.count
            retainedBytesByOperationID[operationID, default: 0] =
                max(0, (retainedBytesByOperationID[operationID] ?? 0) - bytes)
            locallyRemovedLines += 1
            locallyRemovedBytes += UInt64(bytes)
            locallyTrimmed = true
            byteCapHitOperations.insert(operationID)
        }
        if locallyTrimmed {
            removedLinesByOperationID[operationID, default: 0] += locallyRemovedLines
            removedBytesByOperationID[operationID, default: 0] += locallyRemovedBytes
        }

        transcript.omittedLines = max(
            transcript.omittedLines,
            omittedLines,
            removedLinesByOperationID[operationID] ?? 0
        )
        transcript.omittedBytes = max(
            transcript.omittedBytes,
            removedBytesByOperationID[operationID] ?? 0
        )
        let truncated = transcript.isTruncated || isTruncated || locallyTrimmed
        transcript.isTruncated = truncated
        if let truncationNotice, !truncationNotice.isEmpty {
            transcript.truncationNotice = truncationNotice
        } else if transcript.truncationNotice == nil && truncated {
            transcript.truncationNotice = Self.fallbackTruncationNotice(
                lineCapHit: lineCapHitOperations.contains(operationID),
                byteCapHit: byteCapHitOperations.contains(operationID)
            )
        }
        if isDuplicate {
            // Nothing new to append; retain merged truncation metadata.
        }
        transcriptsByOperationID[operationID] = transcript
    }

    private static func fallbackTruncationNotice(lineCapHit: Bool, byteCapHit: Bool) -> String {
        let linePhrase = "the 4,096-line cap"
        let bytePhrase = "the 2 MB cap"
        let cap: String
        switch (lineCapHit, byteCapHit) {
        case (true, true): cap = "\(linePhrase) and \(bytePhrase)"
        case (true, false): cap = linePhrase
        case (false, true): cap = bytePhrase
        case (false, false): cap = linePhrase
        }
        return "Earlier output omitted — transcript exceeded \(cap). Recent output and final outcome are kept."
    }

    private func handleProblemsUpdate(_ update: BuildRunProblemsUpdate) {
        if !update.diagnostics.isEmpty {
            lastClearedBuildRowsNotice = nil
        } else if update.isFinal && update.clearedPreviousCount > 0 {
            let noun = update.clearedPreviousCount == 1 ? "row" : "rows"
            lastClearedBuildRowsNotice = BuildRunClearedNotice(
                targetDisplay: update.targetDisplay,
                clearedCount: update.clearedPreviousCount,
                message: "Clean rebuild of \(update.targetDisplay) cleared \(update.clearedPreviousCount) obsolete Build \(noun)."
            )
        }
        onBuildProblemsUpdated?(update)
        if update.isFinal && !update.diagnostics.isEmpty {
            onShowIssuesRequested?()
        }
    }

    private func workspaceMatches(_ path: String) -> Bool {
        if workspacePath.isEmpty || path == workspacePath { return true }
        return DiagnosticTargetIdentity.canonicalPath(path)
            == DiagnosticTargetIdentity.canonicalPath(workspacePath)
    }

    // MARK: - Teardown

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        if let eventToken {
            backend.unsubscribeEvents(eventToken)
            self.eventToken = nil
        }
        pendingActionAfterTrust = nil
        pendingAutoRestoreTarget = nil
        pendingRunPipeline = nil
        debugBuildOperationID = nil
        if let pending = pendingDebugBuild {
            pendingDebugBuild = nil
            pending.completion(false, "The workspace closed before building.")
        }
        saveGuardState = nil
        isLaunchProfilePopoverOpen = false
        isTargetPickerOpen = false
    }
}
