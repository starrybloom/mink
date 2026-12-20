import Foundation
import MinkFeatures
import MinkRuntime
import Testing

private final class RecordingToolListener: WorkspaceToolEventListener, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(id: UInt64, kind: String, message: String)] = []

    var events: [(id: UInt64, kind: String, message: String)] {
        lock.withLock { stored }
    }

    func onToolEvent(id: UInt64, kind: String, message: String) {
        lock.withLock { stored.append((id: id, kind: kind, message: message)) }
    }
}

@Suite("Live mink_runtime WorkspaceTools contract")
@MainActor
struct LiveWorkspaceToolsContractTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkLiveTools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    @MainActor
    @Test("Settings revocation updates a live workspace even without a visible banner")
    func settingsRevokesOpenWorkspace() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("storage").path
        let live = LiveWorkspaceToolsProvider()
        let instance = live.makeWorkspaceTools(path: root.path, storageDir: storage)
        defer { instance.close() }
        try #require(instance.grant())
        let tools = WorkspaceToolsController(
            workspacePath: root.path, workspaceName: "Example", storageDirectory: storage,
            provider: live, probesAutomatically: false
        )
        defer { tools.close() }
        try #require(await tools.ensureTrustLoaded())
        let entry = try #require(trustedWorkspaces(storageDir: storage).first)
        #expect(revokeWorkspaceTrust(storageDir: storage, entry: entry))
        NotificationCenter.default.post(name: WorkspaceToolsController.trustChanged, object: nil)
        #expect(!tools.isTrusted)
        #expect(trustedWorkspaces(storageDir: storage).isEmpty)
    }

    @Test("Live provider gates starts, keeps trust local to the exact folder, and persists revocation")
    func liveTrustLifecycleAndListenerCallbacks() throws {
        let root = try makeRoot()
        let storage = root.appendingPathComponent("storage", isDirectory: true)
        let appA = root.appendingPathComponent("App", isDirectory: true)
        let appB = root.appendingPathComponent("Other/App", isDirectory: true)
        let sibling = root.appendingPathComponent("Other2", isDirectory: true)
        try FileManager.default.createDirectory(at: appA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(WorkspaceToolsRuntime.defaultProvider != nil)
        let provider = LiveWorkspaceToolsProvider()

        let a = provider.makeWorkspaceTools(path: appA.path, storageDir: storage.path)
        let sameNameSibling = provider.makeWorkspaceTools(path: appB.path, storageDir: storage.path)
        defer {
            a.close()
            sameNameSibling.close()
        }

        #expect(!a.isTrusted())
        #expect(!sameNameSibling.isTrusted())
        let blockedStatus = a.checkTool()
        #expect(blockedStatus.state == "blocked")
        #expect(blockedStatus.message.contains(appA.path))

        // Untrusted start returns 0 and reports the blocked failure to the listener.
        let listener = RecordingToolListener()
        #expect(a.start(action: "build", listener: listener) == 0)
        let blockedEvent = try #require(listener.events.first)
        #expect(blockedEvent.id == 0)
        #expect(blockedEvent.kind == "failure")
        #expect(blockedEvent.message.contains("restricted") || blockedEvent.message.contains("trust"))

        #expect(a.grant())
        #expect(a.isTrusted())
        #expect(!sameNameSibling.isTrusted())
        #expect(provider.makeWorkspaceTools(path: appA.path, storageDir: storage.path).isTrusted())

        let revoked = a.revoke()
        #expect(revoked.persisted && revoked.interrupted.isEmpty)
        #expect(!a.isTrusted())
        #expect(!provider.makeWorkspaceTools(path: appA.path, storageDir: storage.path).isTrusted())
        #expect(sameNameSibling.checkTool().state == "blocked")
    }

    @Test("Check reports C# compiler diagnostics and Build emits the selected assembly through UniFFI")
    func localDotnetBuild() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try "<configuration><packageSources><clear /></packageSources></configuration>".write(
            to: root.appendingPathComponent("NuGet.Config"), atomically: true, encoding: .utf8
        )
        let manifest = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>netstandard2.1</TargetFramework>
            <NuGetAudit>false</NuGetAudit>
          </PropertyGroup>
        </Project>
        """
        let project = root.appendingPathComponent("Example.csproj")
        try manifest.write(to: project, atomically: true, encoding: .utf8)
        try manifest.write(to: root.appendingPathComponent("Other.csproj"), atomically: true, encoding: .utf8)
        let source = root.appendingPathComponent("Example.cs")
        try "class Example { int x = true; }".write(to: source, atomically: true, encoding: .utf8)
        let controller = WorkspaceToolsController(
            workspacePath: root.path,
            selectedPath: project.path,
            workspaceName: "Example",
            storageDirectory: root.appendingPathComponent("storage").path,
            provider: LiveWorkspaceToolsProvider()
        )
        defer { controller.close() }
        var lines: [String] = []
        controller.onOutput = { lines.append($0) }
        await controller.perform(.check)
        await controller.grantPendingTrust()
        if controller.availability.state == .missing {
            #expect(controller.canRetryToolAvailability)
            #expect(controller.operations.isEmpty)
            return
        }
        try #require(controller.availability.isAvailable, "Availability: \(controller.availability.message)")
        try #require(await waitForWorkspaceToolsCondition { controller.operations.first?.state.isTerminal == true }, "Output: \(lines)")
        #expect(controller.operations.first?.state == .failed)
        #expect(lines.contains { $0.contains("CS0029") }, "Output: \(lines)")
        try "class Example {}".write(to: source, atomically: true, encoding: .utf8)
        await controller.perform(.build)
        try #require(await waitForWorkspaceToolsCondition { controller.operations.last?.state.isTerminal == true }, "Output: \(lines)")
        #expect(controller.operations.last?.state == .succeeded, "Output: \(lines)")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("bin/Debug/netstandard2.1/Example.dll").path))
        let pin = root.appendingPathComponent("global.json")
        try #"{"sdk":{"version":"99.0.100","rollForward":"disable"}}"#.write(
            to: pin, atomically: true, encoding: .utf8
        )
        await controller.refreshToolAvailability()
        #expect(controller.availability.state == .incompatible)
        #expect(controller.availability.message.contains("99.0.100"))
        try FileManager.default.removeItem(at: pin)
        await controller.retryToolAvailability()
        #expect(controller.availability.isAvailable)
        #expect(controller.operations.count == 2)
        controller.close()
        await controller.waitForClose()
    }
}
