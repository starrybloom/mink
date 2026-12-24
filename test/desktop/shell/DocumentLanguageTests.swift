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

    @Test("Companion language extensions resolve case-insensitively without changing existing formats")
    func companionLanguageExtensions() {
        // #84 XML, MSBuild and Razor families.
        for name in [
            "App.xml", "App.XAML", "Directory.Build.props", "Directory.targets",
            "app.config", "icon.svg", "Strings.resx", "Package.nuspec", "Info.plist",
        ] {
            #expect(DocumentLanguage(fileName: name) == .xml, "\(name)")
        }
        for name in ["App.csproj", "App.FSPROJ", "App.vbproj", "App.proj"] {
            #expect(DocumentLanguage(fileName: name) == .msbuild, "\(name)")
        }
        for name in ["Counter.razor", "Index.CSHTML"] {
            #expect(DocumentLanguage(fileName: name) == .razor, "\(name)")
        }
        #expect(DocumentLanguage.xml.displayName == "XML")
        #expect(DocumentLanguage.msbuild.displayName == "MSBuild")
        #expect(DocumentLanguage.razor.displayName == "Razor")

        // #85 JSON, JSONC, YAML and TOML families.
        #expect(DocumentLanguage(fileName: "settings.json") == .json)
        #expect(DocumentLanguage(fileName: "settings.jsonc") == .jsonc)
        #expect(DocumentLanguage(fileName: "SETTINGS.JSONC") == .jsonc)
        #expect(DocumentLanguage(fileName: "workflow.yaml") == .yaml)
        #expect(DocumentLanguage(fileName: "Cargo.toml") == .toml)
        #expect(DocumentLanguage(fileName: "CARGO.TOML") == .toml)
        #expect(DocumentLanguage.jsonc.displayName == "JSONC")
        #expect(DocumentLanguage.toml.displayName == "TOML")

        // #86 HTML, CSS, JavaScript, JSX, TypeScript and TSX families.
        for name in ["index.html", "page.HTM"] {
            #expect(DocumentLanguage(fileName: name) == .html, "\(name)")
        }
        for name in ["site.css", "theme.scss", "mixins.less"] {
            #expect(DocumentLanguage(fileName: name) == .css, "\(name)")
        }
        for name in ["app.js", "module.mjs", "legacy.cjs"] {
            #expect(DocumentLanguage(fileName: name) == .javascript, "\(name)")
        }
        #expect(DocumentLanguage(fileName: "App.jsx") == .jsx)
        for name in ["App.ts", "App.mts", "App.cts"] {
            #expect(DocumentLanguage(fileName: name) == .typescript, "\(name)")
        }
        #expect(DocumentLanguage(fileName: "App.tsx") == .tsx)
        #expect(DocumentLanguage(fileName: "APP.TSX") == .tsx)
        #expect(DocumentLanguage.html.displayName == "HTML")
        #expect(DocumentLanguage.css.displayName == "CSS")
        #expect(DocumentLanguage.javascript.displayName == "JavaScript")
        #expect(DocumentLanguage.jsx.displayName == "JSX")
        #expect(DocumentLanguage.tsx.displayName == "TSX")

        // #87 Markdown family.
        for name in ["README.md", "guide.markdown", "page.mdx"] {
            #expect(DocumentLanguage(fileName: name) == .markdown, "\(name)")
        }

        // #88 SQL, GraphQL and Protobuf families.
        #expect(DocumentLanguage(fileName: "schema.sql") == .sql)
        #expect(DocumentLanguage(fileName: "query.graphql") == .graphql)
        #expect(DocumentLanguage(fileName: "query.gql") == .graphql)
        #expect(DocumentLanguage(fileName: "invoice.proto") == .protobuf)
        #expect(DocumentLanguage.sql.displayName == "SQL")
        #expect(DocumentLanguage.graphql.displayName == "GraphQL")
        #expect(DocumentLanguage.protobuf.displayName == "Protocol Buffers")

        // #89 Shell, Dockerfile and Patch families.
        for name in [
            "build.sh", "run.BASH", "env.zsh", "init.ksh", ".bashrc", ".zshrc", ".profile",
            ".BASHRC", ".PROFILE",
        ] {
            #expect(DocumentLanguage(fileName: name) == .shell, "\(name)")
        }
        for name in [
            "Dockerfile", "DOCKERFILE", "Dockerfile.prod", "api.Dockerfile", "API.DOCKERFILE",
        ] {
            #expect(DocumentLanguage(fileName: name) == .dockerfile, "\(name)")
        }
        #expect(DocumentLanguage(fileName: "changes.patch") == .patch)
        #expect(DocumentLanguage(fileName: "changes.diff") == .patch)
        #expect(DocumentLanguage(fileName: "CHANGES.DIFF") == .patch)
        #expect(DocumentLanguage.shell.displayName == "Shell")
        #expect(DocumentLanguage.dockerfile.displayName == "Dockerfile")
        #expect(DocumentLanguage.patch.displayName == "Patch")

        // Existing plain-text resolutions stay intact.
        #expect(DocumentLanguage(fileName: "Makefile") == .plainText)
        #expect(DocumentLanguage(fileName: "Notes.txt") == .plainText)
        #expect(DocumentLanguage(fileName: "README") == .plainText)
    }

    @Test("Language override takes precedence over file-name resolution")
    func languageOverride() {
        let document = WorkbenchDocument(
            id: "override",
            fileName: "Notes.txt",
            iconKind: .fileText
        )
        #expect(document.languageOverride == nil)
        #expect(document.documentLanguage == .plainText)

        var overridden = document
        overridden.languageOverride = .json
        #expect(overridden.documentLanguage == .json)

        let constructed = WorkbenchDocument(
            id: "override-init",
            fileName: "Notes.txt",
            iconKind: .fileText,
            languageOverride: .toml
        )
        #expect(constructed.documentLanguage == .toml)
        #expect(constructed.language == "TOML")
    }

    @Test("LSP language identifiers cover companion languages")
    func lspIdentifiers() {
        #expect(DocumentLanguage.jsonc.lspLanguageIdentifier == "jsonc")
        #expect(DocumentLanguage.toml.lspLanguageIdentifier == "toml")
        #expect(DocumentLanguage.html.lspLanguageIdentifier == "html")
        #expect(DocumentLanguage.css.lspLanguageIdentifier == "css")
        #expect(DocumentLanguage.javascript.lspLanguageIdentifier == "javascript")
        #expect(DocumentLanguage.jsx.lspLanguageIdentifier == "javascriptreact")
        #expect(DocumentLanguage.typescript.lspLanguageIdentifier == "typescript")
        #expect(DocumentLanguage.tsx.lspLanguageIdentifier == "typescriptreact")
        #expect(DocumentLanguage.sql.lspLanguageIdentifier == "sql")
        #expect(DocumentLanguage.graphql.lspLanguageIdentifier == "graphql")
        #expect(DocumentLanguage.protobuf.lspLanguageIdentifier == "protobuf")
        #expect(DocumentLanguage.shell.lspLanguageIdentifier == "shellscript")
        #expect(DocumentLanguage.dockerfile.lspLanguageIdentifier == "dockerfile")
        #expect(DocumentLanguage.patch.lspLanguageIdentifier == "diff")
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
        #expect(xmlTokens.contains { $0.kind == .tag && $0.text == "Project" })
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
