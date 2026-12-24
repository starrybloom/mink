import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import MinkShell
import Testing

private func makePluginTestDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.plugin-contributions.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

private func makeEditableDocument(
    id: String,
    fileName: String,
    text: String,
    codeLines: [CodeLine] = []
) throws -> WorkbenchDocument {
    var document = WorkbenchDocument(
        id: id,
        fileName: fileName,
        iconKind: .fileCode,
        codeLines: codeLines
    )
    document.baseline = try DocumentFile(data: Data(text.utf8))
    document.editableText = text
    return document
}

@Suite("Language plugin contributions (#60)")
@MainActor
struct LanguagePluginContributionsTests {
    @Test("Switching plugins respects the large document tokenization limit")
    func largeDocumentStaysUntokenized() throws {
        let (defaults, suite) = makePluginTestDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let plugins = LanguagePluginPreferencesStore(defaults: defaults)
        let model = WorkbenchViewModel(pluginPreferences: plugins)
        let text = String(repeating: "a", count: FileSystemWorkspaceLoader.maximumDocumentByteCount + 1)
        let document = try makeEditableDocument(id: "large.ts", fileName: "large.ts", text: text)
        model.presentDocument(document)
        #expect(model.documents[document.id]?.codeLines.isEmpty == true)
        plugins.setEnabled(true, for: .typescript)
        #expect(model.documents[document.id]?.codeLines.isEmpty == true)
        #expect(model.documents[document.id]?.editableText == text)
    }

    // MARK: - Helpers

    private func color(at index: Int, in textView: NSTextView) throws -> NSColor {
        let storage = try #require(textView.textStorage)
        return try #require(
            storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
        )
    }

    private func resolvedHex(_ color: NSColor) -> String {
        color.resolvedHex(for: .aqua)
    }

    private func apply(
        _ coordinator: DocumentEditorCoordinator,
        session: DocumentEditorSession,
        documentId: String,
        text: String,
        language: DocumentLanguage
    ) {
        coordinator.update(
            session: session,
            documentId: documentId,
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            language: language
        )
    }

    // MARK: - Resolution and defaults

    @Test("Plugin languages resolve and defaults govern effective feature language")
    func resolutionAndEffectiveLanguages() {
        #expect(DocumentLanguage(fileName: "Counter.razor") == .razor)
        #expect(DocumentLanguage(fileName: "INDEX.CSHTML") == .razor)
        #expect(DocumentLanguage(fileName: "app.ts") == .typescript)
        #expect(DocumentLanguage(fileName: "App.TSX") == .tsx)
        #expect(DocumentLanguage.razor.displayName == "Razor")
        #expect(DocumentLanguage.typescript.displayName == "TypeScript")
        #expect(DocumentLanguage.razor.lspLanguageIdentifier == "razor")
        #expect(DocumentLanguage.typescript.lspLanguageIdentifier == "typescript")

        #expect(LanguagePluginID.plugin(for: .csharp) == .csharp)
        #expect(LanguagePluginID.plugin(for: .razor) == .razor)
        #expect(LanguagePluginID.plugin(for: .markdown) == .markdown)
        #expect(LanguagePluginID.plugin(for: .typescript) == .typescript)
        #expect(LanguagePluginID.plugin(for: .swift) == nil)
        #expect(LanguagePluginID.plugin(for: .json) == nil)

        let (defaults, suiteName) = makePluginTestDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LanguagePluginPreferencesStore(defaults: defaults)
        let vm = WorkbenchViewModel(pluginPreferences: store)

        // C#, Razor and Markdown default on; TypeScript defaults off.
        #expect(vm.effectiveLanguage(for: DocumentLanguage.csharp) == .csharp)
        #expect(vm.effectiveLanguage(for: .razor) == .razor)
        #expect(vm.effectiveLanguage(for: .markdown) == .markdown)
        #expect(vm.effectiveLanguage(for: .typescript) == .plainText)
        #expect(vm.effectiveLanguage(for: .swift) == .swift)
        #expect(vm.effectiveLanguage(for: .json) == .json)

        // C# keeps its local syntax fallback while its Roslyn contributions are gated.
        store.setEnabled(false, for: .csharp)
        #expect(vm.effectiveLanguage(for: .csharp) == .csharp)

        // Razor, Markdown and TypeScript contributions follow their switches.
        store.setEnabled(false, for: .razor)
        store.setEnabled(false, for: .markdown)
        store.setEnabled(true, for: .typescript)
        #expect(vm.effectiveLanguage(for: .razor) == .plainText)
        #expect(vm.effectiveLanguage(for: .markdown) == .plainText)
        #expect(vm.effectiveLanguage(for: .typescript) == .typescript)

        // Non-plugin languages are untouched regardless of plugin switches.
        #expect(vm.effectiveLanguage(for: .swift) == .swift)
        #expect(vm.effectiveLanguage(for: .rust) == .rust)
        #expect(vm.effectiveLanguage(for: .json) == .json)
        #expect(vm.effectiveLanguage(for: .xml) == .xml)
        #expect(vm.effectiveLanguage(for: .yaml) == .yaml)

        let state = LanguagePluginState(enabled: [.markdown, .typescript])
        #expect(state.effectiveLanguage(for: .markdown) == .markdown)
        #expect(state.effectiveLanguage(for: .razor) == .plainText)
        #expect(state.effectiveLanguage(for: .typescript) == .typescript)
        #expect(state.effectiveLanguage(for: .csharp) == .csharp)
    }

    // MARK: - Markdown

    @Test("Disabling Markdown removes outline and code lines once and restores them without touching buffers")
    func markdownTogglePreservesBuffersAndUnrelatedDocuments() throws {
        let (defaults, suiteName) = makePluginTestDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LanguagePluginPreferencesStore(defaults: defaults)
        let vm = WorkbenchViewModel(pluginPreferences: store)

        let markdownID = "README.md"
        let markdown = try makeEditableDocument(
            id: markdownID,
            fileName: "README.md",
            text: "# Title\n\nBody\n"
        )
        let csharpID = "Order.cs"
        let csharpSource = "namespace App;\npublic class Order\n{\n    public void Run() { }\n}\n"
        let csharp = try makeEditableDocument(
            id: csharpID,
            fileName: "Order.cs",
            text: csharpSource,
            codeLines: SourceSyntaxTokenizer.tokenize(text: csharpSource, language: .csharp)
        )
        vm.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [markdownID: markdown, csharpID: csharp]
        )
        vm.openDocument(markdownID)
        #expect(vm.outline(for: markdownID).entries.map(\.name) == ["Title"])

        // Edit so the buffer is dirty before the toggle.
        let editedText = "# Edited\n\n## Child\n\nBody\n"
        vm.editDocument(markdownID, text: editedText)
        #expect(vm.documents[markdownID]?.isDirty == true)
        #expect(vm.outline(for: markdownID).entries.map(\.name) == ["Edited"])
        let csharpCodeLinesBefore = vm.documents[csharpID]?.codeLines

        store.setEnabled(false, for: .markdown)

        #expect(vm.effectiveLanguage(for: markdown) == .plainText)
        #expect(vm.documents[markdownID]?.language == "Markdown")
        #expect(vm.documents[markdownID]?.editableText == editedText)
        #expect(vm.documents[markdownID]?.isDirty == true)
        #expect(vm.outline(for: markdownID).isEmpty)
        let disabledLines = try #require(vm.documents[markdownID]?.codeLines)
        #expect(!disabledLines.isEmpty)
        #expect(disabledLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain })

        // Unrelated editors retain their contributions and buffers.
        #expect(vm.effectiveLanguage(for: csharp) == .csharp)
        #expect(vm.documents[csharpID]?.editableText == csharpSource)
        #expect(vm.documents[csharpID]?.codeLines == csharpCodeLinesBefore)
        #expect(vm.outline(for: csharpID).entries.map(\.name) == ["App"])

        // Future documents opened while disabled start without contributions.
        let laterID = "NOTES.md"
        let laterText = "# Later\n"
        let later = try makeEditableDocument(
            id: laterID,
            fileName: "NOTES.md",
            text: laterText,
            codeLines: SourceSyntaxTokenizer.tokenize(text: laterText, language: .markdown)
        )
        vm.presentDocument(later)
        #expect(vm.effectiveLanguage(for: later) == .plainText)
        #expect(vm.outline(for: laterID).isEmpty)
        #expect(vm.documents[laterID]?.editableText == laterText)
        #expect(vm.documents[laterID]?.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain } == true)

        // Enabling restores contributions for already open and new documents.
        store.setEnabled(true, for: .markdown)
        #expect(vm.effectiveLanguage(for: markdown) == .markdown)
        #expect(vm.outline(for: markdownID).entries.map(\.name) == ["Edited"])
        #expect(vm.outline(for: laterID).entries.map(\.name) == ["Later"])
        #expect(vm.documents[markdownID]?.editableText == editedText)
        #expect(vm.documents[markdownID]?.isDirty == true)
        #expect(vm.documents[markdownID]?.codeLines.contains {
            $0.tokens.contains { $0.kind == .method && $0.text.hasPrefix("#") }
        } == true)
        #expect(vm.outline(for: csharpID).entries.map(\.name) == ["App"])
    }

    // MARK: - Razor and TypeScript

    @Test("TypeScript stays off by default and toggles local syntax without changing contents")
    func typescriptToggleAndRazorToggle() throws {
        let (defaults, suiteName) = makePluginTestDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LanguagePluginPreferencesStore(defaults: defaults)
        let vm = WorkbenchViewModel(pluginPreferences: store)

        let tsID = "app.ts"
        let tsText = "interface User { name: string }\n"
        let ts = try makeEditableDocument(
            id: tsID,
            fileName: "app.ts",
            text: tsText,
            codeLines: SourceSyntaxTokenizer.tokenize(text: tsText, language: .typescript)
        )
        let razorID = "Counter.razor"
        let razorText = "@page \"/counter\"\n<div>Hello</div>\n"
        let razor = try makeEditableDocument(
            id: razorID,
            fileName: "Counter.razor",
            text: razorText,
            codeLines: SourceSyntaxTokenizer.tokenize(text: razorText, language: .razor)
        )
        let swiftID = "Model.swift"
        let swiftText = "struct Model { let name: String }\n"
        let swift = try makeEditableDocument(
            id: swiftID,
            fileName: "Model.swift",
            text: swiftText,
            codeLines: SourceSyntaxTokenizer.tokenize(text: swiftText, language: .swift)
        )
        vm.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [tsID: ts, razorID: razor, swiftID: swift]
        )
        vm.openDocument(tsID)

        // TypeScript ships off: opening it yields plain fallback, buffer intact.
        #expect(vm.documents[tsID]?.language == "TypeScript")
        #expect(vm.effectiveLanguage(for: ts) == .plainText)
        #expect(vm.documents[tsID]?.editableText == tsText)
        #expect(vm.documents[tsID]?.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain } == true)

        // Razor ships on: opening it has local highlighting.
        vm.openDocument(razorID)
        #expect(vm.documents[razorID]?.language == "Razor")
        #expect(vm.effectiveLanguage(for: razor) == .razor)
        #expect(vm.documents[razorID]?.codeLines.contains {
            $0.tokens.contains { $0.kind == .flow && $0.text == "@page" }
        } == true)
        let swiftLinesBefore = vm.documents[swiftID]?.codeLines

        // Enabling TypeScript restores contributions for the open buffer.
        store.setEnabled(true, for: .typescript)
        #expect(vm.effectiveLanguage(for: ts) == .typescript)
        #expect(vm.documents[tsID]?.editableText == tsText)
        #expect(vm.documents[tsID]?.codeLines.contains {
            $0.tokens.contains { $0.kind == .keyword && $0.text == "interface" }
        } == true)

        // Disabling TypeScript removes them again without disturbing other docs.
        store.setEnabled(false, for: .typescript)
        #expect(vm.effectiveLanguage(for: ts) == .plainText)
        #expect(vm.documents[tsID]?.editableText == tsText)
        #expect(vm.documents[tsID]?.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain } == true)
        #expect(vm.documents[swiftID]?.codeLines == swiftLinesBefore)

        // Disabling Razor removes its contributions; enabling restores them.
        store.setEnabled(false, for: .razor)
        #expect(vm.effectiveLanguage(for: razor) == .plainText)
        #expect(vm.documents[razorID]?.editableText == razorText)
        #expect(vm.documents[razorID]?.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain } == true)
        #expect(vm.outline(for: razorID).isEmpty)

        store.setEnabled(true, for: .razor)
        #expect(vm.effectiveLanguage(for: razor) == .razor)
        #expect(vm.documents[razorID]?.editableText == razorText)
        #expect(vm.documents[razorID]?.codeLines.contains {
            $0.tokens.contains { $0.kind == .flow && $0.text == "@page" }
        } == true)
    }

    // MARK: - Native editor

    @Test("Editor toggling recolors only plugin documents and preserves text, selection and undo")
    func editorTogglePreservesBufferSelectionAndUndo() throws {
        let (defaults, suiteName) = makePluginTestDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LanguagePluginPreferencesStore(defaults: defaults)
        let vm = WorkbenchViewModel(pluginPreferences: store)

        let markdownID = "README.md"
        let markdownText = "# Heading\n\nBody"
        let markdown = try makeEditableDocument(
            id: markdownID,
            fileName: "README.md",
            text: markdownText
        )
        vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [markdownID: markdown])
        vm.openDocument(markdownID)

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        defer { coordinator.dismantle(scrollView: scrollView) }
        coordinator.configureCallbacks(for: vm)
        let session = DocumentEditorSession()
        apply(
            coordinator,
            session: session,
            documentId: markdownID,
            text: markdownText,
            language: vm.effectiveLanguage(for: markdown)
        )
        let textView = session.textView
        let keywordHex = MinkPalette.keyword.hex(for: .aqua)
        let methodHex = MinkPalette.method.hex(for: .aqua)
        let codeHex = MinkPalette.code.hex(for: .aqua)
        #expect(resolvedHex(try color(at: 0, in: textView)) == methodHex)

        // Dirty edit plus a saved selection establish state that must survive.
        textView.setSelectedRange(NSRange(location: 11, length: 0))
        textView.insertText("!", replacementRange: NSRange(location: 11, length: 0))
        let editedText = textView.string
        #expect(editedText == "# Heading\n\n!Body")
        let selection = NSRange(location: 2, length: 4)
        textView.setSelectedRange(selection)
        #expect(session.undoManager.canUndo)
        #expect(vm.documents[markdownID]?.editableText == editedText)
        #expect(vm.documents[markdownID]?.isDirty == true)

        // A separate C# editor keeps its state and colors.
        let csharpCoordinator = DocumentEditorCoordinator()
        let csharpScrollView = csharpCoordinator.makeScrollView()
        defer { csharpCoordinator.dismantle(scrollView: csharpScrollView) }
        let csharpSession = DocumentEditorSession()
        let csharpText = "public class Order { }"
        apply(
            csharpCoordinator,
            session: csharpSession,
            documentId: "Order.cs",
            text: csharpText,
            language: .csharp
        )
        let csharpSelection = NSRange(location: 7, length: 5)
        csharpSession.textView.setSelectedRange(csharpSelection)
        #expect(resolvedHex(try color(at: 0, in: csharpSession.textView)) == keywordHex)

        // Disabling Markdown turns the editor back to plain local fallback.
        store.setEnabled(false, for: .markdown)
        apply(
            coordinator,
            session: session,
            documentId: markdownID,
            text: editedText,
            language: vm.effectiveLanguage(for: markdown)
        )
        #expect(textView.string == editedText)
        #expect(textView.selectedRange() == selection)
        #expect(session.undoManager.canUndo)
        #expect(vm.documents[markdownID]?.editableText == editedText)
        #expect(vm.documents[markdownID]?.isDirty == true)
        let storage = try #require(textView.textStorage)
        for index in 0..<storage.length {
            #expect(resolvedHex(try color(at: index, in: textView)) == codeHex)
        }
        #expect(csharpSession.textView.string == csharpText)
        #expect(csharpSession.textView.selectedRange() == csharpSelection)
        #expect(resolvedHex(try color(at: 0, in: csharpSession.textView)) == keywordHex)

        // Re-enabling restores Markdown colors without disturbing the buffer.
        store.setEnabled(true, for: .markdown)
        apply(
            coordinator,
            session: session,
            documentId: markdownID,
            text: editedText,
            language: vm.effectiveLanguage(for: markdown)
        )
        #expect(textView.string == editedText)
        #expect(textView.selectedRange() == selection)
        #expect(session.undoManager.canUndo)
        #expect(resolvedHex(try color(at: 0, in: textView)) == methodHex)
    }

    // MARK: - C# plugin

    @Test("Disabling the C# plugin stops Roslyn contributions and keeps local highlighting and buffers")
    func csharpPluginDisablesRoslynLocalFallback() async throws {
        let (defaults, suiteName) = makePluginTestDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = LanguagePluginPreferencesStore(defaults: defaults)
        let vm = WorkbenchViewModel(pluginPreferences: store)
        vm.configureWorkspaceLsp(workspaceRoot: "/tmp", selectedPath: "/tmp/A.csproj")

        var document = try makeEditableDocument(
            id: "A.cs",
            fileName: "A.cs",
            text: "class A {}"
        )
        document.fileURL = URL(fileURLWithPath: "/tmp/A.cs")
        vm.presentDocument(document)
        #expect(vm.languageStatus.state == "local")
        #expect(vm.languageStatus.detail.localizedCaseInsensitiveContains("trust"))
        let roslyn = WorkbenchDiagnostic(
            code: "CS0103",
            message: "Missing",
            fileName: "A.cs",
            line: 1,
            source: "Roslyn",
            path: "/tmp/A.cs"
        )
        let build = WorkbenchDiagnostic(code: "B", message: "Build", fileName: "A.cs", line: 1)
        vm.issues = [roslyn, build]
        vm.selectedIssueId = roslyn.id

        store.setEnabled(false, for: .csharp)
        #expect(vm.languageStatus.state == "local")
        #expect(vm.languageStatus.detail == "The C# plugin is disabled.")
        #expect(vm.lspService is LocalLanguageService)
        #expect(vm.effectiveLanguage(for: document) == .csharp)
        #expect(vm.documents["A.cs"]?.editableText == "class A {}")
        let snapshot = vm.lspDocument(for: "A.cs", text: "class A {}")
        #expect(try await vm.lspService.completion(at: 0, character: 0, in: snapshot, reason: .automatic).items.isEmpty)
        #expect(try await vm.lspService.hover(at: 0, character: 0, in: snapshot) == nil)

        store.setEnabled(true, for: .csharp)
        #expect(vm.languageStatus.state == "local")
        #expect(vm.languageStatus.detail.localizedCaseInsensitiveContains("trust"))
        #expect(vm.effectiveLanguage(for: document) == .csharp)
        #expect(vm.documents["A.cs"]?.editableText == "class A {}")
    }

    // MARK: - Tokenizers

    @Test("TypeScript and Razor tokenizers highlight locally and incrementally agree with full runs")
    func companionTokenizers() {
        let tsText = "export interface User { name: string } // note\nconst label = \"hi\";\n"
        let ts = SourceSyntaxTokenizer.tokenizeDocument(text: tsText, language: .typescript)
        let tsTokens = ts.lines.flatMap(\.tokens)
        #expect(tsTokens.contains { $0.kind == .keyword && $0.text == "export" })
        #expect(tsTokens.contains { $0.kind == .keyword && $0.text == "interface" })
        #expect(tsTokens.contains { $0.kind == .keyword && $0.text == "string" })
        #expect(tsTokens.contains { $0.kind == .string && $0.text == "\"hi\"" })
        #expect(tsTokens.contains { $0.kind == .comment && $0.text == "// note" })

        var editedTsLines = tsText.components(separatedBy: "\n")
        editedTsLines[1] = "const label = \"changed\"; // updated"
        let editedTs = editedTsLines.joined(separator: "\n")
        let incrementalTs = SourceSyntaxTokenizer.tokenizeIncrementally(
            previous: ts,
            text: editedTs,
            language: .typescript,
            editedLineRange: 1..<2
        )
        #expect(incrementalTs.tokenization == SourceSyntaxTokenizer.tokenizeDocument(
            text: editedTs,
            language: .typescript
        ))

        let razorText = "@page \"/counter\"\n@* hidden\nstill hidden *@\n<div class=\"box\">@Model.Name</div>\n"
        let razor = SourceSyntaxTokenizer.tokenizeDocument(text: razorText, language: .razor)
        let razorTokens = razor.lines.flatMap(\.tokens)
        #expect(razorTokens.contains { $0.kind == .flow && $0.text == "@page" })
        #expect(razorTokens.contains { $0.kind == .string && $0.text == "\"/counter\"" })
        #expect(razor.lines[1].tokens.allSatisfy { $0.kind == .comment })
        #expect(razor.lines[2].tokens.contains { $0.kind == .comment })
        #expect(razorTokens.contains { $0.kind == .tag && $0.text == "div" })
        #expect(razorTokens.contains { $0.kind == .string && $0.text == "\"box\"" })

        // Closing the Razor comment propagates to following lines.
        let oldLines = ["@code {", "@* open", "hidden", "still hidden"]
        let oldText = oldLines.joined(separator: "\n")
        let previous = SourceSyntaxTokenizer.tokenizeDocument(text: oldText, language: .razor)
        #expect(previous.lines.last?.tokens.allSatisfy { $0.kind == .comment } == true)
        let newLines = ["@code {", "@* open", "hidden", "still hidden *@", "shown"]
        let newText = newLines.joined(separator: "\n")
        let closed = SourceSyntaxTokenizer.tokenizeIncrementally(
            previous: previous,
            text: newText,
            language: .razor,
            editedLineRange: 3..<4
        )
        #expect(closed.tokenization == SourceSyntaxTokenizer.tokenizeDocument(text: newText, language: .razor))
        #expect(closed.tokenization.lines.last?.tokens.allSatisfy { $0.kind != .comment } == true)
    }

    // MARK: - Loader

    @Test("Workspace loader tokenizes new documents with the active plugin state")
    func loaderRespectsPluginState() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-plugin-loader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let markdownURL = root.appendingPathComponent("NOTES.md")
        try "# Note\n".write(to: markdownURL, atomically: true, encoding: .utf8)
        let typeScriptURL = root.appendingPathComponent("app.ts")
        try "const value: string = \"x\";\n".write(to: typeScriptURL, atomically: true, encoding: .utf8)

        let enabled = LanguagePluginState(enabled: [.csharp, .razor, .markdown])
        let note = try FileSystemWorkspaceLoader.loadDocumentSync(
            at: markdownURL,
            id: "note",
            workspaceTitle: root.lastPathComponent,
            folderPath: [],
            iconKind: FileSystemWorkspaceLoader.fileIconKind(for: markdownURL),
            pluginState: enabled
        )
        #expect(note.language == "Markdown")
        #expect(note.codeLines.flatMap(\.tokens).contains { $0.kind == .method })

        let disabledNote = try FileSystemWorkspaceLoader.loadDocumentSync(
            at: markdownURL,
            id: "note",
            workspaceTitle: root.lastPathComponent,
            folderPath: [],
            iconKind: FileSystemWorkspaceLoader.fileIconKind(for: markdownURL),
            pluginState: LanguagePluginState(enabled: [.csharp, .razor])
        )
        #expect(disabledNote.language == "Markdown")
        #expect(disabledNote.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain })

        let typeScript = try FileSystemWorkspaceLoader.loadDocumentSync(
            at: typeScriptURL,
            id: "ts",
            workspaceTitle: root.lastPathComponent,
            folderPath: [],
            iconKind: FileSystemWorkspaceLoader.fileIconKind(for: typeScriptURL),
            pluginState: LanguagePluginState(enabled: [.csharp, .razor, .markdown, .typescript])
        )
        #expect(typeScript.language == "TypeScript")
        #expect(typeScript.codeLines.flatMap(\.tokens).contains { $0.kind == .keyword })
        let typeScriptDisabled = try FileSystemWorkspaceLoader.loadDocumentSync(
            at: typeScriptURL,
            id: "ts",
            workspaceTitle: root.lastPathComponent,
            folderPath: [],
            iconKind: FileSystemWorkspaceLoader.fileIconKind(for: typeScriptURL),
            pluginState: LanguagePluginState(enabled: [.csharp, .razor, .markdown])
        )
        #expect(typeScriptDisabled.language == "TypeScript")
        #expect(typeScriptDisabled.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain })
    }
}
