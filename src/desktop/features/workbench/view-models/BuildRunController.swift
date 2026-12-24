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

    // MARK: - Host hooks

    @ObservationIgnored public var dirtyDocumentsProvider: (() -> [BuildRunDirtyDocument])?
    @ObservationIgnored public var saveDocumentHandler: ((String) async -> BuildRunSaveResult)?
    @ObservationIgnored public var openFileHandler: ((String) -> Void)?
    @ObservationIgnored public var onBuildProblemsUpdated: ((BuildRunProblemsUpdate) -> Void)?
    @ObservationIgnored public var onShowOutputRequested: (() -> Void)?
    @ObservationIgnored public var onShowIssuesRequested: (() -> Void)?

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

    public init(
        workspacePath: String,
        backend: any BuildRunBackend,
        workspaceTools: WorkspaceToolsController? = nil
    ) {
        self.workspacePath = workspacePath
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

    public var canRunSelectedTarget: Bool {
        selectedTarget?.isRunnable == true
            && malformedProfileError == nil
            && activeRunOperation == nil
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
    }

    public func selectLaunchProfile(_ name: String) {
        guard let report = launchProfilesReport,
              report.profiles.contains(where: { $0.name == name }) else { return }
        selectedProfileName = name
        updateMalformedProfileError()
    }

    public func toggleLaunchProfilePopover() {
        let next = !isLaunchProfilePopoverOpen
        if next { isTargetPickerOpen = false }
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

    /// Called when workspace trust changes so a queued guarded action can resume.
    public func workspaceTrustDidChange() {
        guard !isClosed else { return }
        guard let action = pendingActionAfterTrust else { return }
        guard let tools = workspaceTools, tools.isTrusted else {
            pendingActionAfterTrust = nil
            return
        }
        pendingActionAfterTrust = nil
        prepareLaunch(action)
    }

    public func cancelPendingActionAfterTrust() {
        pendingActionAfterTrust = nil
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
        saveGuardState = nil
    }

    private func saveFiles(
        _ files: [BuildRunAffectedFile],
        action: BuildRunGuardedAction,
        savedFileNames: [String]
    ) async {
        var saved = savedFileNames
        for (index, file) in files.enumerated() {
            guard !isClosed else { return }
            let result: BuildRunSaveResult
            if let handler = saveDocumentHandler {
                result = await handler(file.path)
            } else {
                result = .saved
            }
            guard !isClosed else { return }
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
        launch(action)
    }

    // MARK: - Launching operations

    private func launch(_ action: BuildRunGuardedAction) {
        guard !isClosed, let selection, let target = selectedTarget else { return }
        let result: BuildRunStartResult
        switch action {
        case .restore:
            result = backend.startRestore(
                targetPath: target.path,
                targetName: target.name,
                framework: selection.framework
            )
        case .build:
            let framework = target.kind == .solution ? nil : selection.framework
            result = backend.startBuild(
                targetPath: target.path,
                targetName: target.name,
                targetKind: target.kind,
                configuration: selection.configuration,
                framework: framework
            )
        case .run:
            guard target.isRunnable else { return }
            if let error = malformedProfileError {
                lastProfileError = error
                isLaunchProfilePopoverOpen = true
                return
            }
            result = backend.startRun(
                projectPath: target.path,
                configuration: selection.configuration,
                framework: selection.framework,
                profileName: selectedProfileName
            )
        }
        handleStartResult(result, action: action)
    }

    private func handleStartResult(_ result: BuildRunStartResult, action: BuildRunGuardedAction) {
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
        onShowOutputRequested?()
    }

    public func cancelOperation(id: UInt64) {
        guard !isClosed,
              let index = operations.firstIndex(where: { $0.id == id }),
              operations[index].state == .running,
              !operations[index].isCancelRequested else { return }
        operations[index].isCancelRequested = true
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
        if activeBuildOperation == nil && activeRestoreOperation == nil {
            pickerChangedDuringActiveBuild = false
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
        saveGuardState = nil
        isLaunchProfilePopoverOpen = false
        isTargetPickerOpen = false
    }
}
