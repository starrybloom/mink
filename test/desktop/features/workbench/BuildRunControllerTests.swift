import Foundation
@testable import MinkFeatures
import MinkShell
import Testing

// MARK: - Test backend

private final class FakeBuildRunSubscriptionToken {}

final class FakeBuildRunBackend: BuildRunBackend, @unchecked Sendable {
    struct RestoreCall: Equatable {
        let targetPath: String
        let targetName: String
        let framework: String?
    }

    struct BuildCall: Equatable {
        let targetPath: String
        let targetName: String
        let targetKind: BuildRunTargetKind
        let configuration: BuildConfiguration
        let framework: String?
    }

    struct RunCall: Equatable {
        let projectPath: String
        let configuration: BuildConfiguration
        let framework: String?
        let profileName: String?
    }

    enum StartAction {
        case restore, build, run
    }

    private let lock = NSLock()
    private var handlers: [UInt64: @Sendable (BuildRunBackendEvent) -> Void] = [:]
    private var nextTokenID: UInt64 = 1
    private var nextOperationID: UInt64 = 1
    private var queuedRestoreResults: [BuildRunStartResult] = []
    private var queuedBuildResults: [BuildRunStartResult] = []
    private var queuedRunResults: [BuildRunStartResult] = []
    private var storedOperations: [UInt64: BuildRunOperation] = [:]

    let workspacePath: String
    private(set) var targetsSnapshot: BuildRunTargetsSnapshot
    private(set) var profilesByProject: [String: BuildRunLaunchProfilesReport] = [:]
    private(set) var restoreCalls: [RestoreCall] = []
    private(set) var buildCalls: [BuildCall] = []
    private(set) var runCalls: [RunCall] = []
    private(set) var cancelledIds: [UInt64] = []
    private(set) var cancelledOnMainThread: [Bool] = []
    private(set) var stoppedIds: [UInt64] = []
    private(set) var stoppedOnMainThread: [Bool] = []
    private(set) var unsubscribedTokens: [AnyObject] = []
    private(set) var resolveUnsavedCallCount = 0

    init(
        workspacePath: String = "/work",
        targets: [BuildRunTarget],
        defaultSelection: BuildRunTargetSelection?
    ) {
        self.workspacePath = workspacePath
        targetsSnapshot = BuildRunTargetsSnapshot(
            targets: targets,
            defaultSelection: defaultSelection,
            workspacePath: workspacePath
        )
    }

    func setProfiles(_ report: BuildRunLaunchProfilesReport, for projectPath: String) {
        lock.withLock { profilesByProject[projectPath] = report }
    }

    func enqueueStartResult(_ result: BuildRunStartResult, for action: StartAction) {
        lock.withLock {
            switch action {
            case .restore: queuedRestoreResults.append(result)
            case .build: queuedBuildResults.append(result)
            case .run: queuedRunResults.append(result)
            }
        }
    }

    // MARK: BuildRunBackend

    func discoverTargets() -> BuildRunTargetsSnapshot {
        lock.withLock { targetsSnapshot }
    }

    func selectTarget(
        targets: BuildRunTargetsSnapshot,
        current: BuildRunTargetSelection?,
        targetID: String,
        configuration: BuildConfiguration,
        framework: String?
    ) -> BuildRunTargetSelectionUpdate {
        guard let target = targets.targets.first(where: { $0.id == targetID || $0.path == targetID }) else {
            return BuildRunTargetSelectionUpdate(
                selection: BuildRunTargetSelection(
                    targetID: targetID,
                    configuration: configuration,
                    framework: framework
                ),
                target: nil,
                isValid: false,
                frameworkResetNotice: nil,
                preservedConfiguration: current?.configuration == configuration
            )
        }
        let requested = framework?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFramework: String?
        let notice: String?
        switch target.kind {
        case .solution:
            effectiveFramework = nil
            notice = nil
        case .project:
            if let requested, !requested.isEmpty {
                if target.frameworks.contains(requested) {
                    effectiveFramework = requested
                    notice = nil
                } else {
                    let replacement = target.frameworks.first
                    effectiveFramework = replacement
                    if let replacement {
                        notice = "Framework reset to \(replacement) — \(target.name) does not target \(requested). Configuration remains \(configuration.title)."
                    } else {
                        notice = "Framework cleared — \(target.name) does not target \(requested). Configuration remains \(configuration.title)."
                    }
                }
            } else if let old = current?.framework?.trimmingCharacters(in: .whitespacesAndNewlines), !old.isEmpty {
                if target.frameworks.contains(old) {
                    effectiveFramework = old
                    notice = nil
                } else {
                    let replacement = target.frameworks.first
                    effectiveFramework = replacement
                    if let replacement {
                        notice = "Framework reset to \(replacement) — \(target.name) does not target \(old). Configuration remains \(configuration.title)."
                    } else {
                        notice = "Framework cleared — \(target.name) declares no target frameworks. Configuration remains \(configuration.title)."
                    }
                }
            } else {
                effectiveFramework = target.frameworks.first
                notice = nil
            }
        }
        return BuildRunTargetSelectionUpdate(
            selection: BuildRunTargetSelection(
                targetID: target.id,
                configuration: configuration,
                framework: effectiveFramework
            ),
            target: target,
            isValid: true,
            frameworkResetNotice: notice,
            preservedConfiguration: current?.configuration == configuration
        )
    }

    func inspectLaunchProfiles(projectPath: String) -> BuildRunLaunchProfilesReport {
        lock.withLock {
            profilesByProject[projectPath] ?? BuildRunLaunchProfilesReport(
                projectPath: projectPath,
                settingsFilePath: (projectPath as NSString).deletingLastPathComponent + "/Properties/launchSettings.json",
                settingsFileExists: false,
                profiles: [],
                errors: [],
                defaultProfileName: nil
            )
        }
    }

    func resolveUnsavedInputs(dirtyDocuments: [BuildRunDirtyDocument]) -> BuildRunUnsavedResolution {
        lock.withLock {
            resolveUnsavedCallCount += 1
            var affected: [BuildRunAffectedFile] = []
            var ignoredExternal = 0
            var ignoredUntitled = 0
            for document in dirtyDocuments {
                guard !document.isUntitled, let path = document.path, !path.isEmpty else {
                    ignoredUntitled += 1
                    continue
                }
                guard path.hasPrefix(workspacePath) else {
                    ignoredExternal += 1
                    continue
                }
                affected.append(BuildRunAffectedFile(
                    id: document.id,
                    path: path,
                    displayName: document.displayName,
                    relativeDetail: document.relativeDetail
                ))
            }
            let summary = affected.isEmpty
                ? ""
                : (affected.count == 1
                    ? "The tool will read the saved version of this workspace file from disk."
                    : "The tool will read the saved versions of these \(affected.count) workspace files from disk.")
            return BuildRunUnsavedResolution(
                requiresConfirmation: !affected.isEmpty,
                affectedFiles: affected,
                ignoredExternalCount: ignoredExternal,
                ignoredUntitledCount: ignoredUntitled,
                summaryMessage: summary
            )
        }
    }

    func startRestore(targetPath: String, targetName: String, framework: String?) -> BuildRunStartResult {
        lock.withLock {
            restoreCalls.append(RestoreCall(targetPath: targetPath, targetName: targetName, framework: framework))
            if !queuedRestoreResults.isEmpty {
                let result = queuedRestoreResults.removeFirst()
                if let operation = result.operation { storedOperations[operation.id] = operation }
                return result
            }
            let id = allocateOperationID()
            let operation = BuildRunOperation(
                id: id,
                workspacePath: workspacePath,
                kind: .restore,
                capturedTargetName: targetName,
                capturedTargetPath: targetPath,
                capturedFramework: framework,
                summaryMessage: "Restoring \(targetName)..."
            )
            storedOperations[id] = operation
            return BuildRunStartResult(
                started: true,
                operationID: id,
                operation: operation,
                rejectionReason: nil,
                profileError: nil
            )
        }
    }

    func startBuild(
        targetPath: String,
        targetName: String,
        targetKind: BuildRunTargetKind,
        configuration: BuildConfiguration,
        framework: String?
    ) -> BuildRunStartResult {
        lock.withLock {
            buildCalls.append(BuildCall(
                targetPath: targetPath,
                targetName: targetName,
                targetKind: targetKind,
                configuration: configuration,
                framework: framework
            ))
            if !queuedBuildResults.isEmpty {
                let result = queuedBuildResults.removeFirst()
                if let operation = result.operation { storedOperations[operation.id] = operation }
                return result
            }
            let id = allocateOperationID()
            let operation = BuildRunOperation(
                id: id,
                workspacePath: workspacePath,
                kind: .build,
                capturedTargetName: targetName,
                capturedTargetPath: targetPath,
                capturedConfiguration: configuration,
                capturedFramework: framework,
                summaryMessage: "Building \(targetName)..."
            )
            storedOperations[id] = operation
            return BuildRunStartResult(
                started: true,
                operationID: id,
                operation: operation,
                rejectionReason: nil,
                profileError: nil
            )
        }
    }

    func startRun(
        projectPath: String,
        configuration: BuildConfiguration,
        framework: String?,
        profileName: String?
    ) -> BuildRunStartResult {
        lock.withLock {
            runCalls.append(RunCall(
                projectPath: projectPath,
                configuration: configuration,
                framework: framework,
                profileName: profileName
            ))
            if !queuedRunResults.isEmpty {
                let result = queuedRunResults.removeFirst()
                if let operation = result.operation { storedOperations[operation.id] = operation }
                return result
            }
            let id = allocateOperationID()
            let name = (projectPath as NSString).lastPathComponent
                .replacingOccurrences(of: ".csproj", with: "")
            let operation = BuildRunOperation(
                id: id,
                workspacePath: workspacePath,
                kind: .run,
                capturedTargetName: name,
                capturedTargetPath: projectPath,
                capturedConfiguration: configuration,
                capturedFramework: framework,
                capturedProfileName: profileName,
                sessionTag: "S\(id)",
                summaryMessage: "Session S\(id) running."
            )
            storedOperations[id] = operation
            return BuildRunStartResult(
                started: true,
                operationID: id,
                operation: operation,
                rejectionReason: nil,
                profileError: nil
            )
        }
    }

    func cancelOperation(id: UInt64) {
        lock.withLock {
            cancelledIds.append(id)
            cancelledOnMainThread.append(Thread.isMainThread)
        }
    }

    func stopOperation(id: UInt64) {
        lock.withLock {
            stoppedIds.append(id)
            stoppedOnMainThread.append(Thread.isMainThread)
        }
    }

    func transcript(forOperationID id: UInt64) -> BuildRunTranscript? {
        lock.withLock {
            storedOperations[id].map { _ in
                BuildRunTranscript(
                    operationID: id,
                    lines: [],
                    totalLinesSeen: 0,
                    omittedLines: 0,
                    omittedBytes: 0,
                    isTruncated: false,
                    truncationNotice: nil,
                    finalOutcome: nil
                )
            }
        }
    }

    func listOperations() -> [BuildRunOperation] {
        lock.withLock { Array(storedOperations.values).sorted { $0.id > $1.id } }
    }

    func subscribeEvents(_ handler: @escaping @Sendable (BuildRunBackendEvent) -> Void) -> AnyObject {
        lock.withLock {
            let id = nextTokenID
            nextTokenID += 1
            handlers[id] = handler
            return FakeBuildRunSubscriptionToken()
        }
    }

    func unsubscribeEvents(_ token: AnyObject) {
        lock.withLock {
            unsubscribedTokens.append(token)
            // Test fakes only keep one token per controller; remove all.
            if !handlers.isEmpty {
                handlers.removeValue(forKey: handlers.keys.sorted().last!)
            }
        }
    }

    // MARK: Event emission helpers

    func emit(_ event: BuildRunBackendEvent) {
        let current = lock.withLock { Array(handlers.values) }
        for handler in current {
            handler(event)
        }
    }

    func emitOperationChanged(_ operation: BuildRunOperation) {
        lock.withLock { storedOperations[operation.id] = operation }
        emit(.operationChanged(operation))
    }

    func emitOutput(
        operationID: UInt64,
        seq: UInt64,
        stream: BuildRunOutputStream = .stdout,
        text: String,
        isTruncated: Bool = false,
        omittedLines: UInt64 = 0,
        truncationNotice: String? = nil
    ) {
        emit(.outputAppended(
            workspacePath: workspacePath,
            operationID: operationID,
            line: BuildRunTranscriptLine(seq: seq, stream: stream, text: text),
            isTruncated: isTruncated,
            omittedLines: omittedLines,
            truncationNotice: truncationNotice
        ))
    }

    private func allocateOperationID() -> UInt64 {
        let id = nextOperationID
        nextOperationID += 1
        return id
    }
}

final class FakeBuildRunToolsProvider: WorkspaceToolsProviding, @unchecked Sendable {
    let backend: FakeBuildRunBackend
    private let instance: FakeWorkspaceToolsInstance

    init(
        path: String = "/work",
        storageDir: String = "/tmp/mink-buildrun-tests",
        backend: FakeBuildRunBackend,
        trusted: Bool = true
    ) {
        self.backend = backend
        self.instance = FakeWorkspaceToolsInstance(
            path: path,
            storageDir: storageDir,
            trusted: trusted
        )
    }

    func setTrustHandler(_ handler: @escaping @Sendable () -> Void) {
        instance.setTrustHandler(handler)
    }

    func makeWorkspaceTools(path: String, storageDir: String) -> any WorkspaceToolsInstance {
        instance
    }

    func makeBuildRunBackend(for instance: any WorkspaceToolsInstance) -> (any BuildRunBackend)? {
        backend
    }
}

// MARK: - Fixtures

private let apiTargetID = "/work/Harbor.Api.csproj"
private let coreTargetID = "/work/Harbor.Core.csproj"
private let solutionTargetID = "/work/Harbor.sln"

private func sampleTargets() -> [BuildRunTarget] {
    [
        BuildRunTarget(
            id: apiTargetID,
            name: "Harbor.Api",
            path: apiTargetID,
            kind: .project,
            frameworks: ["net9.0", "net8.0"],
            isRunnable: true,
            outputType: "Exe",
            sdk: "Microsoft.NET.Sdk",
            assemblyName: "Harbor.Api",
            isTestProject: false,
            memberProjectPaths: [],
            unavailableReason: nil
        ),
        BuildRunTarget(
            id: coreTargetID,
            name: "Harbor.Core",
            path: coreTargetID,
            kind: .project,
            frameworks: ["net9.0"],
            isRunnable: false,
            outputType: "Library",
            sdk: "Microsoft.NET.Sdk",
            assemblyName: "Harbor.Core",
            isTestProject: false,
            memberProjectPaths: [],
            unavailableReason: "Library · not runnable"
        ),
        BuildRunTarget(
            id: solutionTargetID,
            name: "Harbor.sln",
            path: solutionTargetID,
            kind: .solution,
            frameworks: [],
            isRunnable: false,
            outputType: nil,
            sdk: nil,
            assemblyName: "Harbor",
            isTestProject: false,
            memberProjectPaths: [apiTargetID, coreTargetID],
            unavailableReason: "Solution · Build all"
        ),
    ]
}

private func makeSampleBackend(workspacePath: String = "/work") -> FakeBuildRunBackend {
    FakeBuildRunBackend(
        workspacePath: workspacePath,
        targets: sampleTargets(),
        defaultSelection: BuildRunTargetSelection(
            targetID: apiTargetID,
            configuration: .debug,
            framework: "net9.0"
        )
    )
}

private func sampleOperation(
    id: UInt64,
    workspacePath: String = "/work",
    kind: BuildRunOperationKind,
    state: BuildRunOperationState,
    targetName: String = "Harbor.Api",
    targetPath: String = apiTargetID,
    configuration: BuildConfiguration? = .debug,
    framework: String? = "net9.0",
    profileName: String? = nil,
    sessionTag: String? = nil,
    exitCode: Int32? = nil,
    summary: String = ""
) -> BuildRunOperation {
    BuildRunOperation(
        id: id,
        workspacePath: workspacePath,
        kind: kind,
        state: state,
        capturedTargetName: targetName,
        capturedTargetPath: targetPath,
        capturedConfiguration: configuration,
        capturedFramework: framework,
        capturedProfileName: profileName,
        sessionTag: sessionTag,
        pid: nil,
        exitCode: exitCode,
        elapsedMs: 0,
        errorCount: 0,
        warningCount: 0,
        summaryMessage: summary
    )
}

private func sampleLaunchProfile(
    name: String,
    isDefault: Bool = false,
    args: [String],
    rawArgs: String,
    argsDisplay: String,
    detail: String,
    environment: [BuildRunEnvEntry] = [],
    maskedEnvCount: Int = 0,
    validationError: BuildRunLaunchProfileError? = nil
) -> BuildRunLaunchProfile {
    BuildRunLaunchProfile(
        name: name,
        commandName: "Project",
        isDefault: isDefault,
        detail: detail,
        workingDirectory: "/work/Harbor.Api",
        workingDirectoryDisplay: "Harbor.Api",
        rawCommandLineArgs: rawArgs,
        args: args,
        argsDisplay: argsDisplay,
        applicationUrl: "http://localhost:5080",
        executablePath: nil,
        environment: environment,
        maskedEnvCount: maskedEnvCount,
        validationError: validationError
    )
}

private func sampleLaunchReport(projectPath: String = apiTargetID) -> BuildRunLaunchProfilesReport {
    let brokenError = BuildRunLaunchProfileError(
        profileName: "Broken",
        fieldPath: "profiles.Broken.environmentVariables",
        invalidValue: "\"ASPNETCORE_ENVIRONMENT\": 123",
        expected: "Expected a string value, but found a number.",
        message: "Profile ‘Broken’ was not started. Fix this field before running."
    )
    let development = sampleLaunchProfile(
        name: "Development",
        isDefault: true,
        args: ["--urls", "http://localhost:5080", "", "local dev"],
        rawArgs: #"--urls "http://localhost:5080" "" "local dev""#,
        argsDisplay: #"--urls  "http://localhost:5080"  ""  "local dev""#,
        detail: "Project · http://localhost:5080",
        environment: [
            BuildRunEnvEntry(key: "ASPNETCORE_ENVIRONMENT", displayValue: "Development", isMasked: false),
            BuildRunEnvEntry(key: "HARBOR_API_KEY", displayValue: "••••••••••••", isMasked: true),
        ],
        maskedEnvCount: 1
    )
    let staging = sampleLaunchProfile(
        name: "Staging",
        args: ["--env", "Staging"],
        rawArgs: "--env Staging",
        argsDisplay: "--env Staging",
        detail: "Project · Environment=Staging",
        environment: [
            BuildRunEnvEntry(key: "ASPNETCORE_ENVIRONMENT", displayValue: "Staging", isMasked: false),
        ]
    )
    let broken = sampleLaunchProfile(
        name: "Broken",
        args: [],
        rawArgs: "",
        argsDisplay: "",
        detail: "Project",
        validationError: brokenError
    )
    return BuildRunLaunchProfilesReport(
        projectPath: projectPath,
        settingsFilePath: "/work/Harbor.Api/Properties/launchSettings.json",
        settingsFileExists: true,
        profiles: [development, staging, broken],
        errors: [brokenError],
        defaultProfileName: "Development"
    )
}

// MARK: - Tests

@Suite("Build and Run controller (#92–#99)")
@MainActor
struct BuildRunControllerTests {

    // MARK: #92

    @Test("Target discovery selects defaults, preserves configuration, and reports framework resets")
    func targetSelectionPreservesConfigurationAndResetsFramework() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }

        await controller.loadTargets()

        #expect(backend.restoreCalls.isEmpty)
        #expect(controller.targets.map(\.name) == ["Harbor.Api", "Harbor.Core", "Harbor.sln"])
        #expect(controller.selectedTarget?.id == apiTargetID)
        #expect(controller.selection == BuildRunTargetSelection(
            targetID: apiTargetID,
            configuration: .debug,
            framework: "net9.0"
        ))
        #expect(controller.canRunSelectedTarget)
        #expect(controller.runUnavailableReason == nil)
        #expect(controller.toolbarStatus == .ready)

        controller.selectConfiguration(.release)
        #expect(controller.selection?.configuration == .release)
        #expect(controller.selection?.targetID == apiTargetID)

        controller.selectFramework("net8.0")
        #expect(controller.selection?.framework == "net8.0")
        #expect(controller.selection?.configuration == .release)

        controller.selectTarget(id: coreTargetID)
        #expect(controller.selection?.configuration == .release)
        #expect(controller.selection?.framework == "net9.0")
        #expect(controller.frameworkResetNotice == "Framework reset to net9.0 — Harbor.Core does not target net8.0. Configuration remains Release.")
        #expect(controller.selectedTarget?.isRunnable == false)
        #expect(!controller.canRunSelectedTarget)
        #expect(controller.runUnavailableReason == "Library · not runnable")
        #expect(controller.toolbarStatus == .library)

        controller.dismissFrameworkResetNotice()
        #expect(controller.frameworkResetNotice == nil)

        controller.selectTarget(id: solutionTargetID)
        #expect(controller.selection?.framework == nil)
        #expect(controller.canRunSelectedTarget == false)
        #expect(controller.runUnavailableReason == "Solution · select a runnable project")
        #expect(controller.frameworkResetNotice == nil)
    }

    // MARK: #93

    @Test("Simultaneous build and run keep separate transcripts, truncation notices, and final outcomes")
    func simultaneousOperationsKeepSeparateTranscripts() async throws {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        controller.requestRun()
        try await completeControllerRunPrerequisites(in: controller, backend: backend)
        controller.requestBuild()

        let buildID = try #require(controller.activeBuildOperation?.id)
        let runID = try #require(controller.activeRunOperation?.id)
        controller.selectTranscript(id: runID)
        #expect(controller.selectedTranscriptOperationID == runID)

        let notice = "Earlier output omitted — transcript exceeded the 4,096-line cap. Recent output and final outcome are kept."
        backend.emitOutput(operationID: buildID, seq: 1, text: "build line one")
        backend.emitOutput(operationID: runID, seq: 1, text: "run line one")
        backend.emitOutput(
            operationID: buildID,
            seq: 2,
            text: "build line two",
            isTruncated: true,
            omittedLines: 4096,
            truncationNotice: notice
        )

        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.transcriptsByOperationID[buildID]?.lines.count == 2
                && controller.transcriptsByOperationID[runID]?.lines.count == 1
        })

        controller.selectTranscript(id: buildID)
        #expect(controller.selectedTranscript?.lines.map(\.text) == ["build line one", "build line two"])
        #expect(controller.selectedTranscript?.lines.contains(where: { $0.text == "run line one" }) == false)
        #expect(controller.selectedTranscript?.isTruncated == true)
        #expect(controller.selectedTranscript?.omittedLines == 4096)
        #expect(controller.selectedTranscript?.truncationNotice == notice)

        backend.emitOperationChanged(sampleOperation(
            id: buildID,
            kind: .build,
            state: .failed,
            summary: "Build failed."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.selectedTranscript?.finalOutcome == "Build failed."
        })
        #expect(controller.selectedTranscript?.truncationNotice == notice)

        controller.selectTranscript(id: runID)
        #expect(controller.selectedTranscript?.lines.map(\.text) == ["run line one"])
        #expect(controller.selectedTranscript?.finalOutcome == nil)

        controller.selectTranscript(id: buildID)
        #expect(controller.selectedTranscript?.finalOutcome == "Build failed.")
        #expect(controller.selectedTranscript?.truncationNotice == notice)
    }

    // MARK: #94

    @Test("A clean workspace launches without a save prompt")
    func cleanWorkspaceLaunchesWithoutPrompt() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        controller.requestBuild()

        #expect(controller.saveGuardState == nil)
        #expect(backend.buildCalls.count == 1)
        #expect(controller.activeBuildOperation != nil)
    }

    @Test("Dirty untitled and external documents are ignored by the save guard")
    func dirtyUntitledAndExternalDocumentsAreIgnored() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "untitled.1",
                    path: nil,
                    displayName: "Untitled.cs",
                    relativeDetail: "unsaved changes",
                    isUntitled: true
                ),
                BuildRunDirtyDocument(
                    id: "external",
                    path: "/other/External.cs",
                    displayName: "External.cs",
                    relativeDetail: "unsaved changes",
                    isUntitled: false
                ),
                BuildRunDirtyDocument(
                    id: "workspace",
                    path: "/work/Harbor.Api/Order.cs",
                    displayName: "Order.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
            ]
        }

        controller.requestBuild()

        let guardState = try! #require(controller.saveGuardState)
        guard case let .confirm(action, affectedFiles, summary, isSaving) = guardState else {
            Issue.record("Expected confirm state, got \(guardState)")
            return
        }
        #expect(action == .build)
        #expect(affectedFiles.map(\.displayName) == ["Order.cs"])
        #expect(summary == "The tool will read the saved version of this workspace file from disk.")
        #expect(isSaving == false)
        #expect(controller.lastUnsavedResolution?.ignoredUntitledCount == 1)
        #expect(controller.lastUnsavedResolution?.ignoredExternalCount == 1)
        #expect(backend.buildCalls.isEmpty)

        controller.cancelSaveGuard()
        #expect(controller.saveGuardState == nil)
        #expect(backend.buildCalls.isEmpty)
    }

    @Test("Save Affected saves workspace files before launching")
    func saveAffectedSavesBeforeLaunch() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "one",
                    path: "/work/Harbor.Api/Order.cs",
                    displayName: "Order.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
                BuildRunDirtyDocument(
                    id: "two",
                    path: "/work/Harbor.Api/OrderService.cs",
                    displayName: "OrderService.cs",
                    relativeDetail: "Harbor.Api/Services · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }

        controller.requestBuild()
        #expect(backend.buildCalls.isEmpty)
        #expect(controller.saveGuardState != nil)

        await controller.confirmSaveAffectedAndContinue()

        #expect(savedPaths == ["/work/Harbor.Api/Order.cs", "/work/Harbor.Api/OrderService.cs"])
        #expect(controller.saveGuardState == nil)
        #expect(backend.buildCalls.count == 1)
        #expect(controller.activeBuildOperation != nil)
    }

    @Test("A failed save transitions to saveFailed, prevents launch, and Retry Save launches once fixed")
    func failedSavePreventsLaunchAndRetrySucceeds() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()
        controller.dirtyDocumentsProvider = {
            [
                BuildRunDirtyDocument(
                    id: "one",
                    path: "/work/Harbor.Api/Order.cs",
                    displayName: "Order.cs",
                    relativeDetail: "Harbor.Api · unsaved changes",
                    isUntitled: false
                ),
                BuildRunDirtyDocument(
                    id: "two",
                    path: "/work/Harbor.Api/OrderService.cs",
                    displayName: "OrderService.cs",
                    relativeDetail: "Harbor.Api/Services · unsaved changes",
                    isUntitled: false
                ),
            ]
        }
        var failing = true
        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            if failing && path.hasSuffix("OrderService.cs") {
                return .failed(reason: "Write failed · Permission denied (read-only file)")
            }
            return .saved
        }

        controller.requestBuild()
        await controller.confirmSaveAffectedAndContinue()

        let failedState = try! #require(controller.saveGuardState)
        guard case let .saveFailed(action, failedFile, cause, savedFileNames, remainingFiles, isRetrying) = failedState else {
            Issue.record("Expected saveFailed state, got \(failedState)")
            return
        }
        #expect(action == .build)
        #expect(failedFile.displayName == "OrderService.cs")
        #expect(cause == "Write failed · Permission denied (read-only file)")
        #expect(savedFileNames == ["Order.cs"])
        #expect(remainingFiles.map(\.displayName) == ["OrderService.cs"])
        #expect(isRetrying == false)
        #expect(backend.buildCalls.isEmpty)
        #expect(savedPaths == ["/work/Harbor.Api/Order.cs", "/work/Harbor.Api/OrderService.cs"])

        failing = false
        await controller.retryFailedSaves()

        #expect(controller.saveGuardState == nil)
        #expect(backend.buildCalls.count == 1)
        #expect(savedPaths == [
            "/work/Harbor.Api/Order.cs",
            "/work/Harbor.Api/OrderService.cs",
            "/work/Harbor.Api/OrderService.cs",
        ])
    }

    // MARK: #95

    @Test("Loading targets never restores; explicit restore never builds and failures or cancellations stay isolated")
    func explicitRestoreLifecycle() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }

        await controller.loadTargets()
        #expect(backend.restoreCalls.isEmpty)
        #expect(backend.buildCalls.isEmpty)

        controller.requestRestore()
        #expect(backend.restoreCalls.count == 1)
        #expect(backend.restoreCalls[0] == FakeBuildRunBackend.RestoreCall(
            targetPath: apiTargetID,
            targetName: "Harbor.Api",
            framework: "net9.0"
        ))
        #expect(backend.buildCalls.isEmpty)
        #expect(controller.activeRestoreOperation?.kind == .restore)
        #expect(controller.toolbarStatus == .restoring)

        let restoreID = try! #require(controller.activeRestoreOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: restoreID,
            kind: .restore,
            state: .failed,
            configuration: nil,
            summary: "Restore failed."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeRestoreOperation == nil
        })
        #expect(controller.toolbarStatus == .restoreFailed)
        #expect(backend.buildCalls.isEmpty)

        controller.requestRestore()
        let secondID = try! #require(controller.activeRestoreOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: secondID,
            kind: .restore,
            state: .cancelled,
            configuration: nil,
            summary: "Restore cancelled."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeRestoreOperation == nil
        })
        #expect(controller.toolbarStatus == .restoreCancelled)
        #expect(backend.buildCalls.isEmpty)

        controller.retryOperation(id: restoreID)
        #expect(backend.restoreCalls.count == 3)
        #expect(backend.buildCalls.isEmpty)
    }

    // MARK: #96

    @Test("Project builds capture target, configuration, and framework while solution builds omit framework")
    func buildCapturesSelectionAndSolutionOmitsFramework() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        controller.selectConfiguration(.release)
        controller.selectFramework("net8.0")
        controller.requestBuild()

        #expect(backend.buildCalls.count == 1)
        #expect(backend.buildCalls[0] == FakeBuildRunBackend.BuildCall(
            targetPath: apiTargetID,
            targetName: "Harbor.Api",
            targetKind: .project,
            configuration: .release,
            framework: "net8.0"
        ))
        let operation = try! #require(controller.activeBuildOperation)
        #expect(operation.capturedTargetName == "Harbor.Api")
        #expect(operation.capturedConfiguration == .release)
        #expect(operation.capturedFramework == "net8.0")

        backend.emitOperationChanged(sampleOperation(
            id: operation.id,
            kind: .build,
            state: .succeeded,
            configuration: .release,
            framework: "net8.0",
            summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeBuildOperation == nil
        })

        controller.selectTarget(id: solutionTargetID)
        controller.requestBuild()
        #expect(backend.buildCalls.count == 2)
        #expect(backend.buildCalls[1] == FakeBuildRunBackend.BuildCall(
            targetPath: solutionTargetID,
            targetName: "Harbor.sln",
            targetKind: .solution,
            configuration: .release,
            framework: nil
        ))
        let solutionOperation = try! #require(controller.activeBuildOperation)
        #expect(solutionOperation.capturedTargetName == "Harbor.sln")
        #expect(solutionOperation.capturedConfiguration == .release)
        #expect(solutionOperation.capturedFramework == nil)
    }

    @Test("Changing the picker mid-build updates only the next selection and flags pickerChangedDuringActiveBuild")
    func pickerChangesMidBuildStayIsolated() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        controller.selectConfiguration(.release)
        controller.selectFramework("net8.0")
        controller.requestBuild()
        let buildID = try! #require(controller.activeBuildOperation?.id)

        controller.selectConfiguration(.debug)
        controller.selectFramework("net9.0")
        controller.selectTarget(id: coreTargetID)

        #expect(controller.pickerChangedDuringActiveBuild == true)
        #expect(controller.selection == BuildRunTargetSelection(
            targetID: coreTargetID,
            configuration: .debug,
            framework: "net9.0"
        ))
        let running = try! #require(controller.operations.first(where: { $0.id == buildID }))
        #expect(running.capturedTargetName == "Harbor.Api")
        #expect(running.capturedTargetPath == apiTargetID)
        #expect(running.capturedConfiguration == .release)
        #expect(running.capturedFramework == "net8.0")
        #expect(running.state == .running)
        #expect(controller.toolbarStatus == .building)

        backend.emitOperationChanged(sampleOperation(
            id: buildID,
            kind: .build,
            state: .succeeded,
            configuration: .release,
            framework: "net8.0",
            summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeBuildOperation == nil
        })
        #expect(controller.pickerChangedDuringActiveBuild == false)
    }

    @Test("Build failure and cancellation produce distinct toolbar outcomes")
    func buildOutcomesDistinguishFailureAndCancellation() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        controller.requestBuild()
        let firstID = try! #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(sampleOperation(id: firstID, kind: .build, state: .failed, summary: "Build failed."))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeBuildOperation == nil
        })
        #expect(controller.toolbarStatus == .buildFailed)

        controller.requestBuild()
        let secondID = try! #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(sampleOperation(id: secondID, kind: .build, state: .cancelled, summary: "Build cancelled."))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeBuildOperation == nil
        })
        #expect(controller.toolbarStatus == .buildCancelled)
    }

    // MARK: #97

    @Test("Diagnostic framework identity and replacement keep other frameworks, targets, and Roslyn intact")
    func diagnosticFrameworkScopedReplacement() {
        let model = WorkbenchViewModel()
        let apiNet8 = WorkbenchDiagnostic(
            id: "api-net8",
            code: "CS8602",
            message: "Same message",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: apiTargetID,
            framework: "net8.0"
        )
        let apiNet9 = WorkbenchDiagnostic(
            id: "api-net9-old",
            code: "CS8602",
            message: "Same message",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: apiTargetID,
            framework: "net9.0"
        )
        let defaultNet8 = WorkbenchDiagnostic(
            code: "CS8602",
            message: "Same message",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: apiTargetID,
            framework: "net8.0"
        )
        let defaultNet9 = WorkbenchDiagnostic(
            code: "CS8602",
            message: "Same message",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: apiTargetID,
            framework: "net9.0"
        )
        #expect(defaultNet8.id != defaultNet9.id)
        #expect(!defaultNet8.representsSameFinding(as: defaultNet9))
        #expect(apiNet9.targetDisplayLabel == "Harbor.Api · net9.0")
        #expect(WorkbenchDiagnostic(
            code: "CS1",
            message: "M",
            fileName: "Order.cs",
            line: 1,
            target: apiTargetID
        ).targetDisplayLabel == "Harbor.Api")
        #expect(WorkbenchDiagnostic(
            code: "CS1",
            message: "M",
            fileName: "Order.cs",
            line: 1,
            framework: "net9.0"
        ).targetDisplayLabel == "net9.0")
        #expect(WorkbenchDiagnostic(
            code: "CS1",
            message: "M",
            fileName: "Order.cs",
            line: 1
        ).targetDisplayLabel == nil)

        let otherTarget = WorkbenchDiagnostic(
            id: "core-net9",
            code: "CS8602",
            message: "Same message",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: coreTargetID,
            framework: "net9.0"
        )
        let roslyn = WorkbenchDiagnostic(
            id: "roslyn",
            code: "CS8602",
            message: "Same message",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Roslyn",
            path: "/work/Order.cs",
            framework: "net9.0"
        )
        model.issues = [apiNet8, apiNet9, otherTarget, roslyn]
        let replacement = WorkbenchDiagnostic(
            id: "api-net9-new",
            code: "CS0168",
            message: "New finding",
            fileName: "Order.cs",
            line: 8,
            severity: .error,
            source: "Build",
            path: "/work/Order.cs",
            target: apiTargetID,
            framework: "net9.0"
        )
        model.replaceDiagnosticReport(
            source: "Build",
            target: apiTargetID,
            framework: "net9.0",
            with: [replacement]
        )
        #expect(model.issues.map(\.id) == [apiNet8.id, otherTarget.id, roslyn.id, replacement.id])
    }

    @Test("Build problems map into issues and clean rebuilds clear only that target and framework bucket")
    func buildProblemsIntegrationWithWorkbench() async throws {
        let root = "/work"
        let storage = "/tmp/mink-buildrun-tests"
        let backend = makeSampleBackend(workspacePath: root)
        let provider = FakeBuildRunToolsProvider(path: root, storageDir: storage, backend: backend)
        let model = WorkbenchViewModel()
        model.configureWorkspaceTools(
            path: root,
            selectedPath: root,
            storageDir: storage,
            provider: provider,
            workspaceName: "Harbor"
        )
        defer { model.closeWorkspaceTools() }
        let buildRun = try #require(model.buildRun)
        await model.waitForBuildRunTargets()
        #expect(buildRun.targets.count == 3)

        let roslyn = WorkbenchDiagnostic(
            id: "roslyn-live",
            code: "CS8602",
            message: "Roslyn warning",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Roslyn",
            path: "/work/Order.cs"
        )
        let appNet8 = WorkbenchDiagnostic(
            id: "app-net8",
            code: "CS0168",
            message: "Net8 warning",
            fileName: "Order.cs",
            line: 4,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: apiTargetID,
            framework: "net8.0"
        )
        let appNet9Old = WorkbenchDiagnostic(
            id: "app-net9-old",
            code: "CS8602",
            message: "Old net9 warning",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: apiTargetID,
            framework: "net9.0"
        )
        let coreNet9 = WorkbenchDiagnostic(
            id: "core-net9",
            code: "CS8602",
            message: "Core warning",
            fileName: "Order.cs",
            line: 2,
            severity: .warning,
            source: "Build",
            path: "/work/Order.cs",
            target: coreTargetID,
            framework: "net9.0"
        )
        model.issues = [roslyn, appNet8, appNet9Old, coreNet9]

        let diagnostic = BuildRunDiagnosticItem(
            id: "diag-new",
            severity: .error,
            code: "CS0029",
            message: "Cannot implicitly convert type 'bool' to 'int'",
            filePath: "/work/Order.cs",
            fileName: "Order.cs",
            line: 10,
            column: 9,
            endLine: 10,
            endColumn: 11,
            projectName: "Harbor.Api",
            projectPath: apiTargetID,
            framework: "net9.0",
            targetDisplay: "Harbor.Api · net9.0"
        )
        backend.emit(.buildProblemsUpdated(BuildRunProblemsUpdate(
            workspacePath: root,
            operationID: 1,
            targetPath: apiTargetID,
            targetDisplay: "Harbor.Api · net9.0",
            framework: "net9.0",
            isFinal: true,
            clearedPreviousCount: 1,
            diagnostics: [diagnostic]
        )))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.issues.contains { $0.id == "diag-new" }
        })
        #expect(model.issues.map(\.id) == [roslyn.id, appNet8.id, coreNet9.id, "diag-new"])
        let added = try #require(model.issues.first { $0.id == "diag-new" })
        #expect(added.source == "Build")
        #expect(added.target == apiTargetID)
        #expect(added.framework == "net9.0")
        #expect(added.targetDisplayLabel == "Harbor.Api · net9.0")
        #expect(added.severity == .error)
        #expect(model.lastClearedBuildRowsNotice == nil)

        backend.emit(.buildProblemsUpdated(BuildRunProblemsUpdate(
            workspacePath: root,
            operationID: 2,
            targetPath: apiTargetID,
            targetDisplay: "Harbor.Api · net9.0",
            framework: "net9.0",
            isFinal: true,
            clearedPreviousCount: 2,
            diagnostics: []
        )))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.lastClearedBuildRowsNotice != nil && !model.issues.contains { $0.id == "diag-new" }
        })
        #expect(model.issues.map(\.id) == [roslyn.id, appNet8.id, coreNet9.id])
        #expect(model.lastClearedBuildRowsNotice?.targetDisplay == "Harbor.Api · net9.0")
        #expect(model.lastClearedBuildRowsNotice?.clearedCount == 2)
        #expect(model.lastClearedBuildRowsNotice?.message == "Clean rebuild of Harbor.Api · net9.0 cleared 2 obsolete Build rows.")

        backend.emit(.buildProblemsUpdated(BuildRunProblemsUpdate(
            workspacePath: root,
            operationID: 3,
            targetPath: apiTargetID,
            targetDisplay: "Harbor.Api · net9.0",
            framework: "net9.0",
            isFinal: true,
            clearedPreviousCount: 0,
            diagnostics: [diagnostic]
        )))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.issues.contains { $0.id == "diag-new" } && model.lastClearedBuildRowsNotice == nil
        })

        backend.emit(.buildProblemsUpdated(BuildRunProblemsUpdate(
            workspacePath: root,
            operationID: 4,
            targetPath: apiTargetID,
            targetDisplay: "Harbor.Api · net9.0",
            framework: "net9.0",
            isFinal: true,
            clearedPreviousCount: 1,
            diagnostics: []
        )))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            model.lastClearedBuildRowsNotice?.clearedCount == 1
        })
        #expect(model.lastClearedBuildRowsNotice?.message == "Clean rebuild of Harbor.Api · net9.0 cleared 1 obsolete Build row.")
    }

    // MARK: #98

    @Test("Launch profiles preserve distinct settings, mask secrets, and block malformed profiles")
    func launchProfilesKeepDistinctSettingsAndBlockMalformed() async {
        let backend = makeSampleBackend()
        let report = sampleLaunchReport()
        backend.setProfiles(report, for: apiTargetID)
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        #expect(controller.selectedProfileName == "Development")
        #expect(controller.launchProfilesReport?.profiles.map(\.name) == ["Development", "Staging", "Broken"])
        #expect(controller.canRunSelectedTarget)
        #expect(controller.runUnavailableReason == nil)

        let development = try! #require(controller.selectedProfile)
        #expect(development.args == ["--urls", "http://localhost:5080", "", "local dev"])
        #expect(development.argsDisplay == #"--urls  "http://localhost:5080"  ""  "local dev""#)
        #expect(development.environment.first(where: { $0.key == "HARBOR_API_KEY" })?.isMasked == true)
        #expect(development.environment.first(where: { $0.key == "HARBOR_API_KEY" })?.displayValue == "••••••••••••")
        #expect(development.maskedEnvCount == 1)

        controller.selectLaunchProfile("Staging")
        let staging = try! #require(controller.selectedProfile)
        #expect(staging.name == "Staging")
        #expect(staging.args == ["--env", "Staging"])
        #expect(staging.rawCommandLineArgs != development.rawCommandLineArgs)
        #expect(staging.detail != development.detail)
        #expect(controller.malformedProfileError == nil)

        controller.selectLaunchProfile("Development")
        #expect(controller.selectedProfile?.args == development.args)

        controller.selectLaunchProfile("Broken")
        #expect(controller.malformedProfileError?.profileName == "Broken")
        #expect(controller.malformedProfileError?.fieldPath == "profiles.Broken.environmentVariables")
        #expect(!controller.canRunSelectedTarget)
        #expect(controller.runUnavailableReason == "Launch profile is invalid")

        controller.requestRun()
        #expect(controller.isLaunchProfilePopoverOpen)
        #expect(controller.saveGuardState == nil)
        #expect(backend.runCalls.isEmpty)

        controller.selectLaunchProfile("Development")
        #expect(controller.malformedProfileError == nil)
        #expect(controller.canRunSelectedTarget)

        var opened: [String] = []
        controller.openFileHandler = { opened.append($0) }
        controller.openLaunchSettings()
        #expect(opened == [report.settingsFilePath])
    }

    @Test("A root launchSettings error blocks Run when no valid profile exists")
    func rootLaunchProfileErrorBlocksRun() async {
        let backend = makeSampleBackend()
        let rootError = BuildRunLaunchProfileError(
            profileName: nil,
            fieldPath: "launchSettings.json",
            invalidValue: "{",
            expected: "Expected valid JSON.",
            message: "Launch profiles could not be loaded. Fix launchSettings.json before running."
        )
        backend.setProfiles(BuildRunLaunchProfilesReport(
            projectPath: apiTargetID,
            settingsFilePath: "/work/Harbor.Api/Properties/launchSettings.json",
            settingsFileExists: true,
            profiles: [],
            errors: [rootError],
            defaultProfileName: nil
        ), for: apiTargetID)
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        #expect(controller.malformedProfileError == rootError)
        #expect(!controller.canRunSelectedTarget)
        #expect(controller.runUnavailableReason == "Launch profile is invalid")

        controller.requestRun()
        #expect(controller.isLaunchProfilePopoverOpen)
        #expect(backend.runCalls.isEmpty)
    }

    // MARK: #99

    @Test("Run, stop, launch-failure retry, and single settlement work over the bridge")
    func runStopRetryAndSingleSettlement() async {
        let backend = makeSampleBackend()
        let report = sampleLaunchReport()
        backend.setProfiles(report, for: apiTargetID)
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        let failedOperation = BuildRunOperation(
            id: 7,
            workspacePath: "/work",
            kind: .run,
            state: .launchFailed,
            capturedTargetName: "Harbor.Api",
            capturedTargetPath: apiTargetID,
            capturedConfiguration: .debug,
            capturedFramework: "net9.0",
            capturedProfileName: "Development",
            sessionTag: "S7",
            pid: nil,
            exitCode: nil,
            elapsedMs: 12,
            errorCount: 0,
            warningCount: 0,
            summaryMessage: "Launch failed"
        )
        backend.enqueueStartResult(
            BuildRunStartResult(
                started: false,
                operationID: 7,
                operation: failedOperation,
                rejectionReason: "Failed to launch 'Harbor.Api'.",
                profileError: nil
            ),
            for: .run
        )

        controller.requestRun()
        try! await completeControllerRunPrerequisites(in: controller, backend: backend)
        #expect(backend.runCalls.count == 1)
        #expect(backend.runCalls[0].profileName == "Development")
        #expect(controller.operations.contains { $0.id == 7 && $0.state == .launchFailed })
        #expect(controller.toolbarStatus == .launchFailed)
        #expect(controller.activeRunOperation == nil)
        #expect(controller.canRunSelectedTarget)
        #expect(controller.transcriptsByOperationID[7]?.finalOutcome == "Launch failed")

        controller.requestRun()
        try! await completeControllerRunPrerequisites(in: controller, backend: backend)
        #expect(backend.runCalls.count == 2)
        let active = try! #require(controller.activeRunOperation)
        #expect(active.state == .running)
        #expect(controller.toolbarStatus == .running)
        #expect(!controller.canRunSelectedTarget)

        controller.stopActiveRun()
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            backend.stoppedIds == [active.id]
        })
        #expect(backend.stoppedOnMainThread.allSatisfy { !$0 })

        let stopped = sampleOperation(
            id: active.id,
            kind: .run,
            state: .stopped,
            profileName: "Development",
            sessionTag: "S1",
            summary: "Session S1 stopped by user."
        )
        backend.emitOperationChanged(stopped)
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            controller.activeRunOperation == nil
        })
        #expect(controller.toolbarStatus == .runEnded)
        #expect(controller.canRunSelectedTarget)
        #expect(controller.transcriptsByOperationID[active.id]?.finalOutcome == "Session S1 stopped by user.")

        // A duplicate terminal event is ignored: single settlement.
        backend.emitOperationChanged(sampleOperation(
            id: active.id,
            kind: .run,
            state: .exited,
            profileName: "Development",
            sessionTag: "S1",
            exitCode: 99,
            summary: "Duplicate settlement"
        ))
        try? await Task.sleep(for: .milliseconds(80))
        #expect(controller.operations.first(where: { $0.id == active.id })?.state == .stopped)
        #expect(controller.transcriptsByOperationID[active.id]?.finalOutcome == "Session S1 stopped by user.")

        controller.close()
        #expect(backend.unsubscribedTokens.count == 1)
        let countBefore = controller.operations.count
        backend.emitOperationChanged(sampleOperation(
            id: 99,
            kind: .build,
            state: .running,
            summary: "Late event"
        ))
        try? await Task.sleep(for: .milliseconds(80))
        #expect(controller.operations.count == countBefore)
    }

    @Test("Cancel marks the operation optimistically and invokes the backend off the main thread")
    func cancelOperationIsOptimisticAndOffMain() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        controller.requestBuild()
        let buildID = try! #require(controller.activeBuildOperation?.id)
        controller.cancelOperation(id: buildID)
        #expect(controller.operations.first(where: { $0.id == buildID })?.isCancelRequested == true)
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            backend.cancelledIds == [buildID]
        })
        #expect(backend.cancelledOnMainThread.allSatisfy { !$0 })
    }

    // MARK: Shell command availability

    @Test("Shell command availability reflects build-run state")
    func shellCommandAvailabilityTracksBuildRun() async throws {
        let root = "/work"
        let storage = "/tmp/mink-buildrun-tests"
        let backend = makeSampleBackend(workspacePath: root)
        backend.setProfiles(sampleLaunchReport(), for: apiTargetID)
        let provider = FakeBuildRunToolsProvider(path: root, storageDir: storage, backend: backend)
        let model = WorkbenchViewModel()
        #expect(ShellCommandAvailability.make(surface: .workbench, workbench: model).canRestore == false)

        model.configureWorkspaceTools(
            path: root,
            selectedPath: root,
            storageDir: storage,
            provider: provider,
            workspaceName: "Harbor"
        )
        defer { model.closeWorkspaceTools() }
        let buildRun = try #require(model.buildRun)
        _ = await model.workspaceTools?.ensureTrustLoaded()
        await model.waitForBuildRunTargets()
        #expect(buildRun.targets.count == 3)

        var availability = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(availability.canRestore)
        #expect(availability.canBuild)
        #expect(availability.canRun)
        #expect(!availability.canStop)

        buildRun.selectTarget(id: coreTargetID)
        availability = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(availability.canRestore)
        #expect(availability.canBuild)
        #expect(!availability.canRun)
        #expect(!availability.canStop)

        buildRun.selectTarget(id: apiTargetID)
        buildRun.selectConfiguration(.debug)
        model.triggerBuild()
        availability = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(availability.canStop)
        let buildID = try #require(buildRun.activeBuildOperation?.id)
        model.stop()
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            backend.cancelledIds == [buildID]
        })
        backend.emitOperationChanged(sampleOperation(
            id: buildID,
            kind: .build,
            state: .cancelled,
            summary: "Build cancelled."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            buildRun.activeBuildOperation == nil
        })
        availability = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(!availability.canStop)

        model.triggerRestore()
        #expect(buildRun.activeRestoreOperation != nil)
        availability = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(availability.canStop)
        let restoreID = try #require(buildRun.activeRestoreOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: restoreID,
            kind: .restore,
            state: .cancelled,
            configuration: nil,
            summary: "Restore cancelled."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(10)) {
            buildRun.activeRestoreOperation == nil
        })

        buildRun.selectLaunchProfile("Broken")
        availability = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(!availability.canRun)

        buildRun.selectLaunchProfile("Development")
        model.run()
        try await completeControllerRunPrerequisites(in: buildRun, backend: backend)
        #expect(buildRun.activeRunOperation != nil)
        availability = ShellCommandAvailability.make(surface: .workbench, workbench: model)
        #expect(availability.canStop)
        #expect(!availability.canRun)
    }

    @Test("Target picker and launch profile popovers are mutually exclusive and close on navigation or library switch")
    func popoversAreMutuallyExclusiveAndDismiss() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        var openedPath: String?
        controller.openFileHandler = { openedPath = $0 }

        controller.toggleTargetPicker()
        #expect(controller.isTargetPickerOpen)
        #expect(!controller.isLaunchProfilePopoverOpen)

        controller.toggleLaunchProfilePopover()
        #expect(controller.isLaunchProfilePopoverOpen)
        #expect(!controller.isTargetPickerOpen)

        controller.openLaunchSettings()
        #expect(!controller.isLaunchProfilePopoverOpen)
        #expect(openedPath != nil)

        controller.toggleLaunchProfilePopover()
        #expect(controller.isLaunchProfilePopoverOpen)
        controller.selectTarget(id: coreTargetID)
        #expect(!controller.isLaunchProfilePopoverOpen)
    }

    // MARK: Auto-restore & Run pipeline (#95, #96, #99)

    @Test("Auto-restore runs once for trusted solutions and waits for trust when untrusted")
    func autoRestoreOnOpenRespectsTrustAndRunsOnce() async throws {
        // Trusted workspace auto-restores solution immediately on loadTargets.
        let trustedBackend = makeSampleBackend()
        let trustedProvider = FakeBuildRunToolsProvider(backend: trustedBackend, trusted: true)
        let trustedTools = WorkspaceToolsController(
            workspacePath: "/work",
            selectedPath: solutionTargetID,
            workspaceName: "Harbor",
            storageDirectory: "/tmp/mink-buildrun-autorestore-trusted",
            provider: trustedProvider,
            probesAutomatically: false
        )
        defer { trustedTools.close() }
        let trustedController = BuildRunController(
            workspacePath: "/work",
            backend: trustedBackend,
            workspaceTools: trustedTools,
            autoRestoreOnOpen: true
        )
        defer { trustedController.close() }

        await trustedController.loadTargets()
        #expect(trustedBackend.restoreCalls.count == 1)
        #expect(trustedBackend.restoreCalls[0].targetPath == solutionTargetID)
        #expect(trustedBackend.restoreCalls[0].framework == nil)
        #expect(trustedBackend.buildCalls.isEmpty)

        // Calling workspaceTrustDidChange again never restores twice.
        trustedController.workspaceTrustDidChange()
        #expect(trustedBackend.restoreCalls.count == 1)

        // Untrusted workspace does not restore or auto-pop trust prompt; waits until granted.
        let untrustedBackend = makeSampleBackend()
        let untrustedProvider = FakeBuildRunToolsProvider(backend: untrustedBackend, trusted: false)
        let untrustedTools = WorkspaceToolsController(
            workspacePath: "/work",
            selectedPath: solutionTargetID,
            workspaceName: "Harbor",
            storageDirectory: "/tmp/mink-buildrun-autorestore-untrusted",
            provider: untrustedProvider,
            probesAutomatically: false
        )
        defer { untrustedTools.close() }
        let untrustedController = BuildRunController(
            workspacePath: "/work",
            backend: untrustedBackend,
            workspaceTools: untrustedTools,
            autoRestoreOnOpen: true
        )
        defer { untrustedController.close() }
        untrustedTools.onTrustChange = { [weak untrustedController] in
            untrustedController?.workspaceTrustDidChange()
        }

        await untrustedController.loadTargets()
        #expect(untrustedBackend.restoreCalls.isEmpty)
        #expect(untrustedTools.pendingTrustRequest == nil)

        untrustedTools.requestWorkspaceTrust()
        await untrustedTools.grantPendingTrust()
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            untrustedBackend.restoreCalls.count == 1
        })
        #expect(untrustedBackend.restoreCalls[0].targetPath == solutionTargetID)
    }

    @Test("Cancelled trust continuation cannot submit the next debug build twice")
    func cancelledDebugTrustContinuation() async {
        let backend = makeSampleBackend()
        let provider = FakeBuildRunToolsProvider(backend: backend)
        let gate = DispatchSemaphore(value: 0)
        provider.setTrustHandler { gate.wait(); gate.signal() }
        let tools = WorkspaceToolsController(workspacePath: "/work", selectedPath: apiTargetID, workspaceName: "Harbor", storageDirectory: "/tmp/mink-debug-trust-test", provider: provider, probesAutomatically: false)
        let controller = BuildRunController(workspacePath: "/work", backend: backend, workspaceTools: tools)
        defer { controller.close(); tools.close() }
        await controller.loadTargets()
        controller.requestBuildForDebugLaunch(projectPath: apiTargetID, targetPath: apiTargetID, framework: nil) { _, _ in }
        controller.cancelDebugLaunchBuild()
        controller.requestBuildForDebugLaunch(projectPath: apiTargetID, targetPath: apiTargetID, framework: nil) { _, _ in }
        gate.signal()
        await tools.ensureTrustLoaded()
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) { backend.buildCalls.count >= 1 })
        for _ in 0..<10 { await Task.yield() }
        controller.workspaceTrustDidChange()
        #expect(backend.buildCalls.count == 1)
    }

    @Test("Cancel debugger startup cancels its build once and ignores late success")
    func cancelDebugBuild() async throws {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()
        var outcomes: [Bool] = []
        controller.requestBuildForDebugLaunch(projectPath: apiTargetID, targetPath: apiTargetID, framework: nil) { success, _ in outcomes.append(success) }
        let id = try #require(controller.activeBuildOperation?.id)
        controller.cancelDebugLaunchBuild()
        controller.cancelDebugLaunchBuild()
        #expect(outcomes == [false])
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) { backend.cancelledIds == [id] })
        backend.emitOperationChanged(sampleOperation(id: id, kind: .build, state: .succeeded))
        await Task.yield()
        #expect(outcomes == [false])
    }

    @Test("Cancel debugger startup during saving never launches a fallback build")
    func cancelDebugSaveGuard() async {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()
        controller.dirtyDocumentsProvider = {
            [BuildRunDirtyDocument(id: "order", path: "/work/Order.cs", displayName: "Order.cs", relativeDetail: "unsaved changes", isUntitled: false)]
        }
        var outcomes: [Bool] = []
        controller.requestBuildForDebugLaunch(projectPath: apiTargetID, targetPath: apiTargetID, framework: nil) { success, _ in outcomes.append(success) }
        #expect(controller.saveGuardState != nil)
        controller.saveDocumentHandler = { _ in
            controller.cancelDebugLaunchBuild()
            return .saved
        }
        await controller.confirmSaveAffectedAndContinue()
        #expect(outcomes == [false])
        #expect(controller.saveGuardState == nil)
        #expect(backend.buildCalls.isEmpty)
    }

    @Test("requestRun ensures restore and build sequentially, skips restore once restored, and aborts on failure")
    func requestRunPipelineEnsuresRestoreAndBuild() async throws {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()

        // First run triggers Restore -> Build -> Run in order.
        controller.requestRun()
        #expect(controller.isPreparingRun)
        #expect(!controller.canRunSelectedTarget)
        #expect(backend.restoreCalls.count == 1)
        #expect(backend.buildCalls.isEmpty)
        #expect(backend.runCalls.isEmpty)

        let restoreID = try #require(controller.activeRestoreOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: restoreID, kind: .restore, state: .succeeded, configuration: nil, summary: "Restore succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.buildCalls.count == 1
        })
        #expect(backend.runCalls.isEmpty)

        let buildID = try #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: buildID, kind: .build, state: .succeeded, summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.runCalls.count == 1
        })
        #expect(!controller.isPreparingRun)
        let runID = try #require(controller.activeRunOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: runID, kind: .run, state: .exited, exitCode: 0, summary: "Exited."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeRunOperation == nil
        })

        // Second run skips standalone restore because target is already restored, runs Build -> Run.
        controller.requestRun()
        #expect(backend.restoreCalls.count == 1)
        #expect(backend.buildCalls.count == 2)
        #expect(backend.runCalls.count == 1)
        let secondBuildID = try #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: secondBuildID, kind: .build, state: .failed, summary: "Build failed."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil && !controller.isPreparingRun
        })
        // Failed build aborts Run.
        #expect(backend.runCalls.count == 1)

        // Failed restore aborts Build and Run.
        let failBackend = makeSampleBackend()
        let failController = BuildRunController(workspacePath: "/work", backend: failBackend)
        defer { failController.close() }
        await failController.loadTargets()
        failController.requestRun()
        let failRestoreID = try #require(failBackend.listOperations().first?.id)
        failBackend.emitOperationChanged(sampleOperation(
            id: failRestoreID, kind: .restore, state: .failed, configuration: nil, summary: "Restore failed."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            failController.activeRestoreOperation == nil && !failController.isPreparingRun
        })
        #expect(failBackend.buildCalls.isEmpty)
        #expect(failBackend.runCalls.isEmpty)
    }

    @Test("requestRun attaches to an in-flight automatic solution restore instead of starting a second restore")
    func requestRunAttachesToInFlightAutoRestore() async throws {
        let backend = makeSampleBackend()
        let controller = BuildRunController(
            workspacePath: "/work",
            backend: backend,
            autoRestoreOnOpen: true
        )
        defer { controller.close() }
        await controller.loadTargets()
        #expect(backend.restoreCalls.count == 1)
        let autoRestoreID = try #require(controller.activeRestoreOperation?.id)

        controller.requestRun()
        #expect(backend.restoreCalls.count == 1)
        #expect(backend.buildCalls.isEmpty)
        #expect(controller.isPreparingRun)

        backend.emitOperationChanged(sampleOperation(
            id: autoRestoreID,
            kind: .restore,
            state: .succeeded,
            targetName: "Harbor.sln",
            targetPath: solutionTargetID,
            configuration: nil,
            framework: nil,
            summary: "Restore succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.buildCalls.count == 1
        })
        let buildID = try #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: buildID, kind: .build, state: .succeeded, summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            backend.runCalls.count == 1
        })
    }
}

@MainActor
private func completeControllerRunPrerequisites(
    in controller: BuildRunController,
    backend: FakeBuildRunBackend
) async throws {
    if let restore = controller.activeRestoreOperation {
        backend.emitOperationChanged(sampleOperation(
            id: restore.id,
            kind: .restore,
            state: .succeeded,
            targetName: restore.capturedTargetName,
            targetPath: restore.capturedTargetPath,
            configuration: nil,
            framework: restore.capturedFramework,
            summary: "Restore succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeRestoreOperation == nil
        })
    }
    if let build = controller.activeBuildOperation {
        backend.emitOperationChanged(sampleOperation(
            id: build.id,
            kind: .build,
            state: .succeeded,
            targetName: build.capturedTargetName,
            targetPath: build.capturedTargetPath,
            configuration: build.capturedConfiguration,
            framework: build.capturedFramework,
            summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
        })
    }
}

@Suite("Build success callback")
@MainActor
struct BuildRunBuildSucceededCallbackTests {
    @Test("onBuildSucceeded fires once for synchronous and streamed successful builds only")
    func onBuildSucceededSyncAndStream() async throws {
        let backend = makeSampleBackend()
        let controller = BuildRunController(workspacePath: "/work", backend: backend)
        defer { controller.close() }
        await controller.loadTargets()
        var captured: [(String, String?)] = []
        controller.onBuildSucceeded = { path, framework in
            captured.append((path, framework))
        }
        controller.requestBuild()
        let buildID = try #require(controller.activeBuildOperation?.id)
        backend.emitOperationChanged(sampleOperation(
            id: buildID,
            kind: .build,
            state: .running,
            targetPath: apiTargetID,
            framework: "net9.0"
        ))
        #expect(captured.isEmpty)
        backend.emitOperationChanged(sampleOperation(
            id: buildID,
            kind: .build,
            state: .succeeded,
            targetPath: apiTargetID,
            framework: "net9.0",
            summary: "Build succeeded."
        ))
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(5)) {
            controller.activeBuildOperation == nil
        })
        #expect(captured.count == 1)
        #expect(captured.first?.0 == apiTargetID)
        #expect(captured.first?.1 == "net9.0")
        // A late duplicate success event is ignored.
        backend.emitOperationChanged(sampleOperation(
            id: buildID,
            kind: .build,
            state: .succeeded,
            targetPath: apiTargetID,
            framework: "net9.0",
            summary: "Build succeeded."
        ))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(captured.count == 1)

        // Synchronous start result that already succeeded also notifies.
        let syncBackend = makeSampleBackend()
        let syncOperation = sampleOperation(
            id: 900,
            kind: .build,
            state: .succeeded,
            targetPath: apiTargetID,
            framework: "net9.0",
            summary: "Build succeeded."
        )
        syncBackend.enqueueStartResult(
            BuildRunStartResult(
                started: true,
                operationID: 900,
                operation: syncOperation,
                rejectionReason: nil,
                profileError: nil
            ),
            for: .build
        )
        let syncController = BuildRunController(workspacePath: "/work", backend: syncBackend)
        defer { syncController.close() }
        await syncController.loadTargets()
        var syncCaptured: [(String, String?)] = []
        syncController.onBuildSucceeded = { path, framework in
            syncCaptured.append((path, framework))
        }
        syncController.requestBuild()
        #expect(syncCaptured.count == 1)
        #expect(syncCaptured.first?.0 == apiTargetID)
        #expect(syncCaptured.first?.1 == "net9.0")
    }
}
