import Foundation
@testable import MinkFeatures
import Testing

extension DesktopAppKitTestSuite {
// Keep timed MainActor publication checks separate from AppKit run-loop drains.
@Suite("Project XML validation (#59)")
@MainActor
struct ProjectXMLValidationTests {
    // MARK: - Helpers

    private func failure(in text: String) throws -> ProjectXMLFailure {
        try #require(ProjectXMLValidator.failure(in: text))
    }

    private func makeModel(debounce: Duration = .milliseconds(10)) -> WorkbenchViewModel {
        let model = WorkbenchViewModel()
        model.projectXML.debounce = debounce
        return model
    }

    private func makeDocument(
        id: String = "project",
        fileName: String = "App.csproj",
        path: String? = "/tmp/App.csproj",
        text: String,
        revision: Int = 0
    ) -> WorkbenchDocument {
        var document = WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: .fileCog,
            lineEnding: "LF",
            recoveryRevision: revision
        )
        document.fileURL = path.map { URL(fileURLWithPath: $0) }
        document.editableText = text
        return document
    }

    private func waitForXMLCondition(
        timeout: Duration = .seconds(15),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return condition()
    }

    // MARK: - Well-formedness

    @Test("Well-formed project XML keeps unknown properties valid")
    func wellFormedUnknownPropertiesRemainValid() {
        let text = """
        <?xml version="1.0" encoding="utf-8"?>
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <TargetFramework>net10.0</TargetFramework>
            <X-UnknownProperty Condition="'$(Configuration)' == 'Debug'">anything $(StillNotEvaluated)</X-UnknownProperty>
          </PropertyGroup>
          <ItemGroup>
            <MadeUpElement Include="value" Other="a &amp; b" />
            <Compile Include="Program.cs"><!-- 😀 unicode comment --></Compile>
          </ItemGroup>
        </Project>
        """
        #expect(ProjectXMLValidator.failure(in: text) == nil)
        #expect(ProjectXMLValidator.validate(text) == .valid)
    }

    @Test("Unclosed tag reports its opening tag location in UTF-16 coordinates")
    func unclosedTagReportsOpeningLocation() throws {
        let text = "<Project>\r\n  <PropertyGroup>\r\n"
        let failure = try failure(in: text)
        // Line 2 is `  <PropertyGroup>`: `<` is the 3rd UTF-16 unit and the
        // exclusive end after `>` is column 18.
        #expect(failure.start == ProjectXMLPosition(line: 2, column: 3))
        #expect(failure.end == ProjectXMLPosition(line: 2, column: 18))
        #expect(failure.message.contains("PropertyGroup"))
        #expect(failure.message.localizedCaseInsensitiveContains("not closed"))
    }

    @Test("Mismatched closing tag points at the closing tag after non-ASCII text")
    func mismatchedClosingTagUsesUTF16Column() throws {
        let line = "  <PropertyGroup><!-- 😀 --><TargetFramework>net10.0</PropertyGroup>"
        let text = "<Project>\n\(line)\n</Project>"
        let range = (line as NSString).range(of: "</PropertyGroup>", options: .backwards)
        let startColumn = range.location + 1
        let endColumn = NSMaxRange(range) + 1
        let failure = try failure(in: text)
        #expect(failure.start == ProjectXMLPosition(line: 2, column: startColumn))
        #expect(failure.end == ProjectXMLPosition(line: 2, column: endColumn))
        #expect(failure.message.contains("PropertyGroup"))
        #expect(failure.message.contains("TargetFramework"))
    }

    @Test("Malformed attribute reports the attribute location")
    func malformedAttributeReportsLocation() throws {
        let line = "  <PropertyGroup Include=net10.0 />"
        let text = "<Project>\n\(line)\n</Project>"
        let includeRange = (line as NSString).range(of: "Include")
        let failure = try failure(in: text)
        #expect(failure.start == ProjectXMLPosition(line: 2, column: includeRange.location + 1))
        #expect(failure.end.line == 2)
        #expect(failure.end.column > failure.start.column)
        #expect(failure.message.localizedCaseInsensitiveContains("quoted"))
    }

    @Test("Unescaped '<' in a quoted attribute value is located at the attribute")
    func unescapedAngleBracketInAttribute() throws {
        let line = "    <TargetFramework Include=\"net10.0></TargetFramework>"
        let text = "<Project>\n  <PropertyGroup>\n\(line)\n  </PropertyGroup>\n</Project>"
        let includeRange = (line as NSString).range(of: "Include")
        let badRange = (line as NSString).range(of: "<", options: .backwards)
        let failure = try failure(in: text)
        #expect(failure.start == ProjectXMLPosition(line: 3, column: includeRange.location + 1))
        #expect(failure.end.line == 3)
        // The span includes the offending '<' that interrupted the value; its
        // exclusive end is one column after that UTF-16 unit.
        #expect(failure.end.column == badRange.location + 2)
        #expect(failure.message.contains("Include"))
    }

    @Test("Duplicate attributes, bad entities and bad comments are located")
    func syntaxErrorsAreLocated() throws {
        let duplicateText = "<Project Sdk=\"a\" Sdk=\"b\" />"
        let duplicate = try failure(in: duplicateText)
        #expect(duplicate.start == ProjectXMLPosition(line: 1, column: 18))
        #expect(duplicate.message.contains("Duplicate attribute"))
        #expect(duplicate.message.contains("Sdk"))

        let entityText = "<Project>\n  <PropertyGroup><Foo>&broken</Foo></PropertyGroup>\n</Project>"
        let entityLine = "  <PropertyGroup><Foo>&broken</Foo></PropertyGroup>"
        let entityStart = (entityLine as NSString).range(of: "&").location
        let entity = try failure(in: entityText)
        #expect(entity.start == ProjectXMLPosition(line: 2, column: entityStart + 1))
        #expect(entity.message.localizedCaseInsensitiveContains("entity"))

        let commentText = "<Project>\n<!-- a -- b -->\n</Project>"
        let comment = try failure(in: commentText)
        #expect(comment.start.line == 2)
        #expect(comment.start.column == 8)
        #expect(comment.message.contains("--"))
    }

    @Test("External entities are never resolved and project properties are not evaluated")
    func externalEntitiesAreNotResolved() {
        let text = """
        <!DOCTYPE Project [
          <!ENTITY xxe SYSTEM "file:///tmp/mink-xml-validation-must-not-be-read.txt">
          <!ENTITY local "<Project>">
        ]>
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <UnknownProperty>&xxe; &local; $(NotEvaluated)</UnknownProperty>
          </PropertyGroup>
        </Project>
        """
        #expect(ProjectXMLValidator.failure(in: text) == nil)
        #expect(ProjectXMLValidator.validate(text) == .valid)
    }

    @Test("Empty or whitespace-only XML reports a missing root element")
    func missingRootElement() throws {
        let failure = try failure(in: "  \n\t")
        #expect(failure.start == ProjectXMLPosition(line: 1, column: 1))
        #expect(failure.message.localizedCaseInsensitiveContains("root"))
    }

    @Test("Attribute columns count preceding non-ASCII text in UTF-16 units")
    func attributeAfterEmojiUsesUTF16Column() throws {
        let line = "  <!-- 😀 --><PropertyGroup Include=net10.0 />"
        let text = "<Project>\n\(line)\n</Project>"
        let includeRange = (line as NSString).range(of: "Include")
        let failure = try failure(in: text)
        #expect(failure.start == ProjectXMLPosition(line: 2, column: includeRange.location + 1))
        #expect(failure.message.localizedCaseInsensitiveContains("quoted"))
    }

    @Test("Oversized XML is skipped to bound work on typing pauses")
    func oversizedXMLIsSkipped() {
        let huge = "<Project>" + String(repeating: " ", count: ProjectXMLValidator.maximumUTF16Length) + "<Broken></Project>"
        #expect(ProjectXMLValidator.failure(in: huge) == nil)
        #expect(ProjectXMLValidator.validate(huge) == .valid)
    }

    @Test("Only project XML file names are handled")
    func handlesProjectXMLFileNames() {
        for name in ["App.csproj", "App.FSPROJ", "App.vbproj", "Directory.Build.props", "Common.targets", "App.xml", "App.config"] {
            #expect(ProjectXMLValidator.handles(fileName: name), "\(name)")
        }
        for name in ["Program.cs", "README.md", "settings.json", "App.sln"] {
            #expect(!ProjectXMLValidator.handles(fileName: name), "\(name)")
        }
    }

    // MARK: - Editor lifecycle

    @Test("Editing unsaved project XML reports located errors and clears them after correction")
    func unsavedEditReportsAndClearsError() async throws {
        let model = makeModel()
        // Restricted workspaces (no trusted tooling / no language service) still
        // receive local XML checks.
        model.configureWorkspaceLsp(workspaceRoot: "/tmp", selectedPath: "/tmp/App.csproj")
        defer { model.closeWorkspaceTools() }
        #expect(model.workspaceTools?.isTrusted != true)

        let document = makeDocument(text: "<Project />")
        model.presentDocument(document)
        model.editDocument("project", text: "<Project>\n  <PropertyGroup>\n</Project>")

        let reported = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reported)
        let issue = try #require(model.issues.first { $0.source == "XML" })
        #expect(issue.severity == .error)
        #expect(issue.line == 3)
        #expect(issue.column == 1)
        #expect(issue.endLine == 3)
        #expect(issue.endColumn == 11)
        #expect(issue.path == "/tmp/App.csproj")
        #expect(issue.message.contains("PropertyGroup"))
        let visible = DocumentDiagnosticMarkers.relevantDiagnostics(
            in: model.issues, documentPath: issue.path, fileName: issue.fileName
        )
        #expect(visible == [issue])

        model.editDocument("project", text: "<Project>\n  <PropertyGroup>\n  </PropertyGroup>\n</Project>")
        let cleared = await waitForXMLCondition {
            !model.issues.contains { $0.source == "XML" }
        }
        #expect(cleared)
    }

    @Test("Opening malformed project XML after a pause reports a located error")
    func openingMalformedXMLReportsError() async throws {
        let model = makeModel()
        let malformed = "<Project>\n  <PropertyGroup Include=net10.0 />\n</Project>"
        model.presentDocument(makeDocument(text: malformed))
        let reported = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reported)
        let issue = try #require(model.issues.first { $0.source == "XML" })
        #expect(issue.line == 2)
        #expect(issue.column == 18)
    }

    @Test("XML diagnostics replace only previous XML entries and preserve other sources")
    func preservesOtherDiagnosticSources() async throws {
        let model = makeModel()
        let roslyn = WorkbenchDiagnostic(
            id: "roslyn-a",
            code: "CS1525",
            message: "Roslyn problem",
            fileName: "App.csproj",
            line: 1,
            source: "Roslyn",
            path: "/tmp/App.csproj"
        )
        let build = WorkbenchDiagnostic(
            id: "build-a",
            code: "MSB1009",
            message: "Build problem",
            fileName: "App.csproj",
            line: 1,
            source: "Build",
            path: "/tmp/App.csproj"
        )
        model.presentDocument(makeDocument(text: "<Project />"))
        model.issues = [roslyn, build]
        model.editDocument("project", text: "<Project><PropertyGroup></Project>")

        let reported = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reported)
        #expect(model.issues.count == 3)
        #expect(model.issues.contains(roslyn))
        #expect(model.issues.contains(build))
        let xmlIssue = try #require(model.issues.first { $0.source == "XML" })
        model.selectedIssueId = xmlIssue.id

        model.editDocument("project", text: "<Project><PropertyGroup /></Project>")
        let cleared = await waitForXMLCondition {
            !model.issues.contains { source in source.source == "XML" }
        }
        #expect(cleared)
        #expect(model.issues.contains(roslyn))
        #expect(model.issues.contains(build))
        #expect(model.selectedIssueId == nil)

        // Select a non-XML issue, then produce and clear another XML error: the
        // unrelated selection must survive.
        model.selectedIssueId = roslyn.id
        model.editDocument("project", text: "<Project><PropertyGroup></Project>")
        let reportedAgain = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reportedAgain)
        model.editDocument("project", text: "<Project />")
        let clearedAgain = await waitForXMLCondition {
            !model.issues.contains { $0.source == "XML" }
        }
        #expect(clearedAgain)
        #expect(model.selectedIssueId == roslyn.id)
    }

    @Test("Obsolete edits are cancelled and cannot publish stale XML errors")
    func obsoleteValidationIsCancelled() async throws {
        let model = makeModel(debounce: .milliseconds(60))
        model.presentDocument(makeDocument(text: "<Project />"))
        model.editDocument("project", text: "<Project><PropertyGroup></Project>")
        // Replace the malformed text with well-formed text before the pause elapses.
        model.editDocument("project", text: "<Project><PropertyGroup /></Project>")
        try? await Task.sleep(for: .milliseconds(220))
        #expect(!model.issues.contains { $0.source == "XML" })

        // The latest revision is still validated after the pause.
        model.editDocument("project", text: "<Project><PropertyGroup></Project>")
        let reported = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reported)
    }

    @Test("Closing a tab cancels pending checks and clears its XML diagnostics")
    func closingTabClearsXMLDiagnostics() async throws {
        let model = makeModel(debounce: .milliseconds(20))
        model.presentDocument(makeDocument(id: "first", path: "/tmp/App.csproj", text: "<Project />"))
        model.editDocument("first", text: "<Project><PropertyGroup></Project>")
        let reported = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reported)
        model.closeTab("first")
        #expect(!model.issues.contains { $0.source == "XML" })

        // A pending debounce for a second document is cancelled on close.
        model.presentDocument(makeDocument(id: "second", path: "/tmp/Other.csproj", text: "<Project />"))
        model.editDocument("second", text: "<Project><PropertyGroup></Project>")
        model.closeTab("second")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!model.issues.contains { $0.source == "XML" })
    }

    @Test("Clearing the workspace cancels pending XML checks and removes XML diagnostics")
    func clearingWorkspaceCancelsXMLChecks() async throws {
        let model = makeModel(debounce: .milliseconds(40))
        model.presentDocument(makeDocument(text: "<Project />"))
        model.editDocument("project", text: "<Project><PropertyGroup></Project>")
        model.clearDocumentState()
        try? await Task.sleep(for: .milliseconds(140))
        #expect(!model.issues.contains { $0.source == "XML" })
    }

    @Test("XML reports are scoped per document and closing one keeps the others")
    func reportsAreScopedPerDocument() async throws {
        let model = makeModel()
        model.presentDocument(makeDocument(id: "a", fileName: "A.csproj", path: "/tmp/A.csproj", text: "<Project />"))
        model.presentDocument(makeDocument(id: "b", fileName: "B.csproj", path: "/tmp/B.csproj", text: "<Project />"))
        model.presentDocument(makeDocument(id: "untitled", fileName: "Scratch.csproj", path: nil, text: "<Project />"))
        model.editDocument("a", text: "<Project><PropertyGroup></Project>")
        model.editDocument("b", text: "<Project><PropertyGroup></Project>")
        model.editDocument("untitled", text: "<Project><PropertyGroup></Project>")

        let reported = await waitForXMLCondition {
            model.issues.filter { $0.source == "XML" }.count == 3
        }
        try #require(reported)
        let untitledIssue = try #require(model.issues.first { $0.source == "XML" && $0.path == nil })
        #expect(untitledIssue.fileName == "Scratch.csproj")

        model.closeTab("a")
        #expect(!model.issues.contains { $0.source == "XML" && $0.path == "/tmp/A.csproj" })
        #expect(model.issues.contains { $0.source == "XML" && $0.path == "/tmp/B.csproj" })
        #expect(model.issues.contains(untitledIssue))

        model.closeTab("untitled")
        #expect(!model.issues.contains { $0.source == "XML" && $0.path == nil })
        #expect(model.issues.contains { $0.source == "XML" && $0.path == "/tmp/B.csproj" })

        model.closeTab("b")
        #expect(!model.issues.contains { $0.source == "XML" })
    }

    @Test("Revalidating the same finding keeps the row selected")
    func repeatedFindingKeepsSelection() async throws {
        let model = makeModel()
        model.presentDocument(makeDocument(text: "<Project />"))
        model.editDocument("project", text: "<Project><PropertyGroup></Project>")
        let reported = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reported)
        let issue = try #require(model.issues.first { $0.source == "XML" })
        model.selectedIssueId = issue.id

        var updated = try #require(model.documents["project"])
        updated.baseline = try DocumentFile(data: Data((updated.editableText ?? "").utf8))
        model.updateFile(updated)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(model.selectedIssueId == issue.id)
        #expect(model.issues.filter { $0.source == "XML" } == [issue])
    }

    @Test("Non-XML documents are ignored and renaming away from XML clears diagnostics")
    func nonXMLDocumentsAreIgnored() async throws {
        let model = makeModel()
        model.presentDocument(makeDocument(id: "code", fileName: "Program.cs", path: "/tmp/Program.cs", text: "class Program {}"))
        model.editDocument("code", text: "<Project><PropertyGroup></Project>")
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!model.issues.contains { $0.source == "XML" })

        model.presentDocument(makeDocument(id: "project", text: "<Project />"))
        model.editDocument("project", text: "<Project><PropertyGroup></Project>")
        let reported = await waitForXMLCondition {
            model.issues.contains { $0.source == "XML" }
        }
        try #require(reported)

        var renamed = try #require(model.documents["project"])
        renamed.fileName = "notes.txt"
        renamed.fileURL = URL(fileURLWithPath: "/tmp/notes.txt")
        model.updateFile(renamed)
        #expect(!model.issues.contains { $0.source == "XML" })
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!model.issues.contains { $0.source == "XML" })
    }
}
}
