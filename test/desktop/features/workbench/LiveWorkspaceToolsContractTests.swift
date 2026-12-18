import Foundation
import MinkFeatures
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

    @Test("A trusted local crate reports real Cargo progress and completion through UniFFI")
    func localCargoCheck() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = """
        [package]
        name = "mink_tool_smoke"
        version = "0.1.0"
        edition = "2024"
        [lib]
        path = "lib.rs"
        """
        try manifest.write(to: root.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        try "pub fn example() {}".write(to: root.appendingPathComponent("lib.rs"), atomically: true, encoding: .utf8)
        let controller = WorkspaceToolsController(
            workspacePath: root.path,
            workspaceName: "Local crate",
            storageDirectory: root.appendingPathComponent("storage").path,
            provider: LiveWorkspaceToolsProvider()
        )
        defer { controller.close() }
        var lines: [String] = []
        controller.onOutput = { lines.append($0) }
        await controller.perform(.check)
        await controller.grantPendingTrust()
        try #require(controller.availability.isAvailable, "Availability: \(controller.availability.message)")
        #expect(await waitForWorkspaceToolsCondition { controller.operations.first?.state.isTerminal == true })
        #expect(controller.operations.first?.state == .succeeded, "Output: \(lines)")
        #expect(lines.contains { $0.contains("Checking mink_tool_smoke") })
        controller.close()
        await controller.waitForClose()
    }
}
