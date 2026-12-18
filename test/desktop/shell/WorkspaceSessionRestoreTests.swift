import Foundation
import MinkFeatures
import MinkShell
import Testing

@MainActor
@Suite("Workspace editor session restoration (#23)")
struct WorkspaceSessionRestoreTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkSession-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url)
    }

    private func state(defaults: UserDefaults) -> DesktopShellState {
        DesktopShellState(
            homeViewModel: HomeViewModel(pinStore: UserDefaultsHomePinStore(defaults: defaults)),
            openingMode: .asynchronous,
            history: WorkspaceHistory(defaults: defaults),
            preferences: DesktopPreferencesStore(defaults: defaults),
            sessionStore: WorkspaceSessionStore(defaults: defaults),
            workspaceLoader: FileSystemWorkspaceLoader()
        )
    }

    private func open(_ model: WorkbenchViewModel, _ id: String) async {
        model.openDocument(id)
        await model.pendingDocumentLoad?.value
    }

    private func settle(_ model: WorkbenchViewModel) async {
        for _ in 0..<1000 {
            if let task = model.pendingDocumentLoad {
                await task.value
            }
            if !model.isRestoringSession && model.pendingDocumentLoad == nil {
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("Two workspaces restore their own tab order, active tab and selections")
    func independentWorkspaces() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = try fixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let a = root.appendingPathComponent("Alpha", isDirectory: true)
        let b = root.appendingPathComponent("Beta", isDirectory: true)
        let contents = "first line\nsecond line\nthird line\n"
        for folder in [a, b] {
            for name in ["One.swift", "Two.swift", "Three.swift"] {
                try write(contents, to: folder.appendingPathComponent(name))
            }
        }

        let shell = state(defaults: defaults)
        #expect(await shell.openWorkspaceAsync(at: a.path, kind: .folder))
        let model = shell.workbenchViewModel
        for id in ["file.One.swift", "file.Two.swift", "file.Three.swift"] {
            await open(model, id)
        }
        #expect(model.applyTabOrder(["file.Two.swift", "file.One.swift", "file.Three.swift"]))
        model.updateCursor(line: 2, column: 3, for: "file.One.swift")
        model.updateSelection(NSRange(location: 6, length: 4), for: "file.Two.swift")
        model.updateCursor(line: 3, column: 2, for: "file.Three.swift")
        model.activateDocument("file.Two.swift")

        #expect(await shell.openWorkspaceAsync(at: b.path, kind: .folder))
        await open(model, "file.Three.swift")
        await open(model, "file.One.swift")
        model.updateCursor(line: 3, column: 4, for: "file.One.swift")
        model.activateDocument("file.One.swift")

        // Reopening Alpha restores Alpha, not the more recent Beta workspace.
        #expect(await shell.openWorkspaceAsync(at: a.path, kind: .folder))
        await settle(model)
        #expect(model.openDocumentIds == ["file.Two.swift", "file.One.swift", "file.Three.swift"])
        #expect(model.activeDocumentId == "file.Two.swift")
        #expect(model.documents["file.One.swift"]?.cursorLine == 2)
        #expect(model.documents["file.One.swift"]?.cursorColumn == 3)
        #expect(model.documents["file.Two.swift"]?.selection == WorkbenchSelection(location: 6, length: 4))
        #expect(model.documents["file.Three.swift"]?.cursorLine == 3)
        #expect(model.documents["file.Three.swift"]?.cursorColumn == 2)
        #expect(model.documents["file.Two.swift"]?.editableText?.hasPrefix("first line") == true)

        // Beta keeps its own order, active tab and caret.
        #expect(await shell.openWorkspaceAsync(at: b.path, kind: .folder))
        await settle(model)
        #expect(model.openDocumentIds == ["file.Three.swift", "file.One.swift"])
        #expect(model.activeDocumentId == "file.One.swift")
        #expect(model.documents["file.One.swift"]?.cursorLine == 3)
        #expect(model.documents["file.One.swift"]?.cursorColumn == 4)
    }

    @Test("Missing files are reported without blocking the remaining tabs")
    func missingFileReported() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = try fixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let contents = "first\nsecond\nthird\n"
        for name in ["Alpha.swift", "Gone.swift", "Omega.swift"] {
            try write(contents, to: root.appendingPathComponent(name))
        }
        let shell = state(defaults: defaults)
        #expect(await shell.openWorkspaceAsync(at: root.path, kind: .folder))
        let model = shell.workbenchViewModel
        for id in ["file.Alpha.swift", "file.Gone.swift", "file.Omega.swift"] {
            await open(model, id)
        }
        model.updateCursor(line: 2, column: 4, for: "file.Omega.swift")
        model.activateDocument("file.Omega.swift")
        shell.closeWorkspace()
        #expect(shell.surface == .home)

        try FileManager.default.removeItem(at: root.appendingPathComponent("Gone.swift"))
        #expect(await shell.openWorkspaceAsync(at: root.path, kind: .folder))
        await settle(model)
        #expect(model.openDocumentIds == ["file.Alpha.swift", "file.Omega.swift"])
        #expect(model.activeDocumentId == "file.Omega.swift")
        #expect(model.documents["file.Omega.swift"]?.cursorLine == 2)
        #expect(model.documents["file.Omega.swift"]?.cursorColumn == 4)
        #expect(model.sessionRestoreIssues.map(\.fileName) == ["Gone.swift"])
        #expect(model.documents["file.Gone.swift"] == nil)
    }

    @Test("Shorter files clamp saved caret and selection positions to valid text")
    func clampsSavedPositions() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = try fixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try write("first line\nsecond line\nthird line\n", to: root.appendingPathComponent("Cursor.swift"))
        try write("first line\nsecond line\nthird line\n", to: root.appendingPathComponent("Selection.swift"))
        let shell = state(defaults: defaults)
        #expect(await shell.openWorkspaceAsync(at: root.path, kind: .folder))
        let model = shell.workbenchViewModel
        for id in ["file.Cursor.swift", "file.Selection.swift"] {
            await open(model, id)
        }
        model.updateCursor(line: 9, column: 99, for: "file.Cursor.swift")
        model.updateSelection(NSRange(location: 1000, length: 50), for: "file.Selection.swift")
        model.activateDocument("file.Selection.swift")
        shell.closeWorkspace()

        try write("hi\nthere", to: root.appendingPathComponent("Cursor.swift"))
        try write("ok\n", to: root.appendingPathComponent("Selection.swift"))
        #expect(await shell.openWorkspaceAsync(at: root.path, kind: .folder))
        await settle(model)
        #expect(model.openDocumentIds == ["file.Cursor.swift", "file.Selection.swift"])
        let cursorDocument = try #require(model.documents["file.Cursor.swift"])
        #expect(cursorDocument.cursorLine == 2)
        #expect(cursorDocument.cursorColumn == 6)
        let selectionDocument = try #require(model.documents["file.Selection.swift"])
        #expect(selectionDocument.selection == WorkbenchSelection(location: 3, length: 0))
        #expect(model.activeDocumentId == "file.Selection.swift")
    }

    @Test("Synchronous workspaces restore saved tabs and positions without a pending load")
    func synchronousRestore() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = try fixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try write("alpha\nbeta\ngamma\n", to: root.appendingPathComponent("One.swift"))
        try write("delta\nepsilon\n", to: root.appendingPathComponent("Two.swift"))
        let store = WorkspaceSessionStore(defaults: defaults)
        let shell = DesktopShellState(
            openingMode: .synchronousFixture,
            sessionStore: store,
            workspaceLoader: FileSystemWorkspaceLoader()
        )
        shell.openWorkspace(at: root.path, kind: .folder)
        let model = shell.workbenchViewModel
        model.openDocument("file.One.swift")
        model.openDocument("file.Two.swift")
        model.applyTabOrder(["file.Two.swift", "file.One.swift"])
        model.updateSelection(NSRange(location: 2, length: 3), for: "file.One.swift")
        model.updateCursor(line: 2, column: 2, for: "file.Two.swift")
        model.activateDocument("file.One.swift")
        shell.closeWorkspace()

        shell.openWorkspace(at: root.path, kind: .folder)
        #expect(model.openDocumentIds == ["file.Two.swift", "file.One.swift"])
        #expect(model.activeDocumentId == "file.One.swift")
        #expect(model.documents["file.One.swift"]?.selection == WorkbenchSelection(location: 2, length: 3))
        #expect(model.documents["file.Two.swift"]?.cursorLine == 2)
        #expect(model.documents["file.Two.swift"]?.cursorColumn == 2)
        #expect(!model.isRestoringSession)
        #expect(model.pendingDocumentLoad == nil)
    }

    @Test("Nested files restore before their parent folder expands")
    func nestedRestore() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = try fixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let file = root.appendingPathComponent("Sources/Test.swift")
        try write("nested", to: file)
        WorkspaceSessionStore(defaults: defaults).save(
            WorkspaceSessionSnapshot(tabs: [.init(documentID: "file.Sources/Test.swift", path: file.path)]),
            for: root.path)
        let shell = state(defaults: defaults)
        #expect(await shell.openWorkspaceAsync(at: root.path, kind: .folder))
        await settle(shell.workbenchViewModel)
        #expect(shell.workbenchViewModel.activeDocument?.editableText == "nested")
    }

    @Test("A relaunched shell restores the previous workspace session")
    func relaunchRestoresSession() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = try fixture()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        for name in ["First.swift", "Second.swift"] {
            try write("one\ntwo\nthree\n", to: root.appendingPathComponent(name))
        }
        let first = state(defaults: defaults)
        #expect(await first.openWorkspaceAsync(at: root.path, kind: .folder))
        for id in ["file.First.swift", "file.Second.swift"] {
            await open(first.workbenchViewModel, id)
        }
        first.workbenchViewModel.applyTabOrder(["file.Second.swift", "file.First.swift"])
        first.workbenchViewModel.updateCursor(line: 3, column: 2, for: "file.First.swift")
        first.workbenchViewModel.activateDocument("file.Second.swift")
        var quit = false
        first.onQuitConfirmed = { quit = true }
        #expect(first.requestQuit())
        #expect(quit)

        let relaunched = state(defaults: defaults)
        #expect(await relaunched.openWorkspaceAsync(at: root.path, kind: .folder))
        await settle(relaunched.workbenchViewModel)
        #expect(relaunched.workbenchViewModel.openDocumentIds == ["file.Second.swift", "file.First.swift"])
        #expect(relaunched.workbenchViewModel.activeDocumentId == "file.Second.swift")
        #expect(relaunched.workbenchViewModel.documents["file.First.swift"]?.cursorLine == 3)
        #expect(relaunched.workbenchViewModel.documents["file.First.swift"]?.cursorColumn == 2)
    }
}
