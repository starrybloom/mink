import Foundation
@testable import MinkFeatures
import Testing

@Suite("Live .NET build, restore, and run integration (#92–#99)")
@MainActor
struct BuildRunLiveIntegrationTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkBuildRunLive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    private func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeWorkspace() throws -> (
        root: URL,
        solution: URL,
        appProject: URL,
        coreProject: URL,
        program: URL
    ) {
        let root = try makeRoot()
        try write(
            "<configuration><packageSources><clear /></packageSources></configuration>",
            to: root.appendingPathComponent("NuGet.Config")
        )
        let solution = root.appendingPathComponent("Harbor.sln")
        try write("""
        Microsoft Visual Studio Solution File, Format Version 12.00
        Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.App", "Harbor.App/Harbor.App.csproj", "{11111111-1111-1111-1111-111111111111}"
        EndProject
        Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.Core", "Harbor.Core/Harbor.Core.csproj", "{22222222-2222-2222-2222-222222222222}"
        EndProject
        Global
        EndGlobal
        """, to: solution)

        let appProject = root.appendingPathComponent("Harbor.App/Harbor.App.csproj")
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>net9.0</TargetFramework>
            <ImplicitUsings>enable</ImplicitUsings>
            <Nullable>enable</Nullable>
            <NuGetAudit>false</NuGetAudit>
          </PropertyGroup>
        </Project>
        """, to: appProject)

        let program = root.appendingPathComponent("Harbor.App/Program.cs")
        try write("class Program { static int Main() { int x = true; return 0; } }", to: program)

        try write("""
        {
          "profiles": {
            "Development": {
              "commandName": "Project",
              "applicationUrl": "http://localhost:5080",
              "commandLineArgs": "--marker \\"local dev\\" \\"\\"",
              "environmentVariables": {
                "HARBOR_API_KEY": "super-secret-value-123",
                "ASPNETCORE_ENVIRONMENT": "Development"
              }
            },
            "Staging": {
              "commandName": "Project",
              "commandLineArgs": "--env Staging",
              "environmentVariables": {
                "ASPNETCORE_ENVIRONMENT": "Staging"
              }
            },
            "Broken": {
              "commandName": "Project",
              "environmentVariables": {
                "ASPNETCORE_ENVIRONMENT": 123
              }
            }
          }
        }
        """, to: root.appendingPathComponent("Harbor.App/Properties/launchSettings.json"))

        let coreProject = root.appendingPathComponent("Harbor.Core/Harbor.Core.csproj")
        try write("""
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net9.0</TargetFramework>
            <NuGetAudit>false</NuGetAudit>
          </PropertyGroup>
        </Project>
        """, to: coreProject)
        try write("public class Customer {}", to: root.appendingPathComponent("Harbor.Core/Customer.cs"))

        return (root, solution, appProject, coreProject, program)
    }

    private func waitForOperation(
        _ kind: BuildRunOperationKind,
        in controller: BuildRunController,
        timeout: Duration = .seconds(120)
    ) async -> BuildRunOperation? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let operation = controller.operations.first(where: { $0.kind == kind }),
               operation.state.isTerminal {
                return operation
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return controller.operations.first(where: { $0.kind == kind && $0.state.isTerminal })
    }

    @Test("Offline discovery, profiles, dirty guard, restore, build problems, clean rebuild, and run over UniFFI")
    func liveEndToEndBuildRestoreRun() async throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let storage = workspace.root.appendingPathComponent("storage", isDirectory: true).path

        let provider = LiveWorkspaceToolsProvider()
        let tools = WorkspaceToolsController(
            workspacePath: workspace.root.path,
            selectedPath: workspace.solution.path,
            workspaceName: "Harbor",
            storageDirectory: storage,
            provider: provider,
            probesAutomatically: false
        )
        defer { tools.close() }
        let backend = try #require(tools.makeBuildRunBackend())
        #expect(backend is LiveBuildRunBackend)
        let controller = BuildRunController(
            workspacePath: workspace.root.path,
            backend: backend,
            workspaceTools: tools
        )
        defer { controller.close() }
        tools.onTrustChange = { [weak controller] in
            controller?.workspaceTrustDidChange()
        }
        tools.onTrustPromptDismissed = { [weak controller] in
            controller?.cancelPendingActionAfterTrust()
        }
        _ = await tools.ensureTrustLoaded()
        #expect(!tools.isTrusted)

        // Offline target discovery must never trigger a restore.
        await controller.loadTargets()
        #expect(controller.targets.contains { $0.kind == .solution && $0.name == "Harbor.sln" })
        #expect(controller.targets.contains { $0.name == "Harbor.App" && $0.isRunnable })
        #expect(controller.targets.contains { $0.name == "Harbor.Core" && !$0.isRunnable })
        #expect(controller.selectedTarget?.name == "Harbor.App")
        #expect(controller.selection?.configuration == .debug)
        #expect(controller.selection?.framework == "net9.0")
        #expect(controller.operations.isEmpty)
        #expect(controller.toolbarStatus == .ready)

        // Launch profiles are read offline, keep distinct settings, and mask secrets.
        let profiles = try #require(controller.launchProfilesReport)
        #expect(profiles.settingsFileExists)
        #expect(profiles.profiles.map(\.name) == ["Development", "Staging", "Broken"])
        #expect(controller.selectedProfileName == "Development")
        #expect(controller.malformedProfileError == nil)
        let development = try #require(controller.selectedProfile)
        #expect(development.args.contains("local dev"))
        #expect(development.args.contains(""))
        let secret = try #require(development.environment.first(where: { $0.key == "HARBOR_API_KEY" }))
        #expect(secret.isMasked)
        #expect(!secret.displayValue.contains("super-secret-value-123"))
        #expect(development.maskedEnvCount == 1)
        #expect(development.detail.contains("http://localhost:5080"))

        controller.selectLaunchProfile("Staging")
        let staging = try #require(controller.selectedProfile)
        #expect(staging.args == ["--env", "Staging"])
        #expect(staging.rawCommandLineArgs != development.rawCommandLineArgs)
        controller.selectLaunchProfile("Development")

        // Malformed profile blocks Run without prompting trust or launching.
        controller.selectLaunchProfile("Broken")
        #expect(controller.malformedProfileError?.profileName == "Broken")
        #expect(controller.malformedProfileError?.fieldPath == "profiles.Broken.environmentVariables")
        #expect(!controller.canRunSelectedTarget)
        #expect(controller.runUnavailableReason == "Launch profile is invalid")
        controller.requestRun()
        #expect(controller.isLaunchProfilePopoverOpen)
        #expect(controller.operations.isEmpty)
        #expect(tools.pendingTrustRequest == nil)
        #expect(controller.saveGuardState == nil)
        controller.selectLaunchProfile("Development")
        #expect(controller.malformedProfileError == nil)

        // Untrusted explicit Restore prompts trust, then resumes the guarded flow.
        // Dirty workspace file prompts save; untitled and external files are ignored.
        var dirtyDocuments: [BuildRunDirtyDocument] = [
            BuildRunDirtyDocument(
                id: "dirty-program",
                path: workspace.program.path,
                displayName: "Program.cs",
                relativeDetail: "Harbor.App · unsaved changes",
                isUntitled: false
            ),
            BuildRunDirtyDocument(
                id: "untitled.1",
                path: nil,
                displayName: "Untitled.cs",
                relativeDetail: "unsaved changes",
                isUntitled: true
            ),
            BuildRunDirtyDocument(
                id: "external",
                path: "/tmp/MinkBuildRunOutside-\(UUID().uuidString).cs",
                displayName: "Outside.cs",
                relativeDetail: "unsaved changes",
                isUntitled: false
            ),
        ]
        controller.dirtyDocumentsProvider = { dirtyDocuments }

        controller.requestRestore()
        #expect(tools.pendingTrustRequest != nil)
        #expect(controller.saveGuardState == nil)
        #expect(controller.operations.isEmpty)
        await tools.grantPendingTrust()
        #expect(tools.isTrusted)
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(15)) {
            controller.saveGuardState != nil
        })
        let guardState = try #require(controller.saveGuardState)
        guard case let .confirm(action, affectedFiles, _, _) = guardState else {
            Issue.record("Expected confirm save guard, got \(guardState)")
            return
        }
        #expect(action == .restore)
        #expect(affectedFiles.map(\.displayName) == ["Program.cs"])
        #expect(controller.lastUnsavedResolution?.ignoredUntitledCount == 1)
        #expect(controller.lastUnsavedResolution?.ignoredExternalCount == 1)
        #expect(controller.operations.isEmpty)

        var savedPaths: [String] = []
        controller.saveDocumentHandler = { path in
            savedPaths.append(path)
            return .saved
        }
        await controller.confirmSaveAffectedAndContinue()
        #expect(savedPaths.count == 1)
        #expect(DiagnosticTargetIdentity.pathsMatch(savedPaths.first, workspace.program.path))
        #expect(controller.saveGuardState == nil)

        // Explicit restore succeeds and never builds binaries.
        let restoreOperation = try #require(await waitForOperation(.restore, in: controller))
        #expect(restoreOperation.state == .succeeded, "\(restoreOperation.summaryMessage)")
        #expect(!FileManager.default.fileExists(
            atPath: workspace.root.appendingPathComponent("Harbor.App/bin").path
        ))

        // Broken build parses structured diagnostics over the EventBus.
        dirtyDocuments = []
        var updates: [BuildRunProblemsUpdate] = []
        controller.onBuildProblemsUpdated = { updates.append($0) }
        controller.requestBuild()
        let failedBuild = try #require(await waitForOperation(.build, in: controller))
        #expect(failedBuild.state == .failed, "\(failedBuild.summaryMessage)")
        #expect(controller.toolbarStatus == .buildFailed)
        let failedFinal = try #require(updates.last(where: { $0.isFinal }))
        #expect(DiagnosticTargetIdentity.pathsMatch(failedFinal.targetPath, workspace.appProject.path))
        #expect(failedFinal.framework == "net9.0")
        #expect(failedFinal.targetDisplay == "Harbor.App · net9.0")
        #expect(failedFinal.diagnostics.contains { $0.code == "CS0029" && $0.severity == .error })
        let diagnostic = try #require(failedFinal.diagnostics.first(where: { $0.code == "CS0029" }))
        #expect(diagnostic.fileName == "Program.cs")
        #expect(diagnostic.targetDisplay == "Harbor.App · net9.0")

        // Fix the source; clean rebuild clears the obsolete Build rows and surfaces the notice.
        try write("""
        using System;
        class Program {
          static int Main(string[] args) {
            Console.WriteLine("hello-from-app");
            Console.WriteLine("args=" + string.Join("|", args));
            return 0;
          }
        }
        """, to: workspace.program)
        controller.requestBuild()
        let succeededBuild = try #require(await waitForOperation(.build, in: controller))
        #expect(succeededBuild.state == .succeeded, "\(succeededBuild.summaryMessage)")
        let cleanFinal = try #require(updates.last(where: { $0.isFinal }))
        #expect(cleanFinal.diagnostics.isEmpty)
        #expect(cleanFinal.clearedPreviousCount >= 1)
        let notice = try #require(controller.lastClearedBuildRowsNotice)
        #expect(notice.targetDisplay == "Harbor.App · net9.0")
        #expect(notice.clearedCount >= 1)
        #expect(notice.message.contains("Clean rebuild of Harbor.App · net9.0 cleared"))
        #expect(controller.toolbarStatus == .ready)

        // Run with the selected profile, capture output, and settle once with exit code 0.
        controller.requestRun()
        let runOperation = try #require(await waitForOperation(.run, in: controller, timeout: .seconds(60)))
        let runTranscript = try #require(controller.transcriptsByOperationID[runOperation.id])
        #expect(runOperation.state == .exited, "\(runOperation.summaryMessage)\n\(runTranscript.lines.map(\.text))")
        #expect(runOperation.exitCode == 0)
        #expect(runOperation.capturedProfileName == "Development")
        #expect(runTranscript.lines.contains { $0.text.contains("hello-from-app") })
        #expect(runTranscript.lines.contains { $0.text.contains("args=--marker|local dev|") })
        #expect(runTranscript.finalOutcome?.contains("Process exited with code 0") == true)
        #expect(!runTranscript.lines.contains { $0.text.contains("super-secret-value-123") })
        #expect(controller.toolbarStatus == .runEnded)
        #expect(controller.canRunSelectedTarget)
    }

    @Test("Opening a trusted solution auto-restores and Run ensures restore, build, and run on a fresh project")
    func liveAutoRestoreAndRunPipeline() async throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try write("""
        using System;
        class Program {
          static int Main() {
            Console.WriteLine("pipeline-ran-ok");
            return 0;
          }
        }
        """, to: workspace.program)
        let storage = workspace.root.appendingPathComponent("storage", isDirectory: true).path

        let provider = LiveWorkspaceToolsProvider()
        let tools = WorkspaceToolsController(
            workspacePath: workspace.root.path,
            selectedPath: workspace.solution.path,
            workspaceName: "Harbor",
            storageDirectory: storage,
            provider: provider,
            probesAutomatically: false
        )
        defer { tools.close() }
        // Grant trust before loading targets to mirror reopening a trusted solution.
        tools.requestWorkspaceTrust()
        await tools.grantPendingTrust()
        #expect(tools.isTrusted)

        let backend = try #require(tools.makeBuildRunBackend())
        let controller = BuildRunController(
            workspacePath: workspace.root.path,
            backend: backend,
            workspaceTools: tools,
            autoRestoreOnOpen: true
        )
        defer { controller.close() }

        await controller.loadTargets()
        let restoreOp = try #require(await waitForOperation(.restore, in: controller))
        #expect(restoreOp.state == .succeeded, "\(restoreOp.summaryMessage)")
        #expect(!FileManager.default.fileExists(
            atPath: workspace.root.appendingPathComponent("Harbor.App/bin").path
        ))

        controller.requestRun()
        let runOp = try #require(await waitForOperation(.run, in: controller, timeout: .seconds(120)))
        #expect(runOp.state == .exited, "\(runOp.summaryMessage)")
        #expect(runOp.exitCode == 0)
        let buildOps = controller.operations.filter { $0.kind == .build }
        #expect(buildOps.contains { $0.state == .succeeded })
        let runTranscript = try #require(controller.transcriptsByOperationID[runOp.id])
        #expect(runTranscript.lines.contains { $0.text.contains("pipeline-ran-ok") })
    }
}
