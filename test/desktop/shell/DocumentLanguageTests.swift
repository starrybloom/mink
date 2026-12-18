import Foundation
import MinkFeatures
@testable import MinkShell
import Testing

@Suite("Document language resolution (#47)")
@MainActor
struct DocumentLanguageTests {
    @Test("Extensions resolve case-insensitively to the same language")
    func caseInsensitiveExtensions() {
        #expect(DocumentLanguage(fileName: "Program.cs") == .csharp)
        #expect(DocumentLanguage(fileName: "PROGRAM.CS") == .csharp)
        #expect(DocumentLanguage(fileName: "Program.Cs") == .csharp)
        #expect(DocumentLanguage(fileName: "Program.CS").displayName == "C#")

        #expect(DocumentLanguage(fileName: "App.csproj") == .msbuild)
        #expect(DocumentLanguage(fileName: "APP.CSPROJ") == .msbuild)
        #expect(DocumentLanguage(fileName: "App.CSPROJ").displayName == "MSBuild")

        #expect(DocumentLanguage(fileName: "App.sln") == .solution)
        #expect(DocumentLanguage(fileName: "APP.SLN") == .solution)
        #expect(DocumentLanguage(fileName: "Directory.props") == .xml)
        #expect(DocumentLanguage(fileName: "Directory.PROPS") == .xml)
        #expect(DocumentLanguage(fileName: "Directory.targets") == .xml)
        #expect(DocumentLanguage(fileName: "app.config") == .xml)
        #expect(DocumentLanguage(fileName: "App.XML") == .xml)
        #expect(DocumentLanguage(fileName: "App.XML").displayName == "XML")

        #expect(DocumentLanguage(fileName: "settings.json") == .json)
        #expect(DocumentLanguage(fileName: "SETTINGS.JSON") == .json)
        #expect(DocumentLanguage(fileName: "workflow.yml") == .yaml)
        #expect(DocumentLanguage(fileName: "workflow.YAML") == .yaml)
        #expect(DocumentLanguage(fileName: "README.md") == .markdown)
        #expect(DocumentLanguage(fileName: "README.MD") == .markdown)
        #expect(DocumentLanguage(fileName: "App.swift") == .swift)
        #expect(DocumentLanguage(fileName: "APP.SWIFT") == .swift)
        #expect(DocumentLanguage(fileName: "main.rs") == .rust)
        #expect(DocumentLanguage(fileName: "MAIN.RS") == .rust)

        #expect(DocumentLanguage(fileName: ".gitignore") == .git)
        #expect(DocumentLanguage(fileName: ".GITIGNORE") == .git)
        #expect(DocumentLanguage(fileName: ".editorconfig") == .editorConfig)
        #expect(DocumentLanguage(fileName: ".EDITORCONFIG") == .editorConfig)
    }

    @Test("Unknown formats resolve to editable plain text")
    func unknownFormatsRemainPlainText() {
        let unknown = DocumentLanguage(fileName: "archive.unknown")
        #expect(unknown == .plainText)
        #expect(unknown.displayName == "Plain Text")
        #expect(DocumentLanguage(fileName: "ARCHIVE.UNKNOWN") == .plainText)
        #expect(DocumentLanguage(fileName: "Makefile") == .plainText)
        #expect(DocumentLanguage(fileName: "Notes.txt") == .plainText)

        var document = WorkbenchDocument(
            id: "archive",
            fileName: "archive.unknown",
            iconKind: .csharp
        )
        #expect(document.language == "Plain Text")
        #expect(document.documentLanguage == .plainText)
        document.baseline = try? DocumentFile(data: Data())
        document.editableText = ""
        let model = WorkbenchViewModel()
        model.presentDocument(document)
        model.editDocument("archive", text: "class StillEditable {}")
        #expect(model.documents["archive"]?.editableText == "class StillEditable {}")
        #expect(model.documents["archive"]?.isDirty == true)
    }

    @Test("Documents and tokenizer derive language from the same resolver")
    func documentAndTokenizerAgree() {
        let csharp = WorkbenchDocument(
            id: "program",
            fileName: "PROGRAM.CS",
            iconKind: .fileText
        )
        #expect(csharp.language == "C#")
        #expect(csharp.documentLanguage == .csharp)

        let project = WorkbenchDocument(
            id: "project",
            fileName: "App.CSPROJ",
            iconKind: .fileText
        )
        #expect(project.language == "MSBuild")
        #expect(project.documentLanguage == .msbuild)

        let plain = WorkbenchDocument(
            id: "plain",
            fileName: "NOTES.UNKNOWN",
            iconKind: .fileText
        )
        #expect(plain.language == "Plain Text")
        #expect(plain.documentLanguage == .plainText)

        #expect(SourceSyntaxTokenizer.Language(fileName: "PROGRAM.CS") == .csharp)
        #expect(SourceSyntaxTokenizer.Language(fileName: "App.CSPROJ") == .xml)
        #expect(SourceSyntaxTokenizer.Language(fileName: "NOTES.UNKNOWN") == .plain)
        #expect(SourceSyntaxTokenizer.Language(fileExtension: "CS") == .csharp)

        let csharpLines = SourceSyntaxTokenizer.tokenize(
            text: "public string Name = \"Mink\"; // greet",
            fileName: "PROGRAM.CS"
        )
        let csharpTokens = csharpLines.flatMap(\.tokens)
        #expect(csharpTokens.contains { $0.kind == .keyword && $0.text == "public" })
        #expect(csharpTokens.contains { $0.kind == .string && $0.text == "\"Mink\"" })
        #expect(csharpTokens.contains { $0.kind == .comment && $0.text == "// greet" })

        let xmlLines = SourceSyntaxTokenizer.tokenize(
            text: "<Project Sdk=\"Microsoft.NET.Sdk\"><!-- note --></Project>",
            fileName: "App.CSPROJ"
        )
        let xmlTokens = xmlLines.flatMap(\.tokens)
        #expect(xmlTokens.contains { $0.kind == .keyword && $0.text == "Project" })
        #expect(xmlTokens.contains { $0.kind == .string && $0.text == "\"Microsoft.NET.Sdk\"" })
        #expect(xmlTokens.contains { $0.kind == .comment && $0.text == "<!-- note -->" })

        let plainLines = SourceSyntaxTokenizer.tokenize(
            text: "public class Hidden {} // not a comment",
            fileName: "NOTES.UNKNOWN"
        )
        let plainTokens = plainLines.flatMap(\.tokens)
        #expect(!plainTokens.isEmpty)
        #expect(plainTokens.allSatisfy { $0.kind == .plain })
    }

    @Test("ViewModel recomputes language on open, rename and recovery updates")
    func viewModelRecomputesLanguage() throws {
        let model = WorkbenchViewModel()
        var document = WorkbenchDocument(
            id: "doc",
            fileName: "Notes.txt",
            iconKind: .fileText,
            language: "C#"
        )
        document.baseline = try? DocumentFile(data: Data())
        document.editableText = ""
        model.presentDocument(document)
        #expect(model.documents["doc"]?.language == "Plain Text")

        var renamed = try #require(model.documents["doc"])
        renamed.fileName = "PROGRAM.CS"
        model.updateFile(renamed)
        #expect(model.documents["doc"]?.language == "C#")

        var renamedAgain = try #require(model.documents["doc"])
        renamedAgain.fileName = "App.CSPROJ"
        model.updateDocument(renamedAgain)
        #expect(model.documents["doc"]?.language == "MSBuild")

        var renamedToMarkdown = try #require(model.documents["doc"])
        renamedToMarkdown.fileName = "README.MD"
        model.updateDocument(renamedToMarkdown)
        #expect(model.documents["doc"]?.language == "Markdown")

        var renamedToUnknown = try #require(model.documents["doc"])
        renamedToUnknown.fileName = "notes.weird"
        model.updateFile(renamedToUnknown)
        #expect(model.documents["doc"]?.language == "Plain Text")
    }

    @Test("Reopening and Save As with a new extension recompute language")
    func reopeningAndSaveAsRecomputeLanguage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-language-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("PROGRAM.CS")
        try "public class Program {}\n".write(to: source, atomically: true, encoding: .utf8)
        let shell = DesktopShellState(openingMode: .asynchronous)
        let model = shell.workbenchViewModel
        #expect(await shell.openStandaloneDocumentAsync(at: source))
        #expect(model.activeDocument?.language == "C#")

        let project = root.appendingPathComponent("Project.CSPROJ")
        shell.chooseDestination = { _, _ in project }
        shell.newFile()
        model.editDocument(try #require(model.activeDocumentId), text: "<Project />")
        #expect(shell.saveActiveDocumentAs())
        await shell.savingTask?.value
        #expect(model.activeDocument?.language == "MSBuild")

        let markdown = root.appendingPathComponent("README.MD")
        shell.chooseDestination = { _, _ in markdown }
        #expect(shell.saveActiveDocumentAs())
        await shell.savingTask?.value
        #expect(model.activeDocument?.language == "Markdown")

        // Reopening a renamed file resolves its language again.
        let reopenedShell = DesktopShellState(openingMode: .asynchronous)
        #expect(await reopenedShell.openStandaloneDocumentAsync(at: project))
        #expect(reopenedShell.workbenchViewModel.activeDocument?.language == "MSBuild")
    }
}
