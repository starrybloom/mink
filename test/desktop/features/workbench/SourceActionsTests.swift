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
        #expect(SourceActions.Panel.rename("Foo", scope: "Harbor.Api · Order.cs").isVisible == true)
        #expect(SourceActions.Panel.loading("Loading…").isVisible == true)
        #expect(SourceActions.Panel.message("Error").isVisible == true)
    }

    @Test func commandHoverResolvesCompactGoToDefinitionPresentation() async throws {
        let controller = QuickInfoController(service: MockLspService(), hoverDebounce: .zero)
        let text = "var order = await _repository.FindAsync(id);"
        let doc = LspDocument(uri: "file:///Harbor/OrderService.cs", languageId: "csharp", version: 1, text: text)
        let offset = (text as NSString).range(of: "FindAsync").location + 2
        controller.pointerDidHover(characterOffset: offset, document: doc, commandPressed: true)
        let resolved = await waitForWorkspaceToolsCondition { controller.isPresented }
        try #require(resolved)
        #expect(controller.isCommandHover)
        #expect(controller.info?.signature == "Task<Order?> IOrderRepository.FindAsync(Guid id)")
        #expect(controller.definitionDestinationLabel == "Harbor.Core / Repositories / IOrderRepository.cs · 12")
        let card = DefinitionHoverPopoverView(
            signature: controller.info?.signature ?? "",
            destination: controller.definitionDestinationLabel
        )
        let size = NSHostingView(rootView: card).fittingSize
        #expect(size.width > 120)
        #expect(size.height >= 44 && size.height <= 80)
        controller.dismiss()
        #expect(!controller.isCommandHover)
        #expect(controller.definitionDestinationLabel == nil)
    }

    @Test func commandHoverUsesStraightUnderlineAndRenameSetsBackgroundRange() {
        let session = DocumentEditorSession()
        let text = "var order = await _repository.FindAsync(id);"
        session.loadIfNeeded(
            documentId: "order",
            text: text,
            lineEnding: "LF",
            initialLine: 1,
            initialColumn: 1,
            initialScrollOffset: 0,
            isEditable: true,
            zoomPercent: 100,
            language: .csharp
        )
        let range = (text as NSString).range(of: "FindAsync")
        let layoutManager = session.textView.layoutManager as? DocumentEditorLayoutManager
        #expect(layoutManager != nil)

        session.textView.setCommandLinkRange(range)
        #expect(layoutManager?.straightUnderlineRange == range)
        session.textView.setCommandLinkRange(nil)
        #expect(layoutManager?.straightUnderlineRange == nil)

        session.textView.setRenameHighlightRange(range)
        #expect(layoutManager?.renameHighlightRange == range)
        session.textView.setRenameHighlightRange(nil)
        #expect(layoutManager?.renameHighlightRange == nil)
    }

    @Test func lineActionsAndInlineRenameRenderAtPencilGeometry() throws {
        let model = WorkbenchViewModel()
        var doc = WorkbenchDocument(id: "order", fileName: "Order.cs")
        doc.cursorLine = 34
        doc.editableText = "var total = order.Totl(discount);"
        model.presentDocument(doc)

        let actions = SourceActions()
        let fix = QuickAction(title: "Change ‘Totl’ to ‘Total’", description: "quickfix", payload: "1")
        let gen = QuickAction(title: "Generate method ‘Order.Totl’", description: "quickfix", payload: "2")
        let details = QuickAction(title: "Show error details", description: "quickfix", payload: "3")
        let refactor = QuickAction(title: "Refactor…", description: "refactor", payload: "4")
        actions.setPreviewState(
            panel: .menu,
            items: [fix, gen, details, refactor],
            diagnostic: LanguageDiagnostic(
                code: "CS1061",
                message: "‘Order’ does not contain a definition for ‘Totl’.",
                severity: "error",
                startLine: 33, startColumn: 18, endLine: 33, endColumn: 22
            ),
            sample: (fix, "var total = order.Totl(discount);", "var total = order.Total(discount);")
        )
        let menuView = SourceActionsPanel(model: model, actions: actions, available: CGSize(width: 900, height: 600))
        let menuSize = NSHostingView(rootView: menuView).fittingSize
        #expect(abs(menuSize.width - 568) <= 2)
        #expect(abs(menuSize.height - 126) <= 2)

        actions.setPreviewState(panel: .rename("GetOrderAsync", scope: "Harbor.Api · 2 files"))
        let renameView = SourceActionsPanel(model: model, actions: actions, available: CGSize(width: 900, height: 600))
        let renameSize = NSHostingView(rootView: renameView).fittingSize
        #expect(abs(renameSize.width - 312) <= 2)
        #expect(renameSize.height >= 72 && renameSize.height <= 90)

        // Pencil `Mink — Quick actions` (`MyGgn`/`EC1X8`): single 244×126 card with no right preview card.
        let symbolItems = SourceActions.builtInSymbolActions() + [refactor]
        actions.setPreviewState(panel: .menu, items: symbolItems, diagnostic: nil, sample: nil)
        let symbolMenuSize = NSHostingView(
            rootView: SourceActionsPanel(model: model, actions: actions, available: CGSize(width: 900, height: 600))
        ).fittingSize
        #expect(abs(symbolMenuSize.width - 244) <= 2)
        #expect(abs(symbolMenuSize.height - 126) <= 2)
    }

    @Test func nestedRoslynActionsGroupIntoSubmenusAndFilterConcisely() {
        let remove = QuickAction(title: "Remove unnecessary usings", description: "quickfix", payload: "r0")
        let nested = [
            QuickAction(title: "Suppress or configure issues → Configure IDE0005 severity → Warning", description: "quickfix", payload: "c1"),
            QuickAction(title: "Suppress or configure issues → Configure IDE0005 severity → Silent", description: "quickfix", payload: "c2"),
            QuickAction(title: "Suppress or configure issues → Suppress IDE0005 → in Source", description: "quickfix", payload: "s1"),
            QuickAction(title: "Suppress or configure issues → Suppress IDE0005 → in Suppression File", description: "quickfix", payload: "s2"),
        ]
        let all = [remove] + nested

        let root = SourceActions.menuEntries(from: all, path: [], query: "")
        #expect(root == [
            .action(remove, displayTitle: "Remove unnecessary usings"),
            .submenu(title: "Suppress or configure issues", nextPath: ["Suppress or configure issues"], count: 4),
        ])

        let level1 = SourceActions.menuEntries(from: all, path: ["Suppress or configure issues"], query: "")
        #expect(level1 == [
            .back(title: "Suppress or configure issues"),
            .submenu(title: "Configure IDE0005 severity", nextPath: ["Suppress or configure issues", "Configure IDE0005 severity"], count: 2),
            .submenu(title: "Suppress IDE0005", nextPath: ["Suppress or configure issues", "Suppress IDE0005"], count: 2),
        ])

        let level2 = SourceActions.menuEntries(from: all, path: ["Suppress or configure issues", "Suppress IDE0005"], query: "")
        #expect(level2 == [
            .back(title: "Suppress IDE0005"),
            .action(nested[2], displayTitle: "in Source"),
            .action(nested[3], displayTitle: "in Suppression File"),
        ])

        let filtered = SourceActions.menuEntries(from: all, path: [], query: "source")
        #expect(filtered == [
            .action(nested[2], displayTitle: "Suppress IDE0005 → in Source"),
        ])
    }

    @Test func diffLinesHandlesPureDeletionWithoutShiftedNextLine() {
        let deletion = SourceActions.diffLines(
            before: "using Actors.Core.Identity;\n\nnamespace Actors.Services.Identities.Authorizations;\n",
            after: "namespace Actors.Services.Identities.Authorizations;\n"
        )
        #expect(deletion.before == "using Actors.Core.Identity;")
        #expect(deletion.after == nil)

        let replacement = SourceActions.diffLines(
            before: "var total = order.Totl(discount);",
            after: "var total = order.Total(discount);"
        )
        #expect(replacement.before == "var total = order.Totl(discount);")
        #expect(replacement.after == "var total = order.Total(discount);")

        let insertion = SourceActions.diffLines(
            before: "class A {}",
            after: "using System;\nclass A {}"
        )
        #expect(insertion.before == nil)
        #expect(insertion.after == "using System;")
    }

    @Test func editorInsetClearsLightbulbAndHandlesCommandReturn() throws {
        let session = DocumentEditorSession()
        #expect(session.textView.textContainerInset.width >= 26)

        var received: [EditorAssistanceKey] = []
        session.textView.onAssistanceKey = { key in
            received.append(key)
            return true
        }
        let cmdReturn = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))
        let optReturn = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.option],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))
        #expect(session.textView.handleEditorShortcut(cmdReturn))
        #expect(session.textView.handleEditorShortcut(optReturn))
        #expect(received == [.quickActions, .quickActions])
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

    @Test func explicitQuickActionsShowsBuiltInSymbolActionsWhenDiagnosticHasNoFix() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mink-sa-fallback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("page.html")
        let source = "<div>hi</div>\n"
        try Data(source.utf8).write(to: file)

        let model = WorkbenchViewModel()
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)
        var document = WorkbenchDocument(id: "page.html", fileName: "page.html")
        document.fileURL = file
        document.baseline = try DocumentFile(data: Data(source.utf8))
        document.editableText = source
        model.presentDocument(document)
        let editor = model.editorSession(for: "page.html")
        editor.loadIfNeeded(
            documentId: "page.html", text: source, lineEnding: "LF",
            initialLine: 1, initialColumn: 2, initialScrollOffset: 0,
            isEditable: true, zoomPercent: 100, language: .html
        )
        editor.textView.setSelectedRange(NSRange(location: 2, length: 0))

        model.issues = [
            WorkbenchDiagnostic(
                id: "html-warn",
                code: "W1",
                message: "Example warning",
                fileName: "page.html",
                line: 1,
                severity: .warning,
                source: "HTML",
                column: 1,
                endLine: 1,
                endColumn: 6,
                path: file.path
            )
        ]

        let actions = try #require(model.languageWorkspace?.sourceActions)
        actions.start(.quickActions, in: model, automatic: true)
        let autoDone = await waitForWorkspaceToolsCondition { actions.panel == nil }
        try #require(autoDone)
        #expect(actions.items.isEmpty)
        #expect(actions.panel == nil)

        actions.start(.quickActions, in: model, automatic: false)
        let menuShown = await waitForWorkspaceToolsCondition {
            if case .menu = actions.panel { return true }
            if case .message = actions.panel { return true }
            return false
        }
        try #require(menuShown)
        guard case .menu = actions.panel else {
            Issue.record("Expected built-in symbol actions menu, got \(String(describing: actions.panel))")
            return
        }
        #expect(actions.items == SourceActions.builtInSymbolActions())
    }

    @Test func sourceActionsRenderWithFriendlyKindLabelAndDivider() {
        let model = WorkbenchViewModel()
        var doc = WorkbenchDocument(id: "a.ts", fileName: "a.ts")
        doc.cursorLine = 2
        doc.editableText = "import { foo } from './b';\nconst x = bar;\n"
        model.presentDocument(doc)

        let quickfix = QuickAction(title: "Update import from \"./b\"", description: "quickfix", payload: "1")
        let organize = QuickAction(title: "Organize Imports", description: "source.organizeImports.ts", payload: "2")
        let remove = QuickAction(title: "Remove Unused Imports", description: "source.removeUnusedImports.ts", payload: "3")

        let actions = SourceActions()
        actions.setPreviewState(
            panel: .menu,
            items: [quickfix, organize, remove],
            diagnostic: LanguageDiagnostic(
                code: "2304",
                message: "Cannot find name 'bar'.",
                severity: "error",
                startLine: 1, startColumn: 10, endLine: 1, endColumn: 13
            ),
            sample: (organize, "import { foo } from './b';", nil)
        )
        let panel = SourceActionsPanel(model: model, actions: actions, available: CGSize(width: 900, height: 600))
        let elements = AccessibilityAuditHelper.audit(panel, size: CGSize(width: 900, height: 260))
        let labels = elements.compactMap(\.label)
        #expect(labels.contains("Update import from \"./b\""))
        #expect(labels.contains("Organize Imports"))
        #expect(labels.contains("Remove Unused Imports"))
        #expect(!labels.contains("source.organizeImports.ts"))
        #expect(SourceActionsPanel.actionKindLabel(organize) == "Source action")
        #expect(SourceActionsPanel.actionKindLabel(remove) == "Source action")
        #expect(SourceActionsPanel.actionKindLabel(quickfix) == "Quick fix")
        #expect(SourceActionsPanel.isSecondarySubmenuAction(organize))
        #expect(!SourceActionsPanel.isSecondarySubmenuAction(quickfix))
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
        guard case .rename(let symbol, _) = actions.panel else { Issue.record("Missing symbol"); return }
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
