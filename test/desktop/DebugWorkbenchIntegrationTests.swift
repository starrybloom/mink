import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
@testable import MinkShell
import SwiftUI
import Testing

// MARK: - Integration test support

private func makeDebugIntegrationDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.debug-workbench-integration.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

private func makeIntegrationFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("MinkDebugIntegration-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try "class Program { static void Main() {} }\n".write(
        to: root.appendingPathComponent("Program.cs"),
        atomically: true,
        encoding: .utf8
    )
    try #"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup></Project>"#
        .write(
            to: root.appendingPathComponent("Harbor.Api.csproj"),
            atomically: true,
            encoding: .utf8
        )
    return root.resolvingSymlinksInPath()
}

private func makeIntegrationSession(
    sessionID: UInt64 = 1,
    ownership: DebugSessionOwnership = .launched,
    stage: DebugSessionStage = .paused,
    stopGeneration: UInt64 = 1,
    currentFile: String? = "/ws/OrderService.cs",
    currentLine: UInt32? = 25
) -> DebugSessionSnapshot {
    DebugSessionSnapshot(
        workspacePath: "/ws",
        sessionId: sessionID,
        projectName: "Harbor.Api",
        processName: "Harbor.Api",
        pid: 48214,
        ownership: ownership,
        stage: stage,
        stopGeneration: stopGeneration,
        stopReason: stage == .paused ? .breakpoint : nil,
        activeThreadId: stage == .paused ? 10 : nil,
        activeFrameId: stage == .paused ? 100 : nil,
        currentFile: currentFile,
        currentLine: currentLine,
        currentColumn: 9,
        elapsedSinceResumeMs: 42,
        inFlightCommand: nil,
        hotReloadSupported: true,
        functionBreakpointsSupported: true,
        exceptionFiltersSupported: true,
        setVariableSupported: true,
        summaryMessage: "Harbor.Api \(stage.displayName)",
        errorMessage: nil,
        hasUnseenBackgroundStop: false
    )
}

private func makeIntegrationFrame(
    stopGeneration: UInt64 = 1,
    threadID: Int64 = 10,
    frameID: Int64 = 100,
    file: String? = "/ws/OrderService.cs",
    line: UInt32? = 25
) -> DebugStackFrame {
    DebugStackFrame(
        stopGeneration: stopGeneration,
        threadID: threadID,
        frameID: frameID,
        moduleName: "Harbor.Api.dll",
        methodSignature: "OrderService.CreateAsync()",
        sourceFile: file,
        sourceLine: line,
        sourceColumn: 9,
        isExternalCode: false,
        hasSource: file != nil
    )
}

private func makeIntegrationExceptionHelper(
    sessionID: UInt64 = 1,
    stopGeneration: UInt64 = 1
) -> ExceptionHelperInfo {
    ExceptionHelperInfo(
        sessionId: sessionID,
        stopGeneration: stopGeneration,
        threadId: 10,
        breakStatus: "Unhandled",
        exceptionType: "System.InvalidOperationException",
        message: "An order must contain at least one item.",
        failureDetail: "Items.Count == 0",
        sourceFile: "/ws/OrderService.cs",
        sourceLine: 25,
        innerExceptions: [],
        exceptionVariablesRef: 500,
        breakWhenThrownEnabled: false
    )
}

private func makeIntegrationRudeEditResult(sessionID: UInt64 = 1) -> HotReloadApplyResult {
    HotReloadApplyResult(
        sessionId: sessionID,
        applied: false,
        appliedFileCount: 0,
        outcome: .rejected,
        summary: "Rude edit requires restart.",
        rudeEdits: [
            HotReloadRudeEdit(
                code: "MethodSignatureChanged",
                message: "Changing a method signature requires a restart.",
                filePath: "/ws/OrderService.cs",
                line: 25
            )
        ],
        requiresRebuildAndRestart: true,
        errorMessage: nil
    )
}

private func settleIntegrationMainActor() async {
    for _ in 0..<12 {
        await Task.yield()
    }
}

private final class DebugIntegrationProvider: WorkspaceToolsProviding, @unchecked Sendable {
    let debugBackend: MockDebugBackend
    let buildBackend: FakeBuildRunBackend?
    private let trusted: Bool
    private let lock = NSLock()
    private var instances: [String: FakeWorkspaceToolsInstance] = [:]

    init(
        debugBackend: MockDebugBackend,
        buildBackend: FakeBuildRunBackend? = nil,
        trusted: Bool = true
    ) {
        self.debugBackend = debugBackend
        self.buildBackend = buildBackend
        self.trusted = trusted
    }

    func makeWorkspaceTools(path: String, storageDir: String) -> any WorkspaceToolsInstance {
        lock.withLock {
            if let existing = instances[path] { return existing }
            let instance = FakeWorkspaceToolsInstance(
                path: path,
                storageDir: storageDir,
                trusted: trusted
            )
            instances[path] = instance
            return instance
        }
    }

    func instance(for path: String) -> FakeWorkspaceToolsInstance? {
        lock.withLock { instances[path] }
    }

    func makeDebugBackend(for instance: any WorkspaceToolsInstance) -> (any DebugBackend)? {
        debugBackend
    }

    func makeBuildRunBackend(for instance: any WorkspaceToolsInstance) -> (any BuildRunBackend)? {
        buildBackend
    }
}

@MainActor
private func makeIntegrationShellState(
    provider: (any WorkspaceToolsProviding)?,
    preferences: DesktopPreferencesStore? = nil,
    storage: String
) -> DesktopShellState {
    DesktopShellState(
        pickerService: MockWorkspacePickerService(),
        visibleFrameProvider: { CGRect(x: 0, y: 0, width: 2200, height: 1400) },
        fileAccessChecker: { _ in .accessible },
        openingMode: .asynchronous,
        preferences: preferences,
        sessionStore: WorkspaceSessionStore(
            defaults: UserDefaults(suiteName: "mink.tests.debug-integration.session.\(UUID().uuidString)")!
        ),
        workspaceToolsProvider: provider,
        workspaceToolsStorageDirectory: storage
    )
}

private func makeIntegrationBuildBackend(workspacePath: String) -> FakeBuildRunBackend {
    let targetPath = "/work/Harbor.Api.csproj"
    let target = BuildRunTarget(
        id: targetPath,
        name: "Harbor.Api",
        path: targetPath,
        kind: .project,
        frameworks: ["net9.0"],
        isRunnable: true,
        outputType: "Exe",
        sdk: "Microsoft.NET.Sdk.Web",
        assemblyName: "Harbor.Api"
    )
    let backend = FakeBuildRunBackend(
        workspacePath: workspacePath,
        targets: [target],
        defaultSelection: BuildRunTargetSelection(
            targetID: targetPath,
            configuration: .debug,
            framework: "net9.0"
        )
    )
    let profile = BuildRunLaunchProfile(
        name: "Development",
        commandName: "Project",
        isDefault: true,
        detail: "Project · http://localhost:5080",
        workingDirectory: "/work/Harbor.Api",
        workingDirectoryDisplay: "Harbor.Api",
        rawCommandLineArgs: "--urls http://localhost:5080",
        args: ["--urls", "http://localhost:5080"],
        argsDisplay: "--urls http://localhost:5080",
        applicationUrl: "http://localhost:5080",
        executablePath: nil,
        environment: [
            BuildRunEnvEntry(key: "ASPNETCORE_ENVIRONMENT", displayValue: "Development", isMasked: false),
        ],
        maskedEnvCount: 0,
        validationError: nil
    )
    backend.setProfiles(
        BuildRunLaunchProfilesReport(
            projectPath: targetPath,
            settingsFilePath: "/work/Properties/launchSettings.json",
            settingsFileExists: true,
            profiles: [profile],
            errors: [],
            defaultProfileName: "Development"
        ),
        for: targetPath
    )
    return backend
}

@MainActor
private func auditIntegrationView<V: View>(
    _ view: V,
    size: CGSize,
    appearance: NSAppearance.Name
) -> [AccessibleElementSnapshot] {
    AccessibilityAuditHelper.drainMainRunLoopStop()
    defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
    return AccessibilityAuditHelper.audit(view, size: size, appearance: appearance)
}

@MainActor
private func waitForIntegrationDebugLaunch(_ backend: MockDebugBackend, count: Int) async -> Bool {
    await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
        backend.launchCalls.count >= count
    }
}

// MARK: - Integration tests

@Suite("Debug Workbench Integration (Wave 3A)")
@MainActor
struct DebugWorkbenchIntegrationTests {
    @Test("Autos snapshots the selected frame's live document, including inactive, empty and closed files",
          .bug("https://github.com/starrybloom/mink/issues/838"),
          arguments: ["// inserted\n// inserted again\nint liveOnly = 1;\nUse(liveOnly);\n", "", nil] as [String?], [true, false])
    func autosUsesSelectedOpenBuffer(text: String?, active: Bool) async throws {
        let folder = try makeIntegrationFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("OrderService.cs")
        let diskText = "int diskOnly = 1;\nUse(diskOnly);\n"
        try diskText.write(to: target, atomically: true, encoding: .utf8)
        let other = folder.appendingPathComponent("Program.cs")
        var targetDocument = WorkbenchDocument(id: target.path, fileName: target.lastPathComponent)
        targetDocument.fileURL = target
        targetDocument.editableText = diskText
        var otherDocument = WorkbenchDocument(id: other.path, fileName: other.lastPathComponent)
        otherDocument.fileURL = other
        otherDocument.editableText = "// unrelated active file"
        let model = WorkbenchViewModel()
        model.configureWorkspace(solutionTree: [], fileTree: [],
                                 documents: [target.path: targetDocument, other.path: otherDocument])
        model.openDocument(other.path)
        if let text {
            model.openDocument(target.path)
            model.editDocument(target.path, text: text)
            if active == false { model.activateDocument(other.path) }
        }
        let backend = MockDebugBackend()
        backend.setCallStack([
            makeIntegrationFrame(file: other.path, line: 1),
            makeIntegrationFrame(frameID: 101, file: target.path, line: 4),
            makeIntegrationFrame(frameID: 102, file: nil, line: nil),
        ])
        let controller = model.debugController
        model.attachDebugBackend(backend, workspaceRoot: folder.path)
        defer { model.detachDebugBackend() }
        controller.onOpenLocation = nil
        var requestedFiles: [String] = []
        let snapshot = controller.sourceTextForFile
        controller.sourceTextForFile = { path in
            MainActor.assertIsolated()
            requestedFiles.append(path)
            return snapshot?(path)
        }
        backend.emit(.sessionUpdated(makeIntegrationSession(currentFile: other.path, currentLine: 1)))
        await settleIntegrationMainActor()
        requestedFiles.removeAll()

        controller.selectFrame(101, navigateToSource: false)

        let call = try #require(backend.getVariablesCalls.last)
        #expect(call.frameID == 101)
        #expect(call.sourceFile == target.path)
        #expect(call.pausedLine == 4)
        #expect(call.sourceText == text)
        #expect(requestedFiles == [target.path])
        #expect(try String(contentsOf: target, encoding: .utf8) == diskText)
        #expect(model.activeDocumentId == (text != nil && active ? target.path : other.path))

        // A caller without source must not borrow the execution frame's file.
        requestedFiles.removeAll()
        controller.selectFrame(102, navigateToSource: false)
        #expect(backend.getVariablesCalls.last?.sourceFile == nil)
        #expect(backend.getVariablesCalls.last?.sourceText == nil)
        #expect(requestedFiles.isEmpty)
    }

    @Test("DesktopShellState attaches and detaches DebugBackend across workspace visits and syncs all 5 debugger preferences")
    func attachesDetachesBackendAndSyncsPreferences() async throws {
        let folderA = try makeIntegrationFolder()
        let folderB = try makeIntegrationFolder()
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }
        let (defaults, suiteName) = makeDebugIntegrationDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = DesktopPreferencesStore(defaults: defaults)
        #expect(preferences.setDebuggerJustMyCode(false))
        #expect(preferences.setDebuggerStepOverPropertiesAndOperators(false))
        #expect(preferences.setDebuggerHotReloadOnFileSave(true))
        #expect(preferences.setDebuggerDiagnosticToolsEnabled(false))
        #expect(preferences.setDebuggerHistoricalSnapshotLimit(128))

        let mockDebug = MockDebugBackend()
        let provider = DebugIntegrationProvider(debugBackend: mockDebug)
        let state = makeIntegrationShellState(
            provider: provider,
            preferences: preferences,
            storage: folderA.path
        )
        defer { state.closeWorkspace() }

        let controller = state.workbenchViewModel.debugController
        #expect(!controller.justMyCode)
        #expect(!controller.stepOverPropertiesAndOperators)
        #expect(controller.hotReloadOnFileSave)
        #expect(!controller.diagnosticToolsEnabled)
        #expect(controller.historicalSnapshotLimit == 128)
        #expect(!controller.isBackendAttached)

        #expect(await state.openWorkspaceAsync(at: folderA.path, kind: .folder))
        #expect(controller.isBackendAttached)
        #expect(mockDebug.subscriberCount == 1)
        #expect(mockDebug.setHistoricalBudgetCalls.contains(128))

        #expect(preferences.setDebuggerJustMyCode(true))
        #expect(preferences.setDebuggerStepOverPropertiesAndOperators(true))
        #expect(preferences.setDebuggerHotReloadOnFileSave(false))
        #expect(preferences.setDebuggerDiagnosticToolsEnabled(true))
        #expect(preferences.setDebuggerHistoricalSnapshotLimit(8))
        #expect(controller.justMyCode)
        #expect(controller.stepOverPropertiesAndOperators)
        #expect(!controller.hotReloadOnFileSave)
        #expect(controller.diagnosticToolsEnabled)
        #expect(controller.historicalSnapshotLimit == 8)

        #expect(await state.openWorkspaceAsync(at: folderB.path, kind: .folder))
        #expect(controller.isBackendAttached)
        #expect(mockDebug.subscriberCount == 1)
        #expect(mockDebug.unsubscribeCalls >= 1)

        state.closeWorkspace()
        #expect(!controller.isBackendAttached)
        #expect(mockDebug.subscriberCount == 0)
    }

    @Test("F5 builds through the launch hook with the selected target, configuration, framework, and launch profile")
    func f5LaunchesThroughBuildHook() async throws {
        let folder = try makeIntegrationFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mockDebug = MockDebugBackend()
        let buildBackend = makeIntegrationBuildBackend(workspacePath: folder.path)
        let provider = DebugIntegrationProvider(
            debugBackend: mockDebug,
            buildBackend: buildBackend
        )
        let state = makeIntegrationShellState(provider: provider, storage: folder.path)
        defer { state.closeWorkspace() }
        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        let model = state.workbenchViewModel

        let ready = await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
            model.debugController.defaultLaunchRequest != nil
        }
        #expect(ready)
        let defaultRequest = try #require(model.debugController.defaultLaunchRequest)
        #expect(defaultRequest.projectPath == "/work/Harbor.Api.csproj")
        #expect(defaultRequest.configuration == "Debug")
        #expect(defaultRequest.framework == "net9.0")
        #expect(defaultRequest.profileName == "Development")
        #expect(defaultRequest.args == ["--urls", "http://localhost:5080"])
        #expect(defaultRequest.env.contains { $0.key == "ASPNETCORE_ENVIRONMENT" && $0.value == "Development" })

        let launched = makeIntegrationSession(sessionID: 42, stage: .paused)
        mockDebug.setSession(launched)
        mockDebug.setLaunchResult(DebugStartResult(started: true, sessionID: 42, message: "Started."))

        state.startDebuggingOrContinue()
        let buildStarted = await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
            model.buildRun?.operations.contains { $0.kind == .build } == true
        }
        #expect(buildStarted)
        let buildOperation = try #require(model.buildRun?.operations.first { $0.kind == .build })
        #expect(buildBackend.buildCalls.first?.targetPath == "/work/Harbor.Api.csproj")
        #expect(buildBackend.buildCalls.first?.configuration == .debug)
        #expect(buildBackend.buildCalls.first?.framework == "net9.0")
        #expect(mockDebug.launchCalls.isEmpty)

        buildBackend.emitOperationChanged(
            BuildRunOperation(
                id: buildOperation.id,
                workspacePath: folder.path,
                kind: .build,
                state: .succeeded,
                capturedTargetName: "Harbor.Api",
                capturedTargetPath: "/work/Harbor.Api.csproj",
                capturedConfiguration: .debug,
                capturedFramework: "net9.0",
                summaryMessage: "Build succeeded."
            )
        )
        #expect(await waitForIntegrationDebugLaunch(mockDebug, count: 1))
        let request = try #require(mockDebug.launchCalls.first)
        #expect(request.projectPath == "/work/Harbor.Api.csproj")
        #expect(request.targetPath == "/work/Harbor.Api.csproj")
        #expect(request.configuration == "Debug")
        #expect(request.framework == "net9.0")
        #expect(request.profileName == "Development")
        #expect(request.args == ["--urls", "http://localhost:5080"])
        #expect(request.env.contains { $0.key == "ASPNETCORE_ENVIRONMENT" && $0.value == "Development" })
        #expect(!request.stopAtEntry)
        #expect(model.debugController.activeSessionID == 42)
    }

    @Test("F11 launches at entry from idle and direct launch works when no build backend is attached")
    func f11LaunchesAtEntryAndDirectLaunchFallback() async throws {
        let folder = try makeIntegrationFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mockDebug = MockDebugBackend()
        let buildBackend = makeIntegrationBuildBackend(workspacePath: folder.path)
        let provider = DebugIntegrationProvider(
            debugBackend: mockDebug,
            buildBackend: buildBackend
        )
        let state = makeIntegrationShellState(provider: provider, storage: folder.path)
        defer { state.closeWorkspace() }
        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        let model = state.workbenchViewModel
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
            model.debugController.defaultLaunchRequest != nil
        })

        mockDebug.setSession(makeIntegrationSession(sessionID: 7, stage: .paused))
        mockDebug.setLaunchResult(DebugStartResult(started: true, sessionID: 7, message: "Started."))
        state.stepIntoOrLaunchAtEntry()
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
            model.buildRun?.operations.contains { $0.kind == .build } == true
        })
        let buildOperation = try #require(model.buildRun?.operations.first { $0.kind == .build })
        buildBackend.emitOperationChanged(
            BuildRunOperation(
                id: buildOperation.id,
                workspacePath: folder.path,
                kind: .build,
                state: .succeeded,
                capturedTargetName: "Harbor.Api",
                capturedTargetPath: "/work/Harbor.Api.csproj",
                capturedConfiguration: .debug,
                capturedFramework: "net9.0",
                summaryMessage: "Build succeeded."
            )
        )
        #expect(await waitForIntegrationDebugLaunch(mockDebug, count: 1))
        #expect(mockDebug.launchCalls.first?.stopAtEntry == true)

        // Direct launch fallback when the provider does not expose a build backend.
        let directMock = MockDebugBackend()
        directMock.setSession(makeIntegrationSession(sessionID: 9, stage: .running))
        directMock.setLaunchResult(DebugStartResult(started: true, sessionID: 9, message: "Started."))
        let directProvider = DebugIntegrationProvider(debugBackend: directMock)
        let directState = makeIntegrationShellState(provider: directProvider, storage: folder.path)
        defer { directState.closeWorkspace() }
        #expect(await directState.openWorkspaceAsync(at: folder.path, kind: .folder))
        directState.workbenchViewModel.debugController.defaultLaunchRequest = DebugLaunchRequest(
            projectPath: "/work/Harbor.Api.csproj",
            targetPath: "/work/Harbor.Api.csproj",
            programPath: "/work/bin/Debug/net9.0/Harbor.Api.dll",
            workingDir: "/work/Harbor.Api",
            framework: "net9.0"
        )
        directState.startDebuggingOrContinue()
        #expect(await waitForIntegrationDebugLaunch(directMock, count: 1))
        #expect(directState.workbenchViewModel.debugController.activeSessionID == 9)
    }

    @Test("Attach, detach, Detach All, and attached-session restart guard behave correctly")
    func attachDetachAndRestartGuard() async throws {
        let mockDebug = MockDebugBackend()
        let viewModel = WorkbenchViewModel()
        let state = DesktopShellState(
            workbenchViewModel: viewModel,
            openingMode: .synchronousFixture
        )
        state.surface = .workbench
        let controller = viewModel.debugController
        viewModel.debugController.attachBackend(mockDebug, workspaceRoot: "/ws")
        defer { viewModel.debugController.detachBackend() }

        mockDebug.setProcesses([
            LocalProcessInfo(
                pid: 48302,
                name: "Harbor.Worker",
                commandLine: "/usr/local/share/dotnet/dotnet Harbor.Worker.dll",
                architecture: "arm64",
                isDotnet: true,
                diagnosticSocketPath: nil,
                user: "islam"
            )
        ])
        let attached = makeIntegrationSession(
            sessionID: 2,
            ownership: .attached,
            stage: .paused
        )
        mockDebug.setSession(attached)
        mockDebug.setAttachResult(DebugStartResult(started: true, sessionID: 2, message: "Attached."))
        controller.openAttachProcessDialog()
        #expect(controller.isAttachDialogOpen)
        #expect(controller.filteredProcesses.count == 1)
        controller.attachToProcess(pid: 48302, processName: "Harbor.Worker")
        #expect(mockDebug.attachCalls.count == 1)
        #expect(mockDebug.attachCalls.first?.pid == 48302)
        #expect(controller.activeSession?.ownership == .attached)
        #expect(controller.activeSessionID == 2)

        state.restartDebugging()
        #expect(mockDebug.restartCalls.isEmpty)
        #expect(controller.lastErrorMessage?.contains("attached") == true)

        state.stopDebugging()
        #expect(mockDebug.detachCalls == [2])
        #expect(mockDebug.stopCalls.isEmpty)

        // Detach All detaches every attached session and leaves launched sessions running.
        let attachedA = makeIntegrationSession(sessionID: 10, ownership: .attached, stage: .paused)
        let attachedB = makeIntegrationSession(sessionID: 11, ownership: .attached, stage: .running)
        let launched = makeIntegrationSession(sessionID: 12, ownership: .launched, stage: .running)
        mockDebug.setSessions([attachedA, attachedB, launched])
        mockDebug.emit(.sessionUpdated(attachedA))
        mockDebug.emit(.sessionUpdated(attachedB))
        mockDebug.emit(.sessionUpdated(launched))
        await settleIntegrationMainActor()
        state.detachAllDebugSessions()
        #expect(mockDebug.detachCalls.contains(10))
        #expect(mockDebug.detachCalls.contains(11))
        #expect(!mockDebug.detachCalls.contains(12))
    }

    @Test("Saving a dirty C# document triggers Hot Reload only when hotReloadOnFileSave is enabled")
    func saveTriggersHotReloadOnlyWhenEnabled() async throws {
        let folder = try makeIntegrationFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (defaults, suiteName) = makeDebugIntegrationDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = DesktopPreferencesStore(defaults: defaults)
        #expect(preferences.setDebuggerHotReloadOnFileSave(true))

        let mockDebug = MockDebugBackend()
        let viewModel = WorkbenchViewModel()
        let state = DesktopShellState(
            workbenchViewModel: viewModel,
            openingMode: .synchronousFixture,
            preferences: preferences
        )
        state.surface = .workbench
        state.onSaveDocument = { _ in }

        let filePath = folder.appendingPathComponent("OrderService.cs").path
        let original = "public class OrderService { void Create() { } }"
        let updated = "public class OrderService { void Create() { Log(); } }"
        var document = WorkbenchDocument(id: filePath, fileName: "OrderService.cs", iconKind: .csharp)
        document.fileURL = URL(fileURLWithPath: filePath)
        document.editableText = original
        document.isDirty = true
        viewModel.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [filePath: document]
        )
        viewModel.openDocument(filePath)
        #expect(viewModel.activeDocumentId == filePath)

        let session = makeIntegrationSession(sessionID: 5, stage: .running, currentFile: filePath)
        mockDebug.setSession(session)
        viewModel.attachDebugBackend(mockDebug, workspaceRoot: folder.path)
        defer { viewModel.detachDebugBackend() }
        mockDebug.emit(.sessionUpdated(session))
        await settleIntegrationMainActor()
        #expect(viewModel.debugController.activeSession?.stage == .running)
        #expect(viewModel.debugController.hotReloadOnFileSave)

        mockDebug.setHotReloadHandler { session, files in
            HotReloadApplyResult(
                sessionId: session,
                applied: true,
                appliedFileCount: UInt32(files.count),
                outcome: .applied,
                summary: "Applied \(files.count) file(s).",
                rudeEdits: [],
                requiresRebuildAndRestart: false,
                errorMessage: nil
            )
        }

        viewModel.editDocument(filePath, text: updated)
        #expect(state.saveActiveDocument())
        #expect(mockDebug.hotReloadCalls.count == 1)
        #expect(mockDebug.hotReloadCalls.first?.sessionID == 5)
        #expect(mockDebug.hotReloadCalls.first?.updatedFiles.first?.key
            == URL(fileURLWithPath: filePath).standardizedFileURL.path)
        #expect(mockDebug.hotReloadCalls.first?.updatedFiles.first?.value == updated)

        #expect(preferences.setDebuggerHotReloadOnFileSave(false))
        #expect(!viewModel.debugController.hotReloadOnFileSave)
        viewModel.editDocument(filePath, text: updated + "\n// next edit")
        #expect(state.saveActiveDocument())
        #expect(mockDebug.hotReloadCalls.count == 1)
    }

    @Test("Debug Windows commands open the bottom panel on the matching tool-window tab")
    func debugToolWindowsOpenMatchingTabs() async throws {
        let viewModel = SampleHarborWorkspace.makeViewModel(for: .debug)
        let state = DesktopShellState(
            workbenchViewModel: viewModel,
            openingMode: .synchronousFixture
        )
        state.surface = .workbench
        viewModel.bottomPanelVisible = false

        for tab in DebugToolWindowTab.allCases {
            state.openDebugToolWindow(tab)
            #expect(viewModel.activeBottomPanelTab == .debugTools)
            #expect(viewModel.debugController.activeToolWindowTab == tab)
            #expect(viewModel.bottomPanelVisible)
            #expect(viewModel.focusedRegion == .bottomPanel)
        }

        state.openDebugConsole()
        #expect(viewModel.activeBottomPanelTab == .debugConsole)
        #expect(viewModel.bottomPanelVisible)

        viewModel.debugController.focusDiagnosticToolsForPerfTip()
        #expect(viewModel.activeBottomPanelTab == .debugTools)
        #expect(viewModel.debugController.activeToolWindowTab == .diagnosticTools)

        let preview = DebugAIContextPreview(title: "Frame: OrderService.CreateAsync")
        viewModel.debugController.onRequestAgentHandoff?(preview)
        #expect(viewModel.selectedRightRailTab == .agent)
        #expect(viewModel.isInspectorVisible)
    }

    @Test("Escape dismisses Debug overlays in priority order before existing Build/Run and Trust overlays")
    func escapeDismissalOrder() async throws {
        let mockDebug = MockDebugBackend()
        let session = makeIntegrationSession(sessionID: 1, stage: .paused)
        mockDebug.setSession(session)
        mockDebug.setThreads([DebugThreadInfo(id: 10, name: "Main Thread", isActive: true)])
        mockDebug.setCallStack([makeIntegrationFrame()], forThread: 10)
        mockDebug.setVariables(
            DebugVariablesSnapshot(sessionID: 1, stopGeneration: 1, frameID: 100),
            forFrame: 100
        )
        mockDebug.setExceptionHelper(makeIntegrationExceptionHelper())
        mockDebug.setHoverHandler { sessionID, stopGeneration, frameID, expression in
            DebugEvaluateResult(
                sessionID: sessionID,
                stopGeneration: stopGeneration,
                frameID: frameID,
                expression: expression,
                value: "Count = 3",
                typeName: "List<OrderItem>",
                variablesReference: 0,
                hasChildren: false,
                errorMessage: nil
            )
        }

        let buildBackend = makeIntegrationBuildBackend(workspacePath: "/ws")
        let provider = DebugIntegrationProvider(
            debugBackend: mockDebug,
            buildBackend: buildBackend,
            trusted: false
        )
        let viewModel = WorkbenchViewModel()
        viewModel.configureWorkspaceTools(
            path: "/ws",
            selectedPath: "/ws",
            storageDir: "/tmp/mink-debug-escape-tests",
            provider: provider,
            workspaceName: "Harbor",
            autoRestoreOnOpen: false
        )
        let state = DesktopShellState(
            workbenchViewModel: viewModel,
            openingMode: .synchronousFixture
        )
        state.surface = .workbench
        defer { viewModel.closeWorkspaceTools() }
        #expect(viewModel.debugController.isBackendAttached)

        mockDebug.emit(.sessionUpdated(session))
        await settleIntegrationMainActor()
        mockDebug.emit(.exceptionPaused(makeIntegrationExceptionHelper()))
        await settleIntegrationMainActor()
        let controller = viewModel.debugController
        controller.requestHoverDataTip(expression: "order", filePath: "/ws/OrderService.cs", line: 25)
        controller.openBreakpointSettingsPeek(filePath: "/ws/OrderService.cs", line: 25)
        controller.openQuickWatch(expression: "order")
        controller.openVisualizer(
            expression: "order",
            value: "\"hello\"",
            typeName: "System.String"
        )
        controller.openAttachProcessDialog()
        controller.openNewFunctionBreakpointSheet()
        controller.prepareAIContextForFrame()
        mockDebug.emit(.hotReloadUpdated(makeIntegrationRudeEditResult()))
        await settleIntegrationMainActor()

        #expect(controller.activeVisualizerRequest != nil)
        #expect(controller.isQuickWatchOpen)
        #expect(controller.isAttachDialogOpen)
        #expect(controller.isNewFunctionBreakpointOpen)
        #expect(controller.pendingRudeEditResult != nil)
        #expect(controller.activeAIContextPreview != nil)
        #expect(controller.editingBreakpointLocation != nil)
        #expect(controller.activeHoverDataTip != nil)
        #expect(controller.activeExceptionHelper != nil)

        #expect(state.handleEscape())
        #expect(controller.activeVisualizerRequest == nil)
        #expect(controller.isQuickWatchOpen)

        #expect(state.handleEscape())
        #expect(!controller.isQuickWatchOpen)
        #expect(controller.isAttachDialogOpen)

        #expect(state.handleEscape())
        #expect(!controller.isAttachDialogOpen)
        #expect(controller.isNewFunctionBreakpointOpen)

        #expect(state.handleEscape())
        #expect(!controller.isNewFunctionBreakpointOpen)
        #expect(controller.pendingRudeEditResult != nil)

        #expect(state.handleEscape())
        #expect(controller.pendingRudeEditResult == nil)
        #expect(controller.activeAIContextPreview != nil)

        #expect(state.handleEscape())
        #expect(controller.activeAIContextPreview == nil)
        #expect(controller.editingBreakpointLocation != nil)

        #expect(state.handleEscape())
        #expect(controller.editingBreakpointLocation == nil)
        #expect(controller.activeHoverDataTip != nil)

        #expect(state.handleEscape())
        #expect(controller.activeHoverDataTip == nil)
        #expect(controller.activeExceptionHelper != nil)

        #expect(state.handleEscape())
        #expect(controller.activeExceptionHelper == nil)

        // Existing overlays remain reachable after Debug overlays are dismissed.
        let buildRun = try #require(viewModel.buildRun)
        buildRun.toggleTargetPicker()
        #expect(buildRun.isTargetPickerOpen)
        #expect(state.handleEscape())
        #expect(!buildRun.isTargetPickerOpen)

        viewModel.workspaceTools?.requestWorkspaceTrust()
        #expect(viewModel.workspaceTools?.pendingTrustRequest != nil)
        #expect(state.handleEscape())
        #expect(viewModel.workspaceTools?.pendingTrustRequest == nil)
    }

    @Test("WorkbenchView, WorkbenchBottomPanelView (live and reference), and Debugger settings render in Dark and Light")
    func workbenchAndSettingsRenderBothAppearances() throws {
        let viewModel = SampleHarborWorkspace.makeViewModel(for: .debug)
        viewModel.bottomPanelVisible = true
        viewModel.bottomPanelHeight = 320
        viewModel.debugController.selectToolWindowTab(.locals)
        viewModel.activeBottomPanelTab = .debugTools

        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let referenceElements = auditIntegrationView(
                WorkbenchBottomPanelView(viewModel: viewModel),
                size: CGSize(width: 1000, height: 320),
                appearance: appearance
            )
            let referenceIDs = Set(referenceElements.compactMap(\.identifier))
            #expect(referenceIDs.contains("workbench.debug.toolWindows"))
            #expect(referenceIDs.contains(BottomPanelTab.debugConsole.accessibilityIdentifier))

            let liveElements = auditIntegrationView(
                WorkbenchBottomPanelView(
                    viewModel: viewModel,
                    style: .standard,
                    usesLiveLayout: true
                ),
                size: CGSize(width: 1000, height: 320),
                appearance: appearance
            )
            let liveIDs = Set(liveElements.compactMap(\.identifier))
            #expect(liveIDs.contains("workbench.debug.toolWindows"))
            #expect(liveIDs.contains(DebugToolWindowTab.locals.accessibilityIdentifier))
            #expect(liveIDs.contains("workbench.debug.tab.immediate"))

            viewModel.activeBottomPanelTab = .debugConsole
            let liveConsoleElements = auditIntegrationView(
                WorkbenchBottomPanelView(
                    viewModel: viewModel,
                    style: .standard,
                    usesLiveLayout: true
                ),
                size: CGSize(width: 1000, height: 320),
                appearance: appearance
            )
            #expect(!liveConsoleElements.isEmpty)
            let referenceConsoleElements = auditIntegrationView(
                WorkbenchBottomPanelView(viewModel: viewModel),
                size: CGSize(width: 1000, height: 320),
                appearance: appearance
            )
            #expect(Set(referenceConsoleElements.compactMap(\.identifier))
                .contains(BottomPanelTab.debugConsole.accessibilityIdentifier))

            viewModel.activeBottomPanelTab = .debugTools
            viewModel.selectedLeftRailTab = .debug
            viewModel.isSidebarVisible = true
            viewModel.selectedRightRailTab = .agent
            viewModel.isInspectorVisible = true
            let workbenchElements = auditIntegrationView(
                WorkbenchView(
                    viewModel: viewModel,
                    usesLiveResponsiveLayout: true,
                    usesCheckpointChrome: false
                ),
                size: CGSize(width: 1440, height: 900),
                appearance: appearance
            )
            let workbenchIDs = Set(workbenchElements.compactMap(\.identifier))
            #expect(workbenchIDs.contains("workbench.debug.toolWindows"))
            #expect(workbenchIDs.contains("debug.sidebar.title"))
            #expect(!workbenchElements.isEmpty)
        }

        let (defaults, suiteName) = makeDebugIntegrationDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = DesktopPreferencesStore(defaults: defaults)
        #expect(preferences.setDebuggerJustMyCode(false))
        #expect(preferences.setDebuggerHotReloadOnFileSave(true))
        let resolution = DebugAdapterResolution(
            available: true,
            programPath: "/Applications/Mink.app/Contents/Resources/netcoredbg/netcoredbg",
            source: "bundled",
            version: "3.2.0",
            hotReloadDir: "/Applications/Mink.app/Contents/Resources/hot-reload",
            state: "available",
            message: "netcoredbg 3.2.0 is available."
        )
        let navigation = SettingsNavigationModel(selectedCategory: .debugger)
        let settingsView = PreferencesSettingsView(
            preferences: preferences,
            navigation: navigation,
            showsTrafficLights: true,
            debuggerAdapterResolutionProvider: { resolution }
        )
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let elements = auditIntegrationView(
                settingsView,
                size: SettingsMetrics.windowSize,
                appearance: appearance
            )
            let ids = Set(elements.compactMap(\.identifier))
            #expect(ids.contains("settings.debugger.panel"))
            #expect(ids.contains("settings.debugger.justMyCode.toggle"))
            #expect(ids.contains("settings.debugger.adapterStatus"))
            let labels = elements.compactMap(\.label) + elements.compactMap(\.title) + elements.compactMap(\.value)
            #expect(labels.contains { $0.contains("User settings apply to all solutions unless overridden.") })
            #expect(labels.contains { $0.contains("Reset Debugger Defaults…") })
        }
    }

    @Test("Settings debugger notification selects Debugger, resets defaults, and Debug shortcuts stay distinct")
    func settingsDebuggerNotificationAndShortcuts() throws {
        let (defaults, suiteName) = makeDebugIntegrationDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = DesktopPreferencesStore(defaults: defaults)
        #expect(preferences.setDebuggerJustMyCode(false))
        #expect(preferences.setDebuggerStepOverPropertiesAndOperators(false))
        #expect(preferences.setDebuggerHotReloadOnFileSave(true))
        #expect(preferences.setDebuggerDiagnosticToolsEnabled(false))
        #expect(preferences.setDebuggerHistoricalSnapshotLimit(128))
        let navigation = SettingsNavigationModel(selectedCategory: .general)
        NotificationCenter.default.post(name: .minkShowDebuggerSettings, object: nil)
        // Direct navigation mirrors the settings view `.onReceive`.
        navigation.showDebugger()
        #expect(navigation.selectedCategory == .debugger)
        #expect(SettingsCategory.debugger.footerScopeText == "User settings apply to all solutions unless overridden.")
        #expect(SettingsCategory.debugger.footerActionTitle == "Reset Debugger Defaults…")
        #expect(Notification.Name("MinkShowDebuggerSettings") == Notification.Name.minkShowDebuggerSettings)

        let view = PreferencesSettingsView(
            preferences: preferences,
            navigation: navigation,
            showsTrafficLights: true
        )
        view.performReset(for: .debugger)
        #expect(preferences.debuggerJustMyCode)
        #expect(preferences.debuggerStepOverPropertiesAndOperators)
        #expect(!preferences.debuggerHotReloadOnFileSave)
        #expect(preferences.debuggerDiagnosticToolsEnabled)
        #expect(preferences.debuggerHistoricalSnapshotLimit == 64)

        // Debug menu shortcuts must not collide with Run > Build (⌘B).
        #expect(KeyEquivalent("\u{F708}") != KeyEquivalent("b"))
        #expect(KeyEquivalent("\u{F70C}") != KeyEquivalent("b"))
        #expect(KeyEquivalent("\u{F70D}") != KeyEquivalent("\u{F70E}"))
    }

    @Test("collectHotReloadUpdatedFiles returns dirty documents and falls back to active document")
    func collectHotReloadUpdatedFilesPrefersDirtyThenActive() throws {
        let model = WorkbenchViewModel()
        let firstPath = "/work/Orders.cs"
        let secondPath = "/work/Service.cs"
        var doc1 = WorkbenchDocument(id: firstPath, fileName: "Orders.cs", iconKind: .csharp)
        doc1.fileURL = URL(fileURLWithPath: firstPath)
        doc1.editableText = "class Orders { int V = 1; }"
        doc1.isDirty = false

        var doc2 = WorkbenchDocument(id: secondPath, fileName: "Service.cs", iconKind: .csharp)
        doc2.fileURL = URL(fileURLWithPath: secondPath)
        doc2.editableText = "class Service { int V = 2; }"
        doc2.isDirty = true

        model.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [firstPath: doc1, secondPath: doc2]
        )
        model.openDocument(firstPath)
        model.openDocument(secondPath)
        model.activateDocument(firstPath)

        let dirtyResult = model.collectHotReloadUpdatedFiles()
        #expect(dirtyResult == [DebugEnvVar(key: secondPath, value: "class Service { int V = 2; }")])

        model.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [firstPath: doc1]
        )
        model.openDocument(firstPath)
        let fallbackResult = model.collectHotReloadUpdatedFiles()
        #expect(fallbackResult == [DebugEnvVar(key: firstPath, value: "class Orders { int V = 1; }")])
    }

    @Test("WorkbenchView renders Attached session notice, background stop toast, and Debug overlay sheets")
    func workbenchRendersAttachedNoticeBackgroundToastAndSheets() async throws {
        let backend = MockDebugBackend()
        let model = WorkbenchViewModel()
        model.attachDebugBackend(backend, workspaceRoot: "/work")
        defer { model.detachDebugBackend() }
        let attached = makeIntegrationSession(
            sessionID: 11,
            ownership: .attached,
            stage: .paused,
            currentFile: "/work/OrderService.cs",
            currentLine: 25
        )
        var background = makeIntegrationSession(
            sessionID: 12,
            ownership: .launched,
            stage: .paused,
            currentFile: "/work/QueueConsumer.cs",
            currentLine: 61
        )
        background.hasUnseenBackgroundStop = true
        backend.setSessions([attached, background])
        backend.emit(.sessionUpdated(attached))
        backend.emit(.sessionUpdated(background))
        await settleIntegrationMainActor()
        model.debugController.selectSession(sessionID: 11)
        await settleIntegrationMainActor()

        let docPath = "/work/OrderService.cs"
        var doc = WorkbenchDocument(id: docPath, fileName: "OrderService.cs", iconKind: .csharp)
        doc.fileURL = URL(fileURLWithPath: docPath)
        doc.editableText = "return order;"
        model.configureWorkspace(solutionTree: [], fileTree: [], documents: [docPath: doc])
        model.openDocument(docPath)

        let view = WorkbenchView(viewModel: model, usesLiveResponsiveLayout: true)
        let bannerElements = auditIntegrationView(
            view,
            size: CGSize(width: 1440, height: 1124),
            appearance: .darkAqua
        )
        let bannerIDs = Set(bannerElements.compactMap(\.identifier))
        #expect(bannerIDs.contains("debug.attachedNotice"))
        #expect(bannerIDs.contains("debug.attachedNotice.detach"))
        #expect(bannerIDs.contains("debug.backgroundStop.toast"))
        #expect(bannerIDs.contains("debug.backgroundStop.switch"))
        let attachedOnlyEditor = try #require(bannerElements.first { $0.identifier == "workbench.region.editor" })
        let attachedOnlyBanner = try #require(bannerElements.first { $0.identifier == "debug.attachedNotice" })
        #expect(attachedOnlyBanner.frame.minY >= attachedOnlyEditor.frame.maxY - 2)

        // Adding the historical banner stacks it first and shrinks the editor by 46 pt.
        let historical = DebugHistoricalSnapshot(
            snapshotID: 7,
            sessionID: 11,
            stopGeneration: attached.stopGeneration,
            timestampMs: 1_000,
            reason: .breakpoint,
            sourceFile: "/work/OrderService.cs",
            sourceLine: 25,
            elapsedMs: 42,
            activeThreadID: 10,
            frames: []
        )
        backend.setHistoricalSnapshots([historical], for: 11)
        backend.setStepBackwardHandler { _ in historical }
        model.debugController.stepBackward()
        #expect(model.debugController.isHistoricalMode)
        let bothElements = auditIntegrationView(
            view,
            size: CGSize(width: 1440, height: 1124),
            appearance: .darkAqua
        )
        let historicalBanner = try #require(bothElements.first { $0.identifier == "debug.historical.banner" })
        let returnToLive = try #require(bothElements.first { $0.identifier == "debug.historical.returnToLive" })
        let returnLabelWidth = ceil(MinkTypography.measuredTextWidth(
            "Return to Live Debugging",
            font: MinkTypography.nsFont(size: 11.5, weight: .semibold, family: .ui)
        )) + 20
        #expect(returnToLive.frame.width >= returnLabelWidth - 1, "Historical banner button truncated at 1440 window")
        let attachedBanner = try #require(bothElements.first { $0.identifier == "debug.attachedNotice" })
        let editorRegion = try #require(bothElements.first { $0.identifier == "workbench.region.editor" })
        #expect(historicalBanner.frame.minY >= attachedBanner.frame.maxY - 2)
        #expect(attachedBanner.frame.minY >= editorRegion.frame.maxY - 2)
        #expect(abs(attachedOnlyEditor.frame.height - editorRegion.frame.height - WorkbenchEditorBannerLayout.historicalHeight) <= 2)

        model.debugController.openAttachProcessDialog()
        let modalElements = auditIntegrationView(
            view,
            size: CGSize(width: 1440, height: 960),
            appearance: .darkAqua
        )
        let modalIDs = Set(modalElements.compactMap(\.identifier))
        #expect(modalIDs.contains("debug.attach.overlay"))
    }

    @Test("F5 and Run to Cursor use the launch profile as it is on disk now (#1012)")
    func debugLaunchRereadsLaunchProfile() async throws {
        let folder = try makeIntegrationFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let buildBackend = makeIntegrationBuildBackend(workspacePath: folder.path)
        let provider = DebugIntegrationProvider(debugBackend: MockDebugBackend(), buildBackend: buildBackend)
        let state = makeIntegrationShellState(provider: provider, storage: folder.path)
        defer { state.closeWorkspace() }

        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        let debug = state.workbenchViewModel.debugController
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
            debug.defaultLaunchRequest != nil
        })
        let target = "/work/Harbor.Api.csproj"
        func edit(url: String, launchBrowser: Bool, environment: String) {
            buildBackend.setProfiles(BuildRunLaunchProfilesReport(
                projectPath: target, settingsFilePath: "/work/Properties/launchSettings.json",
                settingsFileExists: true,
                profiles: [BuildRunLaunchProfile(
                    name: "Development", commandName: "Project", isDefault: true, detail: "Project",
                    workingDirectory: "/work/Harbor.Api", workingDirectoryDisplay: "Harbor.Api",
                    rawCommandLineArgs: "", args: [], argsDisplay: "", applicationUrl: url,
                    launchBrowser: launchBrowser, executablePath: nil,
                    environment: [BuildRunEnvEntry(key: "STAGE", displayValue: environment, isMasked: false)],
                    maskedEnvCount: 0, validationError: nil)],
                errors: [], defaultProfileName: "Development"), for: target)
        }
        func expectOnDisk(url: String, launchBrowser: Bool, environment: String) {
            let request = debug.onRefreshLaunchRequest?(debug.defaultLaunchRequest!)
            #expect(request?.applicationUrl == url)
            #expect(request?.launchBrowser == launchBrowser)
            #expect(request?.env.first { $0.key == "STAGE" }?.value == environment)
        }

        edit(url: "http://localhost:5080", launchBrowser: true, environment: "one")
        expectOnDisk(url: "http://localhost:5080", launchBrowser: true, environment: "one")
        edit(url: "http://localhost:6000", launchBrowser: false, environment: "two")
        expectOnDisk(url: "http://localhost:6000", launchBrowser: false, environment: "two")

        // F5 itself picks up an edit made since the last launch.
        edit(url: "http://localhost:7000", launchBrowser: false, environment: "three")
        state.stepIntoOrLaunchAtEntry()
        #expect(state.workbenchViewModel.buildRun?.selectedProfile?.applicationUrl == "http://localhost:7000")
        #expect(debug.defaultLaunchRequest?.applicationUrl == "http://localhost:7000")
    }

    @Test("WorkbenchToolbarView exits debug toolbar after session exits and Clear button clears debug console entries")
    func toolbarExitsAfterSessionExitAndClearClearsDebugConsole() async throws {
        let folder = try makeIntegrationFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mockDebug = MockDebugBackend()
        let buildBackend = makeIntegrationBuildBackend(workspacePath: folder.path)
        let provider = DebugIntegrationProvider(debugBackend: mockDebug, buildBackend: buildBackend)
        let state = makeIntegrationShellState(provider: provider, storage: folder.path)
        defer { state.closeWorkspace() }

        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        let viewModel = state.workbenchViewModel
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
            viewModel.debugController.defaultLaunchRequest != nil
        })

        // Default launch request enables Hot Reload even with hotReloadOnFileSave = false.
        viewModel.debugController.hotReloadOnFileSave = false
        let launchRequest = try #require(state.makeDebugLaunchRequest())
        #expect(launchRequest.hotReloadEnabled)

        // Running session shows debug toolbar cluster.
        let running = makeIntegrationSession(sessionID: 1, stage: .running, currentFile: nil, currentLine: nil)
        mockDebug.setSession(running)
        mockDebug.emit(.sessionUpdated(running))
        await settleIntegrationMainActor()
        let runningToolbar = auditIntegrationView(
            WorkbenchToolbarView(viewModel: viewModel, usesLiveLayout: true),
            size: CGSize(width: 1280, height: 52),
            appearance: .aqua
        )
        #expect(runningToolbar.contains { $0.identifier == "debug.toolbar.cluster" })

        // Exited session restores Build & Run toolbar instead of stuck Unavailable pill.
        let exited = makeIntegrationSession(sessionID: 1, stage: .exited, currentFile: nil, currentLine: nil)
        mockDebug.setSession(exited)
        mockDebug.emit(.sessionUpdated(exited))
        await settleIntegrationMainActor()
        let exitedToolbar = auditIntegrationView(
            WorkbenchToolbarView(viewModel: viewModel, usesLiveLayout: true),
            size: CGSize(width: 1280, height: 52),
            appearance: .aqua
        )
        #expect(!exitedToolbar.contains { $0.identifier == "debug.toolbar.cluster" })
        let exitedIDs = exitedToolbar.compactMap(\.identifier)
        let expectedPrimaryID = viewModel.buildRun?.hasActiveOperations == true
            ? "workbench.toolbar.stop"
            : "workbench.toolbar.run"
        #expect(exitedIDs.contains("workbench.toolbar.target"))
        #expect(exitedIDs.contains("workbench.toolbar.build"))
        #expect(exitedIDs.contains(expectedPrimaryID), "exitedIDs=\(exitedIDs)")

        // Clear button in bottom panel clears DebugController console entries.
        mockDebug.emit(.consoleAppended(DebugConsoleEntry(
            sessionId: 1,
            seq: 1,
            timestampMs: 1000,
            category: .stdout,
            message: "Hello stdout",
            variablesReference: 0,
            hasChildren: false,
            typeName: nil
        )))
        await settleIntegrationMainActor()
        #expect(!viewModel.debugController.consoleEntries.isEmpty)
        viewModel.selectBottomPanelTab(.debugConsole)
        let panelView = WorkbenchBottomPanelView(viewModel: viewModel, usesLiveLayout: true)
        panelView.clearActivePanelLogs()
        #expect(viewModel.debugController.consoleEntries.isEmpty)
    }

    @Test("Entering break mode auto-opens Debug Tools without stealing editor focus and restores on exit unless overridden")
    func breakModeAutoOpensAndRestoresBottomPanel() async throws {
        let mockDebug = MockDebugBackend()
        let viewModel = WorkbenchViewModel()
        viewModel.bottomPanelVisible = false
        viewModel.activeBottomPanelTab = .build
        viewModel.focusRegion(.editor)
        viewModel.debugController.attachBackend(mockDebug, workspaceRoot: "/ws")
        defer { viewModel.detachDebugBackend() }

        let paused = makeIntegrationSession(sessionID: 1, stage: .paused)
        mockDebug.setSession(paused)
        mockDebug.emit(.sessionUpdated(paused))
        await settleIntegrationMainActor()

        #expect(viewModel.bottomPanelVisible)
        #expect(viewModel.activeBottomPanelTab == .debugTools)
        #expect(viewModel.focusedRegion == .editor)

        // Exited session restores hidden panel and prior tab
        let exited = makeIntegrationSession(sessionID: 1, stage: .exited, currentFile: nil, currentLine: nil)
        mockDebug.setSession(exited)
        mockDebug.emit(.sessionUpdated(exited))
        await settleIntegrationMainActor()
        #expect(!viewModel.bottomPanelVisible)
        #expect(viewModel.activeBottomPanelTab == .build)

        // Manual override prevents auto-close on exit
        let paused2 = makeIntegrationSession(sessionID: 2, stage: .paused)
        mockDebug.setSession(paused2)
        mockDebug.emit(.sessionUpdated(paused2))
        await settleIntegrationMainActor()
        #expect(viewModel.bottomPanelVisible)
        viewModel.selectBottomPanelTab(.debugConsole)
        let exited2 = makeIntegrationSession(sessionID: 2, stage: .exited, currentFile: nil, currentLine: nil)
        mockDebug.setSession(exited2)
        mockDebug.emit(.sessionUpdated(exited2))
        await settleIntegrationMainActor()
        #expect(viewModel.bottomPanelVisible)
        #expect(viewModel.activeBottomPanelTab == .debugConsole)
    }

    @Test("Debug tool windows render dual-pane layout at wide widths and single-pane fallback when narrow")
    func debugToolWindowsDualPaneAndCompactFallback() {
        let viewModel = SampleHarborWorkspace.makeViewModel(for: .debug)
        viewModel.bottomPanelVisible = true
        viewModel.bottomPanelHeight = 300
        viewModel.activeBottomPanelTab = .debugTools
        viewModel.debugController.selectToolWindowTab(.locals)

        let wide = auditIntegrationView(
            WorkbenchBottomPanelView(viewModel: viewModel, usesLiveLayout: true),
            size: CGSize(width: 1000, height: 300),
            appearance: .darkAqua
        )
        let wideIDs = Set(wide.compactMap(\.identifier))
        #expect(wideIDs.contains("debug.locals.view"))
        #expect(wideIDs.contains("debug.callStack.view"))
        #expect(wideIDs.contains(DebugToolWindowTab.autos.accessibilityIdentifier))
        #expect(wideIDs.contains(DebugToolWindowTab.watch.accessibilityIdentifier))
        #expect(wideIDs.contains(DebugToolWindowTab.threads.accessibilityIdentifier))

        let narrow = auditIntegrationView(
            WorkbenchBottomPanelView(viewModel: viewModel, usesLiveLayout: true),
            size: CGSize(width: 600, height: 300),
            appearance: .darkAqua
        )
        let narrowIDs = Set(narrow.compactMap(\.identifier))
        #expect(narrowIDs.contains("debug.locals.view"))
        #expect(!narrowIDs.contains("debug.callStack.view"))
    }

    @Test("QuickInfo stays alive while pointer moves across hover corridor when not debugging")
    func quickInfoCorridorKeepsPopoverAlive() async throws {
        let text = "var total = Order.Subtotal;\n"
        let service = ControllableLspService(hoverResult: MockLspService.propertyQuickInfo)
        let model = WorkbenchViewModel(lspService: service)
        var doc = WorkbenchDocument(
            id: "Order.cs",
            fileName: "Order.cs",
            breadcrumbs: [],
            lineEnding: "LF",
            language: "C#"
        )
        doc.editableText = text
        model.configureWorkspace(solutionTree: [], fileTree: [], documents: ["Order.cs": doc])
        model.openDocument("Order.cs")

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = model.editorSession(for: "Order.cs")
        coordinator.configureCallbacks(for: model)
        coordinator.update(
            session: session,
            documentId: "Order.cs",
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: true,
            selection: nil,
            language: .csharp
        )
        defer { coordinator.dismantle(scrollView: scrollView) }

        let subRange = (text as NSString).range(of: "Subtotal")
        let lspDoc = model.lspDocument(for: "Order.cs", text: text)
        model.quickInfoController.pointerDidHover(characterOffset: subRange.location, document: lspDoc)
        await waitUntil { model.quickInfoController.isPresented }

        let lm = try #require(session.textView.layoutManager)
        let tc = try #require(session.textView.textContainer)
        lm.ensureLayout(for: tc)
        let gr = lm.glyphRange(forCharacterRange: subRange, actualCharacterRange: nil)
        let br = lm.boundingRect(forGlyphRange: gr, in: tc)
        let o = session.textView.textContainerOrigin
        let anchorViewRect = NSRect(x: o.x + br.minX, y: o.y + br.minY, width: br.width, height: br.height)
        let anchorViewportRect = session.textView.convert(anchorViewRect, to: scrollView)
        model.quickInfoController.updateAnchorRect(anchorViewportRect)
        coordinator.setQuickInfoPopoverFrame(
            CGRect(x: anchorViewportRect.minX, y: anchorViewportRect.maxY + 6, width: 320, height: 80)
        )

        // Move into the gap between Subtotal and the QuickInfo card
        let gapPoint = session.textView.convert(
            CGPoint(x: anchorViewportRect.midX, y: anchorViewportRect.maxY + 3),
            from: scrollView
        )
        session.textView.onAssistanceHoverPoint?(gapPoint, false)
        #expect(model.quickInfoController.isPresented)
    }

    @Test("Breakpoint Conditions opens closed, inactive and offscreen files and keeps the peek state (#853)")
    func breakpointConditionsOpensTargetFile() async throws {
        let folder = try makeIntegrationFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetURL = folder.appendingPathComponent("Target.cs")
        let closedURL = folder.appendingPathComponent("Closed.cs")
        let otherURL = folder.appendingPathComponent("Program.cs")
        let lines = (1...80).map { "var line\($0) = \($0);" }.joined(separator: "\n")
        try lines.write(to: targetURL, atomically: true, encoding: .utf8)
        try "class Closed { }\n".write(to: closedURL, atomically: true, encoding: .utf8)

        var targetDoc = WorkbenchDocument(id: targetURL.path, fileName: targetURL.lastPathComponent)
        targetDoc.fileURL = targetURL
        targetDoc.editableText = lines
        var otherDoc = WorkbenchDocument(id: otherURL.path, fileName: otherURL.lastPathComponent)
        otherDoc.fileURL = otherURL
        otherDoc.editableText = "// other"
        let model = WorkbenchViewModel()
        model.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [targetURL.path: targetDoc, otherURL.path: otherDoc]
        )
        model.openDocument(targetURL.path)
        model.openDocument(otherURL.path)
        #expect(model.activeDocumentId == otherURL.path)

        let backend = MockDebugBackend()
        let inactiveRecord = SessionBreakpoint(
            id: "bp-inactive", kind: .source, canonicalPath: targetURL.path,
            requestedLine: 55, boundLine: 56, functionName: nil, enabled: true,
            condition: "x > 0", hitCountOperator: nil, hitCountValue: nil,
            verificationState: .verified, verificationMessage: nil, sessionId: 1
        )
        let closedRecord = SessionBreakpoint(
            id: "bp-closed", kind: .source, canonicalPath: closedURL.path,
            requestedLine: 1, boundLine: nil, functionName: nil, enabled: true,
            condition: nil, hitCountOperator: nil, hitCountValue: nil,
            verificationState: .verified, verificationMessage: nil, sessionId: 1
        )
        let missingRecord = SessionBreakpoint(
            id: "bp-missing", kind: .source, canonicalPath: folder.appendingPathComponent("Missing.cs").path,
            requestedLine: 10, boundLine: nil, functionName: nil, enabled: true,
            condition: nil, hitCountOperator: nil, hitCountValue: nil,
            verificationState: .verified, verificationMessage: nil, sessionId: 1
        )
        backend.setSession(makeIntegrationSession(sessionID: 1, stage: .running))
        backend.setBreakpoints([inactiveRecord, closedRecord, missingRecord])
        model.attachDebugBackend(backend, workspaceRoot: folder.path)
        defer { model.detachDebugBackend() }
        model.debugController.selectSession(sessionID: 1)
        model.debugController.applyBreakpointUpdate(makeBreakpointEvent(
            workspacePath: folder.path,
            sessionId: 1,
            breakpoints: [inactiveRecord, closedRecord, missingRecord],
            warningMessage: nil
        ))

        // Inactive tab activates and reveals the bound line without clearing the peek.
        model.debugController.openBreakpointSettingsPeek(breakpointID: "bp-inactive")
        #expect(model.debugController.editingBreakpointID == "bp-inactive")
        #expect(model.debugController.editingBreakpointLocation?.line == 56)
        _ = await waitForWorkspaceToolsCondition(timeout: .seconds(3)) {
            model.activeDocumentId == targetURL.path
        }
        #expect(model.activeDocumentId == targetURL.path)
        let target = try #require(model.documents[targetURL.path])
        #expect(target.cursorLine == 56)
        #expect(model.debugController.editingBreakpointID == "bp-inactive")
        #expect(model.debugController.editingCondition == "x > 0")

        // Closed file opens from disk at the requested line.
        model.debugController.openBreakpointSettingsPeek(breakpointID: "bp-closed")
        _ = await waitForWorkspaceToolsCondition(timeout: .seconds(3)) {
            model.activeDocument?.fileURL?.path == closedURL.path
        }
        #expect(model.activeDocument?.fileURL?.path == closedURL.path)
        #expect(model.activeDocument?.cursorLine == 1)
        #expect(model.debugController.editingBreakpointID == "bp-closed")

        // Missing file reports an error and keeps the editing state ready.
        model.debugController.dismissBreakpointSettingsPeek()
        model.debugController.openBreakpointSettingsPeek(breakpointID: "bp-missing")
        _ = await waitForWorkspaceToolsCondition(timeout: .seconds(3)) { model.navigationFeedback != nil }
        #expect(model.navigationFeedback != nil)
        #expect(model.debugController.editingBreakpointID == "bp-missing")
        #expect(model.debugController.editingBreakpointError?.contains("could not be found") == true)
    }

    @Test("a status bar debug message gets room for its whole text (#990)", arguments: [
        "App · PID 2842 · Running · Application Input available",
        "Paused · Code changes applied · Next call runs the new code",
        "Debugging · App",
    ])
    func statusCueFitsItsLabel(label: String) {
        let content = WorkbenchStatusStripView.debugStatusCueContent(
            label: label, icon: .info, iconTint: .primary, textColor: .primary
        )
        let needed = NSHostingView(rootView: content.fixedSize()).fittingSize.width
        let given = WorkbenchStatusStripView.debugStatusCueWidth(for: label)
        #expect(given >= needed, "\(label): needs \(needed), gets \(given)")
    }

    @Test("WorkbenchStatusStripView shows warm break-mode accent only for live checkpoint sessions")
    func statusStripShowsDebugCueOnlyWhenLiveInCheckpointMode() async throws {
        let idleModel = WorkbenchViewModel()
        let idleCheckpointIDs = Set(
            auditIntegrationView(
                WorkbenchStatusStripView(viewModel: idleModel, style: .checkpoint),
                size: CGSize(width: 1000, height: 24),
                appearance: .aqua
            ).compactMap(\.identifier)
        )
        #expect(!idleCheckpointIDs.contains("workbench.status.debug"))

        let mockDebug = MockDebugBackend()
        let provider = DebugIntegrationProvider(
            debugBackend: mockDebug,
            buildBackend: makeIntegrationBuildBackend(workspacePath: "/ws"),
            trusted: true
        )
        let model = WorkbenchViewModel()
        model.configureWorkspaceTools(
            path: "/ws",
            selectedPath: "/ws",
            storageDir: "/tmp/mink-debug-status-strip-tests",
            provider: provider,
            workspaceName: "Harbor",
            autoRestoreOnOpen: false
        )
        defer { model.closeWorkspaceTools() }

        let paused = makeIntegrationSession(stage: .paused, stopGeneration: 2)
        mockDebug.emit(.sessionUpdated(paused))
        await settleIntegrationMainActor()

        let pausedCheckpointIDs = Set(
            auditIntegrationView(
                WorkbenchStatusStripView(viewModel: model, style: .checkpoint),
                size: CGSize(width: 1000, height: 24),
                appearance: .darkAqua
            ).compactMap(\.identifier)
        )
        #expect(pausedCheckpointIDs.contains("workbench.status.debug"))

        let pausedLegacyIDs = Set(
            auditIntegrationView(
                WorkbenchStatusStripView(viewModel: model, style: .legacy),
                size: CGSize(width: 1000, height: 24),
                appearance: .darkAqua
            ).compactMap(\.identifier)
        )
        #expect(!pausedLegacyIDs.contains("workbench.status.debug"))
    }
}

extension DesktopAppKitTestSuite {
    /// Needs the shared run loop to itself: it moves keyboard focus in a window.
    @MainActor
    @Suite("Breakpoints list keyboard")
    struct BreakpointsListKeyboardTests {
        @Test("Delete with a Breakpoints row selected deletes the breakpoint, not source text (#1081)",
              arguments: [UInt16(51), UInt16(117)])
        func deleteKeyInBreakpointsList(keyCode: UInt16) async throws {
            AccessibilityAuditHelper.installMainRunLoopGuardIfNeeded()
            let folder = try makeIntegrationFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appendingPathComponent("Program.cs")
            let text = (1...20).map { "var line\($0) = \($0);" }.joined(separator: "\n")
            try text.write(to: url, atomically: true, encoding: .utf8)
            var document = WorkbenchDocument(id: url.path, fileName: url.lastPathComponent)
            document.fileURL = url
            document.editableText = text
            let model = WorkbenchViewModel()
            model.configureWorkspace(solutionTree: [], fileTree: [], documents: [url.path: document])
            model.openDocument(url.path)
            let record = SessionBreakpoint(
                id: "bp-1", kind: .source, canonicalPath: url.path,
                requestedLine: 5, boundLine: nil, functionName: nil, enabled: true,
                condition: nil, hitCountOperator: nil, hitCountValue: nil,
                verificationState: .pending, verificationMessage: nil, sessionId: nil
            )
            let backend = MockDebugBackend()
            backend.setBreakpoints([record])
            model.attachDebugBackend(backend, workspaceRoot: folder.path)
            defer { model.detachDebugBackend() }
            model.debugController.selectToolWindowTab(.breakpoints)
            model.selectBottomPanelTab(.debugTools)
            model.bottomPanelVisible = true

            let hosting = NSHostingView(rootView: WorkbenchView(viewModel: model, usesLiveResponsiveLayout: true)
                .frame(width: 1440, height: 900))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(500))
            // The row's place in the 1440 x 900 workbench, in window coordinates.
            let point = NSPoint(x: 1038, y: 93)

            // The caret starts in the source file.
            let textView = model.editorSession(for: url.path).textView
            model.focusRegion(.editor)
            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: (text as NSString).range(of: "var line14").location, length: 0))

            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )))
            }
            try await Task.sleep(for: .milliseconds(800))
            #expect(model.activeDocument?.cursorLine == 5)
            #expect(window.firstResponder !== textView)

            let characters = keyCode == 51 ? "\u{7F}" : "\u{F728}"
            // The list takes focus a moment after the click, later on a busy machine.
            // A press that arrives before then must not reach the source either.
            for _ in 0..<40 where backend.deleteBreakpointCalls.isEmpty {
                window.sendEvent(try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
                )))
                try await Task.sleep(for: .milliseconds(250))
            }
            #expect(backend.deleteBreakpointCalls == ["bp-1"])
            #expect(textView.string == text)
        }
    }
}
