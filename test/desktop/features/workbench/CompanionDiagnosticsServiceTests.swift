import Foundation
import MinkLsp
@testable import MinkFeatures
import Testing

private final class CompanionTestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Int] = [:]

    func increment(_ key: String) {
        lock.withLock { storage[key, default: 0] += 1 }
    }

    func calls(_ key: String) -> Int {
        lock.withLock { storage[key] ?? 0 }
    }

    var total: Int {
        lock.withLock { storage.values.reduce(0, +) }
    }
}

@Suite("Companion diagnostics (#84–#90)", .serialized)
@MainActor
struct CompanionDiagnosticsServiceTests {
    // MARK: - Helpers

    private func makeModel(debounce: Duration = .milliseconds(10)) -> WorkbenchViewModel {
        let model = WorkbenchViewModel()
        model.companionDiagnostics.debounce = debounce
        model.projectXML.debounce = .milliseconds(10)
        return model
    }

    private func makeDocument(
        id: String,
        fileName: String,
        path: String?,
        text: String,
        iconKind: WorkspaceTreeIconKind = .fileCode,
        revision: Int = 0
    ) -> WorkbenchDocument {
        var document = WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: iconKind,
            recoveryRevision: revision
        )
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

    private func makeTrustedRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-companion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeTrustedModel(
        root: URL,
        plugins: LanguagePluginPreferencesStore? = nil
    ) async -> WorkbenchViewModel {
        let model = plugins.map { WorkbenchViewModel(pluginPreferences: $0) } ?? WorkbenchViewModel()
        let trustStore = FakeWorkspaceTrustStore(trustedPaths: [root.path])
        let provider = FakeWorkspaceToolsProvider(trustStore: trustStore)
        model.configureWorkspaceTools(
            path: root.path,
            selectedPath: root.path,
            storageDir: root.path,
            provider: provider,
            workspaceName: "Workspace"
        )
        _ = await model.workspaceTools?.ensureTrustLoaded()
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)
        return model
    }

    // MARK: - Provider isolation

    @Test("Concurrent web and YAML providers publish independent findings and refresh only their own file")
    func concurrentProvidersIsolateReports() async throws {
        let model = makeModel()
        let tsPath = "/tmp/InvoiceForm.tsx"
        let yamlPath = "/tmp/pipeline.yaml"
        let calls = CompanionTestBox()
        model.companionDiagnostics.providerEvaluator = { text, language, path in
            calls.increment("\(language)|\(path)")
            if language.lowercased().contains("typescript") {
                guard text.contains("count: number = \"x\"") else { return [] }
                return [
                    CompanionDiagnostic(
                        source: "TypeScript",
                        code: "TS2322",
                        message: "Type 'string' is not assignable to type 'number'.",
                        severity: "error",
                        path: path,
                        startLine: 0,
                        startColumn: 4,
                        endLine: 0,
                        endColumn: 9
                    ),
                ]
            }
            if language.lowercased().contains("yaml") {
                guard text.contains("bad: [") else { return [] }
                return [
                    CompanionDiagnostic(
                        source: "YAML",
                        code: "YAML001",
                        message: "Unterminated flow sequence.",
                        severity: "error",
                        path: path,
                        startLine: 1,
                        startColumn: 5,
                        endLine: 1,
                        endColumn: 6
                    ),
                ]
            }
            return []
        }

        model.presentDocument(makeDocument(
            id: "invoice",
            fileName: "InvoiceForm.tsx",
            path: tsPath,
            text: "const count: number = \"x\";\n"
        ))
        model.presentDocument(makeDocument(
            id: "pipeline",
            fileName: "pipeline.yaml",
            path: yamlPath,
            text: "name: demo\nbad: [\n"
        ))

        let bothReported = await waitFor {
            model.issues.contains { $0.source == "TypeScript" }
                && model.issues.contains { $0.source == "YAML" }
        }
        try #require(bothReported)

        let tsIssue = try #require(model.issues.first { $0.source == "TypeScript" })
        #expect(tsIssue.code == "TS2322")
        #expect(tsIssue.message == "Type 'string' is not assignable to type 'number'.")
        #expect(tsIssue.line == 1)
        #expect(tsIssue.column == 5)
        #expect(tsIssue.endLine == 1)
        #expect(tsIssue.endColumn == 10)
        #expect(tsIssue.severity == .error)
        #expect(tsIssue.fileName == "InvoiceForm.tsx")
        #expect(tsIssue.path == tsPath)
        #expect(tsIssue.detail == "InvoiceForm.tsx   ›   Line 1      Type 'string' is not assignable to type 'number'.")
        #expect(tsIssue.source == "TypeScript")

        let yamlIssue = try #require(model.issues.first { $0.source == "YAML" })
        #expect(yamlIssue.code == "YAML001")
        #expect(yamlIssue.line == 2)
        #expect(yamlIssue.column == 6)
        #expect(yamlIssue.endLine == 2)
        #expect(yamlIssue.endColumn == 7)
        #expect(yamlIssue.path == yamlPath)
        #expect(yamlIssue.source == "YAML")
        #expect(model.issues.count == 2)

        // Fixing one file replaces only its own findings and leaves the other report intact.
        let yamlSnapshot = yamlIssue
        model.editDocument("invoice", text: "const count: number = 1;\n")
        let tsCleared = await waitFor {
            !model.issues.contains { $0.source == "TypeScript" }
        }
        #expect(tsCleared)
        #expect(model.issues == [yamlSnapshot])

        // Reintroducing a web error leaves YAML untouched, and fixing YAML clears it alone.
        model.editDocument("invoice", text: "let count: number = \"x\";\n")
        let tsAgain = await waitFor { model.issues.contains { $0.source == "TypeScript" } }
        #expect(tsAgain)
        #expect(model.issues.contains(yamlSnapshot))
        model.editDocument("pipeline", text: "name: demo\nbad: []\n")
        let yamlCleared = await waitFor { !model.issues.contains { $0.source == "YAML" } }
        #expect(yamlCleared)
        #expect(model.issues.contains { $0.source == "TypeScript" })

        // Both providers were evaluated independently for their own documents.
        #expect(calls.calls("typescriptreact|\(tsPath)") >= 1)
        #expect(calls.calls("yaml|\(yamlPath)") >= 1)
    }

    @Test("Switching a document from JSON to JSONC revalidates and clears stale JSON findings")
    func languageSwitchRevalidates() async throws {
        let model = makeModel()
        model.presentDocument(makeDocument(
            id: "settings",
            fileName: "settings.json",
            path: "/tmp/settings.json",
            text: "{\n  // comment\n  \"a\": 1\n}\n",
            iconKind: .braces
        ))

        let reported = await waitFor { model.issues.contains { $0.source == "JSON" } }
        try #require(reported)
        let stale = try #require(model.issues.first { $0.source == "JSON" })
        #expect(stale.code == "JSON001")
        #expect(stale.line == 2)
        let editableBefore = model.documents["settings"]?.editableText
        let dirtyBefore = model.documents["settings"]?.isDirty
        let revisionBefore = model.documents["settings"]?.recoveryRevision

        model.setDocumentLanguage(.jsonc, for: "settings")

        let switched = try #require(model.documents["settings"])
        #expect(switched.languageOverride == .jsonc)
        #expect(switched.language == "JSONC")
        #expect(switched.editableText == editableBefore)
        #expect(switched.isDirty == dirtyBefore)
        #expect(switched.recoveryRevision == revisionBefore)
        #expect(switched.codeLines.contains {
            $0.tokens.contains { $0.kind == .comment && $0.text.contains("//") }
        })

        let cleared = await waitFor { !model.issues.contains { $0.source == "JSON" } }
        #expect(cleared)
    }

    @Test("Renaming an open JSON file to JSONC re-resolves language and re-tokenizes without touching text")
    func renameReResolvesCompanionLanguage() async throws {
        let model = makeModel()
        let text = "{\n  // comment\n  \"a\": 1\n}\n"
        model.presentDocument(makeDocument(
            id: "settings",
            fileName: "settings.json",
            path: "/tmp/settings.json",
            text: text,
            iconKind: .braces
        ))
        let reported = await waitFor { model.issues.contains { $0.source == "JSON" } }
        try #require(reported)
        #expect(model.documents["settings"]?.codeLines.contains {
            $0.tokens.contains { $0.kind == .comment }
        } != true)

        var renamed = try #require(model.documents["settings"])
        renamed.fileName = "settings.jsonc"
        renamed.fileURL = URL(fileURLWithPath: "/tmp/settings.jsonc")
        model.updateDocument(renamed)

        let updated = try #require(model.documents["settings"])
        #expect(updated.language == "JSONC")
        #expect(updated.editableText == text)
        #expect(updated.isDirty == false)
        #expect(updated.codeLines.contains {
            $0.tokens.contains { $0.kind == .comment && $0.text.contains("//") }
        })

        let cleared = await waitFor { !model.issues.contains { $0.source == "JSON" } }
        #expect(cleared)
    }

    @Test("Passive operational documents never invoke companion providers")
    func passiveOperationalFilesDoNotInvokeProvider() async throws {
        let model = makeModel(debounce: .milliseconds(10))
        let calls = CompanionTestBox()
        model.companionDiagnostics.providerEvaluator = { _, language, _ in
            calls.increment(language)
            return [
                CompanionDiagnostic(
                    source: "ShouldNot",
                    code: "X001",
                    message: "Provider must not run.",
                    severity: "error",
                    path: "",
                    startLine: 0,
                    startColumn: 0,
                    endLine: 0,
                    endColumn: 1
                ),
            ]
        }

        let documents: [(id: String, fileName: String, path: String, text: String)] = [
            ("shell", "deploy.sh", "/tmp/deploy.sh", "echo recieve\n"),
            ("docker", "Dockerfile", "/tmp/Dockerfile", "FROM swift\n"),
            ("patch", "fix.diff", "/tmp/fix.diff", "--- a\n+++ b\n"),
            ("sql", "report.sql", "/tmp/report.sql", "SELECT 1;\n"),
            ("graphql", "schema.graphql", "/tmp/schema.graphql", "type Query { ok: Boolean }\n"),
            ("protobuf", "service.proto", "/tmp/service.proto", "syntax = \"proto3\";\n"),
            ("xml", "layout.xml", "/tmp/layout.xml", "<root></root>\n"),
        ]
        for item in documents {
            model.presentDocument(makeDocument(
                id: item.id,
                fileName: item.fileName,
                path: item.path,
                text: item.text
            ))
        }

        try? await Task.sleep(for: .milliseconds(140))
        #expect(calls.total == 0)
        #expect(!model.issues.contains { $0.source == "ShouldNot" })
    }

    @Test("Closing a tab cancels companion checks and preserves other diagnostic sources")
    func closingClearsOnlyCompanionFindings() async throws {
        let model = makeModel(debounce: .milliseconds(20))
        let path = "/tmp/InvoiceForm.tsx"
        model.companionDiagnostics.providerEvaluator = { text, language, path in
            guard language.lowercased().contains("typescript"), text.contains("broken") else { return [] }
            return [
                CompanionDiagnostic(
                    source: "TypeScript",
                    code: "TS2322",
                    message: "Bad type",
                    severity: "error",
                    path: path,
                    startLine: 0,
                    startColumn: 0,
                    endLine: 0,
                    endColumn: 3
                ),
            ]
        }
        let others = [
            WorkbenchDiagnostic(id: "roslyn-1", code: "CS1525", message: "Roslyn", fileName: "InvoiceForm.tsx", line: 1, source: "Roslyn", path: path),
            WorkbenchDiagnostic(id: "build-1", code: "CS0001", message: "Build", fileName: "InvoiceForm.tsx", line: 1, source: "Build", path: path),
            WorkbenchDiagnostic(id: "xml-1", code: "XML001", message: "XML", fileName: "InvoiceForm.tsx", line: 1, source: "XML", path: path),
            WorkbenchDiagnostic(id: "spell-1", code: "SPELL", message: "Spelling", fileName: "InvoiceForm.tsx", line: 1, source: "Spelling", path: path),
        ]
        model.issues = others
        model.presentDocument(makeDocument(
            id: "invoice",
            fileName: "InvoiceForm.tsx",
            path: path,
            text: "broken"
        ))
        let reported = await waitFor { model.issues.contains { $0.source == "TypeScript" } }
        try #require(reported)
        #expect(model.issues.count == 5)

        let calls = CompanionTestBox()
        model.companionDiagnostics.providerEvaluator = { _, language, _ in
            calls.increment(language)
            return []
        }
        model.presentDocument(makeDocument(
            id: "pending",
            fileName: "Pending.tsx",
            path: "/tmp/Pending.tsx",
            text: "broken"
        ))
        model.closeTab("pending")
        model.closeTab("invoice")

        #expect(!model.issues.contains { $0.source == "TypeScript" })
        for other in others {
            #expect(model.issues.contains(other))
        }
        #expect(model.issues.count == 4)
        try? await Task.sleep(for: .milliseconds(120))
        #expect(calls.total == 0, "Closing must cancel the pending companion check")
    }

    @Test("Resetting companion diagnostics cancels pending work and preserves other sources")
    func resetClearsOnlyCompanionFindings() async throws {
        let model = makeModel(debounce: .milliseconds(40))
        let calls = CompanionTestBox()
        model.companionDiagnostics.providerEvaluator = { _, language, path in
            calls.increment(language)
            return [
                CompanionDiagnostic(
                    source: "TypeScript",
                    code: "TS2322",
                    message: "Bad type",
                    severity: "error",
                    path: path,
                    startLine: 0,
                    startColumn: 0,
                    endLine: 0,
                    endColumn: 3
                ),
            ]
        }
        let others = [
            WorkbenchDiagnostic(id: "roslyn-1", code: "CS1525", message: "Roslyn", fileName: "InvoiceForm.tsx", line: 1, source: "Roslyn", path: "/tmp/InvoiceForm.tsx"),
            WorkbenchDiagnostic(id: "build-1", code: "CS0001", message: "Build", fileName: "InvoiceForm.tsx", line: 1, source: "Build", path: "/tmp/InvoiceForm.tsx"),
            WorkbenchDiagnostic(id: "xml-1", code: "XML001", message: "XML", fileName: "InvoiceForm.tsx", line: 1, source: "XML", path: "/tmp/InvoiceForm.tsx"),
            WorkbenchDiagnostic(id: "spell-1", code: "SPELL", message: "Spelling", fileName: "InvoiceForm.tsx", line: 1, source: "Spelling", path: "/tmp/InvoiceForm.tsx"),
        ]
        model.issues = others
        model.presentDocument(makeDocument(
            id: "invoice",
            fileName: "InvoiceForm.tsx",
            path: "/tmp/InvoiceForm.tsx",
            text: "broken"
        ))
        let reported = await waitFor { model.issues.contains { $0.source == "TypeScript" } }
        try #require(reported)

        // Schedule another document and reset before its debounce elapses.
        model.companionDiagnostics.providerEvaluator = { _, language, path in
            calls.increment("pending-\(language)")
            return [
                CompanionDiagnostic(
                    source: "TypeScript",
                    code: "TS2322",
                    message: "Bad type",
                    severity: "error",
                    path: path,
                    startLine: 0,
                    startColumn: 0,
                    endLine: 0,
                    endColumn: 3
                ),
            ]
        }
        model.presentDocument(makeDocument(
            id: "pending",
            fileName: "Pending.tsx",
            path: "/tmp/Pending.tsx",
            text: "broken"
        ))
        model.companionDiagnostics.reset()
        try? await Task.sleep(for: .milliseconds(160))

        #expect(!model.issues.contains { $0.source == "TypeScript" })
        for other in others {
            #expect(model.issues.contains(other))
        }
        #expect(model.issues.count == 4)
        #expect(calls.calls("pending-typescriptreact") == 0)
    }

    @Test("Oversized companion documents are skipped")
    func oversizedDocumentsAreSkipped() async throws {
        let model = makeModel(debounce: .milliseconds(10))
        let calls = CompanionTestBox()
        model.companionDiagnostics.providerEvaluator = { _, language, _ in
            calls.increment(language)
            return []
        }
        let huge = String(repeating: "a", count: 600 * 1024)
        model.presentDocument(makeDocument(
            id: "huge",
            fileName: "huge.yaml",
            path: "/tmp/huge.yaml",
            text: huge
        ))
        try? await Task.sleep(for: .milliseconds(120))
        #expect(calls.total == 0)
    }

    // MARK: - Language workspace routing and provider status (#84–#90)

    @Test("Only C# documents sync to Roslyn and companion documents never start a C# session")
    func onlyCSharpSyncsToRoslyn() async throws {
        let root = try makeTrustedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkbenchViewModel()
        let workspace = LanguageWorkspace(model: model, root: root.path, selectedPath: nil)

        let inputs: [(fileName: String, text: String)] = [
            ("Component.razor", "@code { var broken = \"unterminated }"),
            ("layout.xml", "<root><broken></root>"),
            ("settings.json", "{\"a\": 1}"),
            ("tsconfig.jsonc", "{ // comment\n}"),
            ("pipeline.yaml", "name: [unclosed"),
            ("app.ts", "const value: number = 'x';"),
            ("README.md", "# Title\n"),
            ("report.sql", "SELECT * FROM"),
            ("schema.graphql", "type Query {"),
            ("service.proto", "syntax = \"proto3\";"),
            ("deploy.sh", "if [ -f"),
            ("Dockerfile", "FROM swift"),
            ("fix.diff", "--- a\n+++ b\n"),
        ]
        for input in inputs {
            let url = root.appendingPathComponent(input.fileName)
            var document = WorkbenchDocument(id: input.fileName, fileName: input.fileName)
            document.fileURL = url
            document.editableText = input.text
            workspace.sync(document)
            #expect(workspace.version(for: url.path) == nil, "\(input.fileName) must not sync to Roslyn")
        }
        #expect(workspace.session == nil)

        // Even in a trusted workspace with only companion documents, no Roslyn session starts.
        let trustStore = FakeWorkspaceTrustStore(trustedPaths: [root.path])
        let provider = FakeWorkspaceToolsProvider(trustStore: trustStore)
        model.configureWorkspaceTools(
            path: root.path,
            selectedPath: root.path,
            storageDir: root.path,
            provider: provider,
            workspaceName: "Workspace"
        )
        _ = await model.workspaceTools?.ensureTrustLoaded()
        let yaml = root.appendingPathComponent("pipeline.yaml")
        var yamlDocument = WorkbenchDocument(id: "pipeline.yaml", fileName: "pipeline.yaml")
        yamlDocument.fileURL = yaml
        yamlDocument.editableText = "name: [unclosed"
        model.presentDocument(yamlDocument)
        let trustedWorkspace = LanguageWorkspace(model: model, root: root.path, selectedPath: nil)
        trustedWorkspace.refresh()
        #expect(trustedWorkspace.session == nil)
        model.closeWorkspaceTools()
    }

    @Test("Companion document status reports unavailable providers while keeping local highlighting")
    func unavailableProviderStatus() async throws {
        let root = try makeTrustedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }
        model.languageWorkspace?.companionBinaryProbe = { _ in false }

        var document = WorkbenchDocument(id: "pipeline", fileName: "pipeline.yaml", iconKind: .fileText)
        document.fileURL = root.appendingPathComponent("pipeline.yaml")
        document.editableText = "name: demo\n"
        model.presentDocument(document)

        let status = model.languageStatus
        #expect(status.state == "local")
        #expect(status.isCompanionUnavailable)
        #expect(status.providerName == "YAML")
        #expect(status.language == "YAML")
        #expect(status.detail.contains("yaml-language-server"))
        #expect(status.activeCapabilities.contains("Local syntax highlighting"))
        #expect(status.unavailableCapabilities.contains("Completion and diagnostics"))
        #expect(status.unavailableCapabilities.contains("Go to Definition and Find All References"))
        #expect(model.effectiveLanguage(for: document) == .yaml)
    }

    @Test("Companion document status reports active providers and their capabilities")
    func activeProviderStatus() async throws {
        let root = try makeTrustedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }
        model.languageWorkspace?.companionBinaryProbe = { _ in true }

        var document = WorkbenchDocument(id: "pipeline", fileName: "pipeline.yaml", iconKind: .fileText)
        document.fileURL = root.appendingPathComponent("pipeline.yaml")
        document.editableText = "name: demo\n"
        model.presentDocument(document)

        let status = model.languageStatus
        #expect(status.state == "ready")
        #expect(!status.isCompanionUnavailable)
        #expect(status.providerName == "YAML")
        #expect(status.language == "YAML")
        #expect(status.activeCapabilities.contains("Local syntax highlighting"))
        #expect(status.activeCapabilities.contains("Completion and diagnostics"))
        #expect(status.activeCapabilities.contains("Go to Definition and Find All References"))
        #expect(status.unavailableCapabilities.isEmpty)
    }

    @Test("Disabled, untrusted and local-only companion statuses keep the local fallback")
    func localFallbackStatuses() async throws {
        let root = try makeTrustedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suiteName = "mink-companion-status-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let plugins = LanguagePluginPreferencesStore(defaults: defaults)

        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }

        // TypeScript ships disabled, so its companion provider is disabled too.
        var ts = WorkbenchDocument(id: "app", fileName: "app.ts", iconKind: .fileCode)
        ts.fileURL = root.appendingPathComponent("app.ts")
        ts.editableText = "const value = 1;\n"
        model.presentDocument(ts)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.detail == "The TypeScript plugin is disabled.")
        #expect(!model.languageStatus.isCompanionUnavailable)
        #expect(model.languageStatus.providerName.isEmpty)

        // Operational languages stay local-only.
        var shell = WorkbenchDocument(id: "deploy", fileName: "deploy.sh", iconKind: .fileCode)
        shell.fileURL = root.appendingPathComponent("deploy.sh")
        shell.editableText = "echo ok\n"
        model.presentDocument(shell)
        #expect(model.languageStatus.state == "local")
        #expect(!model.languageStatus.isCompanionUnavailable)
        #expect(model.languageStatus.providerName.isEmpty)

        // Untrusted workspaces keep local highlighting without starting a provider.
        let untrusted = WorkbenchViewModel(pluginPreferences: plugins)
        untrusted.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)
        var yaml = WorkbenchDocument(id: "pipeline", fileName: "pipeline.yaml", iconKind: .fileText)
        yaml.fileURL = root.appendingPathComponent("pipeline.yaml")
        yaml.editableText = "name: demo\n"
        untrusted.presentDocument(yaml)
        #expect(untrusted.languageStatus.state == "local")
        #expect(!untrusted.languageStatus.isCompanionUnavailable)
        #expect(untrusted.languageStatus.providerName.isEmpty)
    }

    // MARK: - Companion grammar preferences (#85–#89)

    @Test("Companion grammar switches fall back to plain text and restore tokens without touching buffers")
    func companionGrammarPreferencesAffectTokens() throws {
        let suiteName = "mink-companion-grammar-vm-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let plugins = LanguagePluginPreferencesStore(defaults: defaults)
        let grammars = CompanionGrammarPreferencesStore(defaults: defaults)
        let model = WorkbenchViewModel(pluginPreferences: plugins, companionGrammars: grammars)

        let text = "{\"key\": \"value\"}\n"
        var document = WorkbenchDocument(id: "data", fileName: "data.json", iconKind: .braces)
        document.editableText = text
        model.presentDocument(document)

        #expect(model.effectiveLanguage(for: .json) == .json)
        #expect(model.effectiveLanguage(for: .yaml) == .yaml)
        #expect(model.documents["data"]?.codeLines.contains {
            $0.tokens.contains { $0.kind == .symbol && $0.text == "\"key\"" }
        } == true)

        grammars.setEnabled(false, for: .configData)
        #expect(model.effectiveLanguage(for: .json) == .plainText)
        #expect(model.effectiveLanguage(for: .yaml) == .plainText)
        #expect(model.documents["data"]?.editableText == text)
        #expect(model.documents["data"]?.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain } == true)

        grammars.setEnabled(true, for: .configData)
        #expect(model.effectiveLanguage(for: .json) == .json)
        #expect(model.documents["data"]?.editableText == text)
        #expect(model.documents["data"]?.codeLines.contains {
            $0.tokens.contains { $0.kind == .symbol && $0.text == "\"key\"" }
        } == true)

        // Disabling a plugin-owned local syntax language still forces plain text.
        plugins.setEnabled(false, for: .razor)
        #expect(model.effectiveLanguage(for: .razor) == .plainText)
        grammars.setEnabled(false, for: .xmlRazor)
        plugins.setEnabled(true, for: .razor)
        #expect(model.effectiveLanguage(for: .razor) == .plainText)
    }

    // MARK: - Markdown outline cache (#87)

    @Test("Markdown outline refreshes headings and ignores fenced code after edits")
    func markdownOutlineRefreshesWithFences() {
        let model = WorkbenchViewModel()
        var document = WorkbenchDocument(id: "notes", fileName: "README.md", iconKind: .fileText)
        document.editableText = "# One\n\nBody\n"
        model.presentDocument(document)
        #expect(model.outline(for: "notes").entries.map(\.name) == ["One"])

        model.editDocument("notes", text: "# One\n\n```\n# Not a heading\n```\n\n## Two\n")
        let outline = model.outline(for: "notes")
        #expect(outline.entries.map(\.name) == ["One"])
        #expect(outline.entries.first?.children.map(\.name) == ["Two"])
        #expect(outline.entries.first?.children.first?.line == 7)

        model.editDocument("notes", text: "## Replacement\n")
        #expect(model.outline(for: "notes").entries.map(\.name) == ["Replacement"])
    }

    @Test("Renaming clears explicit language override and clears companion tokens when renamed to plain text")
    func renameClearsOverrideAndPlainTextTokens() throws {
        let model = makeModel()
        let text = "{\n  // comment\n  \"a\": 1\n}\n"
        model.presentDocument(makeDocument(
            id: "config",
            fileName: "settings.json",
            path: "/tmp/settings.json",
            text: text,
            iconKind: .braces
        ))
        model.setDocumentLanguage(.json, for: "config")
        #expect(model.documents["config"]?.languageOverride == .json)

        var renamedToJsonc = try #require(model.documents["config"])
        renamedToJsonc.fileName = "settings.jsonc"
        renamedToJsonc.fileURL = URL(fileURLWithPath: "/tmp/settings.jsonc")
        model.updateDocument(renamedToJsonc)

        let jsonc = try #require(model.documents["config"])
        #expect(jsonc.languageOverride == nil)
        #expect(jsonc.language == "JSONC")
        #expect(jsonc.editableText == text)
        #expect(jsonc.isDirty == false)
        #expect(jsonc.codeLines.contains {
            $0.tokens.contains { $0.kind == .comment && $0.text.contains("//") }
        })

        var renamedToText = jsonc
        renamedToText.fileName = "settings.txt"
        renamedToText.fileURL = URL(fileURLWithPath: "/tmp/settings.txt")
        model.updateDocument(renamedToText)

        let plain = try #require(model.documents["config"])
        #expect(plain.language == "Plain Text")
        #expect(plain.editableText == text)
        #expect(plain.isDirty == false)
        #expect(plain.codeLines.flatMap(\.tokens).allSatisfy { $0.kind == .plain })
    }
}
