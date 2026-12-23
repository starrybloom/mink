import AppKit
import SwiftUI
@testable import MinkFeatures
import MinkLsp
import Testing

@MainActor
struct SourceActionsTests {
    @Test func filterPreservesPayloadAndServerOrder() {
        let items = [
            QuickAction(title: "Add using System", description: "Import", payload: "1"),
            QuickAction(title: "Extract method", description: "Extract", payload: "2"),
            QuickAction(title: "Remove using", description: "Cleanup", payload: "3")
        ]
        #expect(SourceActions.filtered(items, query: " USING ").map(\.payload) == ["1", "3"])
        #expect(SourceActions.filtered(items, query: "").count == 3)
        #expect(SourceActions.filtered(items, query: "missing").isEmpty)
    }

    @Test func currentDiagnosticRequiresMatchingFileProviderAndUTF16Position() {
        let issue = WorkbenchDiagnostic(code: "CS1", message: "Problem", fileName: "A.cs",
                                        line: 2, source: "Roslyn", column: 3, endColumn: 7, path: "/A.cs")
        let position = LspTextIndex.position(forUTF16Offset: 5, in: "a\r\n😀name")
        #expect(SourceActions.diagnostics([issue], path: "/A.cs", at: position).first?.startColumn == 2)
        #expect(SourceActions.diagnostics([issue], path: "/B.cs", at: position).isEmpty)
        #expect(SourceActions.diagnostics([issue], path: "/A.cs", at: .init(line: 1, character: 1)).isEmpty)
    }

    @Test func applyingStateHidesConfirmationPanel() {
        #expect(SourceActions.Panel.applying.isVisible == false)
        #expect(SourceActions.Panel.menu.isVisible == true)
        #expect(SourceActions.Panel.rename("Foo").isVisible == true)
        #expect(SourceActions.Panel.loading("Loading…").isVisible == true)
        #expect(SourceActions.Panel.message("Error").isVisible == true)
    }

    @Test func untrustedWorkspaceHasNoSourceCommands() {
        let model = WorkbenchViewModel()
        model.configureWorkspaceLsp(workspaceRoot: "/tmp")
        var document = WorkbenchDocument(id: "a", fileName: "A.cs")
        document.fileURL = URL(fileURLWithPath: "/tmp/A.cs")
        document.editableText = "class A {}"
        model.presentDocument(document)
        #expect(!model.canUseSourceCommands)
    }
}

extension SourceActionsTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MINK_TEST_ROSLYN"] == "1"))
    func liveCommandsReviewAndApplyUnsavedText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("Example.csproj")
        let file = root.appendingPathComponent("Example.cs")
        let original = "class Example { static int Value => UndefinedName; }"
        try """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup><TargetFramework>net10.0</TargetFramework></PropertyGroup>
        </Project>
        """.write(to: project, atomically: true, encoding: .utf8)
        try original.write(to: file, atomically: true, encoding: .utf8)
        let restore = Process()
        restore.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        restore.arguments = ["dotnet", "restore", project.path, "--ignore-failed-sources", "-v:q"]
        try restore.run()
        restore.waitUntilExit()
        try #require(restore.terminationStatus == 0)
        let model = WorkbenchViewModel()
        let provider = FakeWorkspaceToolsProvider(trustStore: FakeWorkspaceTrustStore(trustedPaths: [project.path]))
        model.configureWorkspaceTools(path: root.path, selectedPath: project.path, storageDir: root.path,
                                      provider: provider, workspaceName: "Example")
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: project.path)
        let tools = try #require(model.workspaceTools)
        _ = await tools.ensureTrustLoaded()
        var document = WorkbenchDocument(id: "a", fileName: "Example.cs")
        document.fileURL = file
        document.baseline = try DocumentFile(data: Data(contentsOf: file))
        document.editableText = original
        model.presentDocument(document)
        let session = model.editorSession(for: "a")
        session.loadIfNeeded(documentId: "a", text: original, lineEnding: "LF", initialLine: 1,
                             initialColumn: 1, initialScrollOffset: 0, isEditable: true, zoomPercent: 100,
                             language: .csharp)
        let ready = await waitForWorkspaceToolsCondition(timeout: .seconds(18)) {
            model.issues.contains { $0.code == "CS0103" }
        }
        try #require(ready, "Status \(model.languageStatus), reports \(model.issues)")
        let actions = try #require(model.languageWorkspace?.sourceActions)
        func settled() async throws {
            let finished = await waitForWorkspaceToolsCondition {
                if case .applying = actions.panel { return false }
                if case .loading = actions.panel { return false }
                return true
            }
            try #require(finished)
            if case .message(let text) = actions.panel { Issue.record("\(text)") }
        }

        session.textView.setSelectedRange(NSRange(location: (original as NSString).range(of: "UndefinedName").location, length: 0))
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SourceActionsView(model: model, document: document, actions: actions))
        window.orderBack(nil)
        defer { window.close() }
        let found = await waitForWorkspaceToolsCondition { !actions.items.isEmpty }
        try #require(found)
        model.performSourceCommand(.quickActions)
        func hasField(_ view: NSView) -> Bool {
            if let field = view as? NSTextField, field.isEditable { return true }
            return view.subviews.contains { hasField($0) }
        }
        let shown = await waitForWorkspaceToolsCondition { window.contentView.map(hasField) == true }
        #expect(window.attachedSheet == nil)
        #expect(actions.diagnostic?.code == "CS0103")
        let hasSample = await waitForWorkspaceToolsCondition { actions.sample != nil }
        #expect(hasSample)
        try #require(shown)
        let fix = try #require(actions.items.first { $0.title.localizedCaseInsensitiveContains("property") })
        // Dismissing the menu without choosing leaves the buffer untouched.
        actions.dismiss()
        let closed = await waitForWorkspaceToolsCondition { window.contentView.map(hasField) == false }
        try #require(closed)
        #expect(model.activeDocument?.editableText == original)

        // Choosing a quick fix applies directly without an approval or diff popup.
        model.performSourceCommand(.quickActions)
        try await settled()
        actions.choose(fix, in: model)
        try await settled()
        #expect(actions.panel == nil)
        #expect(model.activeDocument?.editableText != original)
        #expect(model.activeDocument?.isDirty == true)
        #expect(model.issues.isEmpty)
        session.textView.undo(nil)
        #expect(model.activeDocument?.editableText == original)

        // Renaming applies directly without an approval or diff popup.
        session.textView.setSelectedRange(NSRange(location: 7, length: 0))
        model.performSourceCommand(.rename)
        try await settled()
        guard case .rename(let symbol) = actions.panel else { Issue.record("Missing symbol"); return }
        #expect(symbol == "Example")
        let inlineRename = await waitForWorkspaceToolsCondition { window.contentView.map(hasField) == true }
        #expect(inlineRename && window.attachedSheet == nil)
        actions.rename(to: "Sample", in: model)
        try await settled()
        #expect(actions.panel == nil)
        #expect(model.activeDocument?.editableText?.contains("class Sample") == true)
        #expect(model.activeDocument?.isDirty == true)
        if FileManager.default.isExecutableFile(atPath: NSHomeDirectory() + "/.dotnet/tools/csharpier") {
            model.performSourceCommand(.format)
            try await settled()
            #expect(actions.panel == nil)
            let formatted = try #require(model.activeDocument?.editableText)
            #expect(formatted.contains("class Sample\n{"))
            session.textView.undo(nil)
            let editor = session.textView
            editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
            model.performSourceCommand(.formatSelection)
            try await settled()
            #expect(model.activeDocument?.editableText == formatted)
        }
        let unsaved = "class Sample { /* 😀 */ int x=1; int y=2; }"
        model.editDocument("a", text: unsaved)
        session.textView.string = unsaved
        session.textView.setSelectedRange((unsaved as NSString).range(of: "int x=1;"))
        model.performSourceCommand(.formatSelection)
        try await settled()
        #expect(actions.panel == nil)
        #expect(model.activeDocument?.editableText == "class Sample { /* 😀 */ int x = 1; int y=2; }")
        let selected = session.textView.selectedRange()
        #expect((session.textView.string as NSString).substring(with: selected) == "int x = 1;")
        session.textView.undo(nil)
        #expect(model.activeDocument?.editableText == unsaved)
        model.performSourceCommand(.format)
        let newer = unsaved + " // newer"
        model.editDocument("a", text: newer)
        session.textView.string = newer
        actions.contextChanged(in: model)
        guard case .message(let reason) = actions.panel else {
            Issue.record("Missing explanation for discarded formatting")
            return
        }
        #expect(reason.contains("No edits were applied"))
        #expect(model.activeDocument?.editableText == newer)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }
}
