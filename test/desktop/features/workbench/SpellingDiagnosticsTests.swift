import Foundation
@testable import MinkFeatures
import Testing

@Suite("Offline spelling diagnostics (#91)")
@MainActor
struct SpellingDiagnosticsTests {
    // MARK: - Helpers

    private func makeModel(debounce: Duration = .milliseconds(10)) -> WorkbenchViewModel {
        let model = WorkbenchViewModel()
        model.spellingDiagnostics.debounce = debounce
        return model
    }

    private func makeDocument(
        id: String,
        fileName: String,
        path: String?,
        text: String,
        iconKind: WorkspaceTreeIconKind = .fileText
    ) -> WorkbenchDocument {
        var document = WorkbenchDocument(id: id, fileName: fileName, iconKind: iconKind)
        document.fileURL = path.map { URL(fileURLWithPath: $0) }
        document.editableText = text
        return document
    }

    private func waitFor(
        timeout: Duration = .seconds(20),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + max(timeout, loadedRunTimeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return condition()
    }

    private func spellingIssues(in model: WorkbenchViewModel) -> [WorkbenchDiagnostic] {
        model.issues.filter { $0.source == "Spelling" }
    }

    // MARK: - Optional default and publishing

    @Test("Spelling diagnostics are optional and stay off by default")
    func disabledByDefault() async throws {
        let model = makeModel()
        #expect(!model.editorSpellingEnabled)
        #expect(!model.spellingDiagnostics.isEnabled)
        model.presentDocument(makeDocument(
            id: "notes",
            fileName: "README.md",
            path: "/tmp/README.md",
            text: "Hi 😀 recieve\n"
        ))
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.issues.isEmpty)
    }

    @Test("Enabling spelling reports exact UTF-16 fields and resolves an inline marker")
    func enablingReportsLocatedSpellingDiagnostic() async throws {
        let model = makeModel()
        let text = "Hi 😀 recieve\n"
        model.presentDocument(makeDocument(
            id: "notes",
            fileName: "README.md",
            path: "/tmp/README.md",
            text: text
        ))
        #expect(model.issues.isEmpty)

        model.setEditorSpellingEnabled(true)
        #expect(model.editorSpellingEnabled)
        #expect(model.spellingDiagnostics.isEnabled)

        let reported = await waitFor { !spellingIssues(in: model).isEmpty }
        try #require(reported)
        let issue = try #require(spellingIssues(in: model).first)

        #expect(issue.code == "SPELL")
        #expect(issue.source == "Spelling")
        #expect(issue.severity == .info)
        #expect(issue.message == "Unknown word 'recieve'. Did you mean 'receive'?")
        #expect(issue.fileName == "README.md")
        #expect(issue.line == 1)
        #expect(issue.column == 7)
        #expect(issue.endLine == 1)
        #expect(issue.endColumn == 14)
        #expect(issue.path == "/tmp/README.md")
        #expect(issue.detail == "README.md   ›   Line 1      recieve → receive")
        #expect(issue.id.hasPrefix("spell|notes|"))
        #expect(issue.isSpelling)

        let markers = DocumentDiagnosticMarkers.markers(for: [issue], in: text as NSString)
        let marker = try #require(markers.first)
        #expect(marker.isSpelling)
        #expect(marker.characterRange == NSRange(location: 6, length: 7))
        #expect((text as NSString).substring(with: marker.characterRange) == "recieve")
    }

    // MARK: - Coexistence

    @Test("Correcting a word withdraws only the spelling finding on a shared line")
    func correctingWordPreservesCompilerDiagnostic() async throws {
        let model = makeModel()
        model.setEditorSpellingEnabled(true)
        let path = "/tmp/README.md"
        let compiler = WorkbenchDiagnostic(
            id: "roslyn-shared",
            code: "CS1525",
            message: "Invalid expression term",
            fileName: "README.md",
            line: 1,
            severity: .error,
            source: "Roslyn",
            column: 7,
            endLine: 1,
            endColumn: 14,
            path: path
        )
        model.issues = [compiler]
        model.presentDocument(makeDocument(
            id: "notes",
            fileName: "README.md",
            path: path,
            text: "Hi 😀 recieve\n"
        ))

        let bothPresent = await waitFor {
            spellingIssues(in: model).count == 1 && model.issues.contains(compiler)
        }
        try #require(bothPresent)
        #expect(model.issues.count == 2)

        model.editDocument("notes", text: "Hi 😀 receive\n")
        let spellingWithdrawn = await waitFor { spellingIssues(in: model).isEmpty }
        #expect(spellingWithdrawn)
        #expect(model.issues == [compiler])
    }

    @Test("Disabling spelling clears only spelling rows and cancels pending work")
    func disablingClearsOnlySpelling() async throws {
        let model = makeModel()
        model.setEditorSpellingEnabled(true)
        let path = "/tmp/README.md"
        let others = [
            WorkbenchDiagnostic(id: "roslyn-1", code: "CS1525", message: "Roslyn", fileName: "README.md", line: 1, source: "Roslyn", path: path),
            WorkbenchDiagnostic(id: "build-1", code: "CS0001", message: "Build", fileName: "README.md", line: 1, source: "Build", path: path),
            WorkbenchDiagnostic(id: "xml-1", code: "XML001", message: "XML", fileName: "README.md", line: 1, source: "XML", path: path),
            WorkbenchDiagnostic(id: "ts-1", code: "TS2322", message: "TypeScript", fileName: "README.md", line: 1, source: "TypeScript", path: path),
            WorkbenchDiagnostic(id: "yaml-1", code: "YAML001", message: "YAML", fileName: "README.md", line: 1, source: "YAML", path: path),
        ]
        model.issues = others
        model.presentDocument(makeDocument(
            id: "notes",
            fileName: "README.md",
            path: path,
            text: "Hi 😀 recieve\n"
        ))

        let reported = await waitFor { !spellingIssues(in: model).isEmpty }
        try #require(reported)
        #expect(model.issues.count == others.count + 1)

        model.setEditorSpellingEnabled(false)
        #expect(!model.editorSpellingEnabled)
        #expect(spellingIssues(in: model).isEmpty)
        for other in others {
            #expect(model.issues.contains(other))
        }
        #expect(model.activeDocument?.editableText == "Hi 😀 recieve\n")

        // Re-enable, queue another pass, then disable before the debounce elapses.
        model.spellingDiagnostics.debounce = .milliseconds(60)
        model.setEditorSpellingEnabled(true)
        model.editDocument("notes", text: "Hi 😀 seperate\n")
        model.setEditorSpellingEnabled(false)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(spellingIssues(in: model).isEmpty)
        for other in others {
            #expect(model.issues.contains(other))
        }
    }

    // MARK: - Custom words and Markdown regions

    @Test("Custom words suppress domain terms and re-evaluate open documents")
    func customWordsSuppressKnownTerms() async throws {
        let model = makeModel()
        model.setEditorSpellingEnabled(true)
        model.presentDocument(makeDocument(
            id: "notes",
            fileName: "README.md",
            path: "/tmp/README.md",
            text: "minkzinvok recieve\n"
        ))

        let bothReported = await waitFor { spellingIssues(in: model).count == 2 }
        try #require(bothReported)

        model.setEditorSpellingCustomWords(["  MinkZinvok ", "minkzinvok"])
        let suppressed = await waitFor {
            let issues = spellingIssues(in: model)
            return issues.count == 1 && !issues.contains { $0.detail.contains("minkzinvok") }
        }
        #expect(suppressed)
        let remaining = try #require(spellingIssues(in: model).first)
        #expect(remaining.detail == "README.md   ›   Line 1      recieve → receive")

        // Clearing the custom words re-evaluates and reports the domain term again.
        model.setEditorSpellingCustomWords([])
        let restored = await waitFor { spellingIssues(in: model).count == 2 }
        #expect(restored)
    }

    @Test("Markdown fenced code is skipped while prose is checked")
    func markdownFencesAreSkipped() async throws {
        let model = makeModel()
        model.setEditorSpellingEnabled(true)
        let text = """
        # Title

        ```text
        recieve
        ```

        seperate
        """
        model.presentDocument(makeDocument(
            id: "notes",
            fileName: "README.md",
            path: "/tmp/README.md",
            text: text
        ))

        let reported = await waitFor { !spellingIssues(in: model).isEmpty }
        try #require(reported)
        try? await Task.sleep(for: .milliseconds(80))
        let issues = spellingIssues(in: model)
        #expect(issues.count == 1)
        let issue = try #require(issues.first)
        #expect(issue.detail == "README.md   ›   Line 7      seperate → separate")
        #expect(issue.line == 7)
        #expect(issue.column == 1)
        #expect(issue.endColumn == 9)
    }

    @Test("Oversized documents are skipped to bound spelling work")
    func oversizedDocumentsAreSkipped() async throws {
        let model = makeModel()
        model.setEditorSpellingEnabled(true)
        let huge = "recieve " + String(repeating: "word ", count: 140_000)
        model.presentDocument(makeDocument(
            id: "big",
            fileName: "big.md",
            path: "/tmp/big.md",
            text: huge
        ))
        try? await Task.sleep(for: .milliseconds(160))
        #expect(spellingIssues(in: model).isEmpty)
    }
}
