import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import MinkShell
import SwiftUI
import Testing

@Suite("Workspace trust and tool shell integration (#26–#29)")
@MainActor
struct WorkspaceToolsIntegrationTests {
    private let largeVisibleFrame = CGRect(x: 0, y: 0, width: 2200, height: 1400)

    private func makeDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkWorkspaceTools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    private func makeState(
        provider: FakeWorkspaceToolsProvider,
        storage: String
    ) -> DesktopShellState {
        let suiteName = "MinkWorkspaceToolsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return DesktopShellState(
            pickerService: MockWorkspacePickerService(),
            visibleFrameProvider: { largeVisibleFrame },
            fileAccessChecker: { _ in .accessible },
            openingMode: .asynchronous,
            sessionStore: WorkspaceSessionStore(defaults: defaults),
            workspaceToolsProvider: provider,
            workspaceToolsStorageDirectory: storage
        )
    }

    private func createWorkspaceFolder(named name: String) throws -> URL {
        let root = try makeDirectory()
        try "class Program {}\n".write(
            to: root.appendingPathComponent("Program.cs"),
            atomically: true,
            encoding: .utf8
        )
        try #"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net10.0</TargetFramework></PropertyGroup></Project>"#.write(
            to: root.appendingPathComponent("\(name).csproj"),
            atomically: true,
            encoding: .utf8
        )
        return root
    }

    @Test("Home reviews the exact project or solution before starting tools")
    func fileWorkspaceTrustScope() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeWorkspaceToolsProvider()
        let state = makeState(provider: provider, storage: root.path)
        defer { state.closeWorkspace() }
        for ext in ["csproj", "sln"] {
            let file = root.appendingPathComponent("Example." + ext)
            let content = ext == "sln" ? "Microsoft Visual Studio Solution File, Format Version 12.00\nGlobal\nEndGlobal\n" : "<Project />"
            try content.write(to: file, atomically: true, encoding: .utf8)
            try #require(await state.openWorkspaceAsync(at: file.path, kind: ext == "sln" ? .solution : .project))
            let tools = try #require(state.workbenchViewModel.workspaceTools)
            #expect(tools.pendingTrustRequest?.path == file.path)
            #expect(tools.pendingTrustRequest?.confirmTitle == "Trust and Open")
            #expect(tools.pendingTrustRequest?.message.contains("Settings") == true)
            tools.dismissTrustPrompt()
            #expect(tools.pendingTrustRequest == nil)
            #expect(!tools.isTrusted)
            #expect(provider.makeCallPaths.filter { $0 == file.path }.count == 1)
            #expect(state.workbenchViewModel.workspaceLocationPath == file.path)
            state.closeWorkspace()
        }
    }

    @Test("Opening a workspace starts restricted, exposes Build and Check, and prompts with the exact folder")
    func openingWorkspaceStartsRestrictedAndPromptsForExactFolder() async throws {
        let folder = try createWorkspaceFolder(named: "mink-tools-demo")
        defer { try? FileManager.default.removeItem(at: folder) }
        let provider = FakeWorkspaceToolsProvider()
        let state = makeState(provider: provider, storage: "/tmp/mink-shell-storage")
        defer { state.closeWorkspace() }

        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        #expect(state.surface == .workbench)
        let model = state.workbenchViewModel
        let tools = try #require(model.workspaceTools)
        #expect(tools.workspacePath == folder.standardizedFileURL.path)
        #expect(tools.storageDirectory == "/tmp/mink-shell-storage")
        #expect(await tools.ensureTrustLoaded() == false)
        #expect(!tools.isTrusted)

        let instance = try #require(provider.instance(for: folder.standardizedFileURL.path))
        // Targetless folder workspaces still expose real Build and Check actions.
        #expect(state.commandAvailability.canBuild)
        #expect(state.commandAvailability.canCheck)
        #expect(state.commandAvailability.canRun == false)
        #expect(instance.checkToolCalls == 0)

        // Triggering Build from the toolbar/view model prompts and starts nothing.
        model.triggerBuild()
        #expect(await waitForWorkspaceToolsCondition { tools.pendingTrustRequest != nil })
        #expect(tools.pendingTrustRequest?.path == folder.standardizedFileURL.path)
        #expect(tools.pendingTrustRequest?.scope == .action(.build))
        #expect(instance.startCalls.isEmpty)
        #expect(instance.checkToolCalls == 0)

        // Escape dismisses the window-owned trust prompt and starts nothing.
        #expect(state.handleEscape())
        #expect(tools.pendingTrustRequest == nil)
        #expect(instance.startCalls.isEmpty)

        // Check from the command surface names Check specifically.
        state.check()
        #expect(await waitForWorkspaceToolsCondition { tools.pendingTrustRequest != nil })
        #expect(tools.pendingTrustRequest?.scope == .action(.check))
        #expect(tools.pendingTrustRequest?.path == folder.standardizedFileURL.path)
        #expect(instance.startCalls.isEmpty)
        state.workbenchViewModel.workspaceTools?.dismissTrustPrompt()
        #expect(tools.pendingTrustRequest == nil)
    }

    @Test("Revoking trust keeps open edits savable, reports interrupted operations, and reopening stays restricted")
    func revokePreservesOpenEditsAndReopenStaysRestricted() async throws {
        let folder = try createWorkspaceFolder(named: "mink-revoke-demo")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FakeWorkspaceTrustStore()
        let provider = FakeWorkspaceToolsProvider(trustStore: store)
        let state = makeState(provider: provider, storage: "/tmp/mink-shell-storage")
        defer { state.closeWorkspace() }

        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        let tools = try #require(state.workbenchViewModel.workspaceTools)
        let instance = try #require(provider.instance(for: folder.standardizedFileURL.path))
        instance.setRevokeResult(["build"])
        instance.setNextStatus(.available)

        // Grant trust through the explicit prompt and start real work.
        await tools.perform(.build)
        await tools.grantPendingTrust()
        #expect(tools.isTrusted)
        #expect(instance.startedActions == ["build"])
        let operationID = try #require(tools.operations.first?.id)

        // Open a real file from the workspace and edit it without saving.
        let sourceModel = state.workbenchViewModel
        let fileNode = try #require(
            sourceModel.fileTree.first?.children.first { $0.name == "Program.cs" }
                ?? sourceModel.solutionTree.first?.children.first { $0.name == "Program.cs" }
        )
        let documentID = try #require(fileNode.documentId)
        sourceModel.openDocument(documentID)
        #expect(await waitForWorkspaceToolsCondition {
            sourceModel.documents[documentID]?.editableText != nil
        })
        let loadedDocument = try #require(sourceModel.documents[documentID])
        let original = try #require(loadedDocument.editableText)
        let edited = original + "// unsaved edit\n"
        sourceModel.editDocument(documentID, text: edited)
        #expect(sourceModel.documents[documentID]?.isDirty == true)

        // Revoking trust preserves the open document and its unsaved text.
        await tools.revokeTrust()
        #expect(!tools.isTrusted)
        #expect(tools.revocationNotice?.interruptedActions == ["Build"])
        #expect(tools.revocationNotice?.message.contains("Build") == true)
        #expect(tools.revocationNotice?.message.contains("documents") == true)
        #expect(sourceModel.documents[documentID]?.editableText == edited)
        #expect(sourceModel.documents[documentID]?.isDirty == true)
        #expect(tools.operations.first(where: { $0.id == operationID })?.state == .cancelled)
        #expect(tools.operations.first(where: { $0.id == operationID })?.wasInterruptedByRevocation == true)

        // The edit remains savable after revocation.
        #expect(state.saveActiveDocument())
        let expectedText = edited
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(4)) {
            let text = try? String(contentsOf: fileNodeURL(folder: folder), encoding: .utf8)
            return text == expectedText && sourceModel.documents[documentID]?.isDirty == false
        })

        // Reopening the exact same workspace keeps the restriction until an explicit grant.
        state.closeWorkspace()
        #expect(await waitForWorkspaceToolsCondition { instance.closeCalls >= 1 })
        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        let reopened = try #require(state.workbenchViewModel.workspaceTools)
        #expect(await reopened.ensureTrustLoaded() == false)
        #expect(!reopened.isTrusted)
        #expect(reopened.availability.state == .blocked)
        let reopenedInstance = try #require(provider.instance(for: folder.standardizedFileURL.path))
        #expect(reopenedInstance.checkToolCalls == 1, "Only the originally trusted session probed .NET SDK")
        reopenedInstance.setNextStatus(.available)
        state.workbenchViewModel.triggerBuild()
        #expect(await waitForWorkspaceToolsCondition { reopened.pendingTrustRequest != nil })
        #expect(reopenedInstance.startedActions == ["build"])
    }

    private func fileNodeURL(folder: URL) -> URL {
        folder.appendingPathComponent("Program.cs")
    }

    @Test("Closing or switching workspaces closes owned tools and ignores late output")
    func closingAndSwitchingWorkspacesClosesOwnedTools() async throws {
        let folderA = try createWorkspaceFolder(named: "mink-close-a")
        let folderB = try createWorkspaceFolder(named: "mink-switch-b")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }
        let store = FakeWorkspaceTrustStore(trustedPaths: [
            folderA.standardizedFileURL.path,
            folderB.standardizedFileURL.path,
        ])
        let provider = FakeWorkspaceToolsProvider(trustStore: store)
        let state = makeState(provider: provider, storage: "/tmp/mink-shell-storage")
        defer { state.closeWorkspace() }

        #expect(await state.openWorkspaceAsync(at: folderA.path, kind: .folder))
        let toolsA = try #require(state.workbenchViewModel.workspaceTools)
        let instanceA = try #require(provider.instance(for: folderA.standardizedFileURL.path))
        instanceA.setNextStatus(.available)
        await toolsA.perform(.build)
        #expect(toolsA.operations.count == 1)
        let opID = toolsA.operations[0].id

        // Switching to B tears down A's tools before installing B.
        #expect(await state.openWorkspaceAsync(at: folderB.path, kind: .folder))
        #expect(await waitForWorkspaceToolsCondition { instanceA.closeCalls == 1 })
        #expect(instanceA.closeOnMainThread.allSatisfy { !$0 })
        #expect(toolsA.isClosed)
        let operationsAfterClose = toolsA.operations
        instanceA.emit(id: opID, kind: "success", message: "late output from A")
        let toolsB = try #require(state.workbenchViewModel.workspaceTools)
        #expect(toolsB.workspacePath == folderB.standardizedFileURL.path)
        #expect(toolsB !== toolsA)
        let instanceB = try #require(provider.instance(for: folderB.standardizedFileURL.path))
        #expect(instanceA.startedActions == ["build"])
        #expect(instanceB.startedActions.isEmpty)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(toolsA.operations == operationsAfterClose)

        // Close Workspace returns Home and closes B's tools.
        state.closeWorkspace()
        #expect(state.surface == .home)
        #expect(state.workbenchViewModel.workspaceTools == nil)
        #expect(await waitForWorkspaceToolsCondition { instanceB.closeCalls == 1 })
        #expect(provider.makeCallPaths == [
            folderA.standardizedFileURL.path,
            folderB.standardizedFileURL.path,
        ])
    }

    @Test("An installed tool refreshes through Retry without relaunching and never installs anything")
    func retryAvailabilityRefreshesStatus() async throws {
        let folder = try createWorkspaceFolder(named: "mink-retry-demo")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FakeWorkspaceTrustStore(trustedPaths: [folder.standardizedFileURL.path])
        let provider = FakeWorkspaceToolsProvider(trustStore: store)
        let state = makeState(provider: provider, storage: "/tmp/mink-shell-storage")
        defer { state.closeWorkspace() }

        #expect(await state.openWorkspaceAsync(at: folder.path, kind: .folder))
        let tools = try #require(state.workbenchViewModel.workspaceTools)
        let instance = try #require(provider.instance(for: folder.standardizedFileURL.path))
        instance.setNextStatus(.missing)
        _ = await tools.ensureTrustLoaded()
        await tools.refreshToolAvailability()
        #expect(tools.availability.state == .missing)
        #expect(tools.availability.message.contains("dotnet.microsoft.com/download"))

        // Building with a missing tool shows the recovery message and starts nothing.
        state.build()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(instance.startCalls.isEmpty)
        #expect(tools.availability.state == .missing)

        // After installation, Retry refreshes only the capability status.
        instance.setNextStatus(.available)
        let callsBefore = instance.checkToolCalls
        await tools.retryToolAvailability()
        #expect(instance.checkToolCalls == callsBefore + 1)
        #expect(tools.availability.state == .available)
        #expect(instance.grantCalls == 0)
        #expect(instance.startCalls.isEmpty)

        state.build()
        #expect(await waitForWorkspaceToolsCondition { tools.operations.count == 1 })
        #expect(instance.startCalls == ["build"])
        #expect(instance.checkToolOnMainThread.allSatisfy { !$0 })
    }
}
