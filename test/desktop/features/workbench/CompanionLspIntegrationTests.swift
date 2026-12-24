import Foundation
@testable import MinkFeatures
import MinkLsp
import MinkShell
import Testing

private func makeCompanionRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mink-companion-lsp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@MainActor private func waitForCondition(
    timeout: Duration = .seconds(20),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor private func makePluginStore() -> (store: LanguagePluginPreferencesStore, suiteName: String) {
    let suiteName = "mink.tests.companion-lsp.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (LanguagePluginPreferencesStore(defaults: defaults), suiteName)
}

private func makeSavedDocument(
    id: String,
    fileName: String,
    path: URL,
    text: String
) throws -> WorkbenchDocument {
    var document = WorkbenchDocument(id: id, fileName: fileName, iconKind: .fileCode)
    document.fileURL = path
    document.baseline = try DocumentFile(data: Data(text.utf8))
    document.editableText = text
    return document
}

@Suite("Companion LSP integration (#815–#818)", .serialized)
@MainActor
struct CompanionLspIntegrationTests {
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

    // MARK: - Live in-process HTML

    @Test("Live in-process HTML session delivers diagnostics, completion, hover, format, rename and definition")
    func htmlSessionThroughWorkspaceAndMultiLanguageService() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let indexURL = root.appendingPathComponent("index.html")
        let invalid = "<div id=\"hero\"><a href=\"#hero\">go</a><p>open</div>\n"
        let valid = "<div><section id=\"hero\"><span>hi</span></section><a href=\"#hero\">go</a></div>"
        model.presentDocument(try makeSavedDocument(
            id: "index",
            fileName: "index.html",
            path: indexURL,
            text: invalid
        ))

        #expect(model.languageWorkspace?.managedSession(for: .html) != nil)
        #expect(model.lspService is MultiLanguageLspService)
        #expect(model.languageWorkspace?.session == nil)

        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == indexURL.path }
        }
        try #require(reported, "Status \(model.languageStatus), issues \(model.issues)")

        let ready = await waitForCondition {
            model.languageStatus.state == "ready" && model.languageStatus.providerName == "Built-in"
        }
        #expect(ready, "Status \(model.languageStatus)")

        model.editDocument("index", text: valid)
        let cleared = await waitForCondition {
            !model.issues.contains { $0.source == "HTML" && $0.path == indexURL.path }
        }
        #expect(cleared)

        let lspDocument = model.lspDocument(for: "index", text: valid)
        let completion = try await model.lspService.completion(
            at: 0, character: 1, in: lspDocument, reason: .explicit
        )
        #expect(!completion.items.isEmpty)

        let hover = try await model.lspService.hover(at: 0, character: 2, in: lspDocument)
        let info = try #require(hover)
        #expect(!info.signature.isEmpty)

        let session = try #require(model.languageWorkspace?.managedSession(for: .html))
        let format = try session.reviewFormat(path: indexURL.path)
        #expect(!format.isEmpty)
        try session.validateReview(changes: format)

        #expect(try session.renamePlaceholder(path: indexURL.path, line: 0, character: 2) == "div")
        let rename = try session.reviewRename(path: indexURL.path, line: 0, character: 2, newName: "main")
        #expect(!rename.isEmpty)
        #expect(rename[0].after.hasPrefix("<main>"))
        #expect(rename[0].after.hasSuffix("</main>"))

        #expect(model.canUseSourceCommands)

        let hrefColumn = (valid as NSString).range(of: "#hero").location + 1
        let definition = try await model.lspService.definition(
            at: 0, character: hrefColumn, in: lspDocument
        )
        #expect(!definition.isUnsupported)
        #expect(definition.targets.count == 1)
        #expect(definition.targets.first?.path == indexURL.path)
    }

    // MARK: - Live in-process CSS / SCSS / Less

    @Test("Live in-process CSS session reports Biome diagnostics and supports completion, hover, format, quick actions and multi-file rename")
    func cssScssLessSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let tokensURL = root.appendingPathComponent("tokens.css")
        let appURL = root.appendingPathComponent("app.css")
        let lessURL = root.appendingPathComponent("theme.less")
        let scssURL = root.appendingPathComponent("main.scss")
        let escapeURL = root.appendingPathComponent("escape.css")

        let tokensText = ":root { --brand: #112233; }\n"
        let appText = ".btn{color:var(--brand);padding:0px;}\n"
        let lessText = "@brand: #336699;\n.mixin(@x) { color: @x; }\n.card { .mixin(@brand); }\n"
        let scssText = "$fg:#222;\n.nav{a{color:$fg;}}\n"
        let escapeText = "a::after { content: \"\\z\"; }\n.b { color: red; }"

        model.presentDocument(try makeSavedDocument(
            id: "tokens", fileName: "tokens.css", path: tokensURL, text: tokensText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "theme", fileName: "theme.less", path: lessURL, text: lessText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "scss", fileName: "main.scss", path: scssURL, text: scssText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "escape", fileName: "escape.css", path: escapeURL, text: escapeText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: appURL, text: appText
        ))

        let session = try #require(model.languageWorkspace?.managedSession(for: .css))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "CSS" && $0.path == appURL.path }
        }
        try #require(reported, "Status \(model.languageStatus), issues \(model.issues)")

        // The app.css diagnostics are queued after Less and SCSS, so their
        // absence confirms valid Less/SCSS never produced false parse errors.
        #expect(!model.issues.contains { $0.path == lessURL.path })
        #expect(!model.issues.contains { $0.path == scssURL.path })

        let ready = await waitForCondition {
            model.languageStatus.state == "ready" && model.languageStatus.providerName == "Biome"
        }
        #expect(ready, "Status \(model.languageStatus)")

        let appDocument = model.lspDocument(for: "app", text: appText)
        let completion = try await model.lspService.completion(
            at: 0, character: 17, in: appDocument, reason: .explicit
        )
        #expect(completion.items.contains { $0.label.contains("--brand") })

        let hover = try await model.lspService.hover(at: 0, character: 7, in: appDocument)
        let info = try #require(hover)
        #expect(info.signature.lowercased().contains("color"))
        #expect(info.documentation?.isEmpty == false)

        let scssDocument = model.lspDocument(for: "scss", text: scssText)
        let scssFormat = try session.reviewFormat(path: scssURL.path)
        #expect(!scssFormat.isEmpty)
        try session.validateReview(changes: scssFormat)

        let lessDocument = model.lspDocument(for: "theme", text: lessText)
        let lessHover = try await model.lspService.hover(at: 1, character: 15, in: lessDocument)
        #expect(lessHover != nil)
        _ = scssDocument

        let definition = try await model.lspService.definition(
            at: 0, character: 18, in: appDocument
        )
        #expect(!definition.isUnsupported)
        #expect(definition.targets.contains { $0.path == tokensURL.path })

        #expect(try session.renamePlaceholder(path: appURL.path, line: 0, character: 18) == "--brand")
        let rename = try session.reviewRename(
            path: appURL.path, line: 0, character: 18, newName: "--accent"
        )
        #expect(rename.count == 2)
        #expect(rename.allSatisfy { $0.after.contains("--accent") })
        try session.validateReview(changes: rename)

        let format = try session.reviewFormat(path: appURL.path)
        #expect(!format.isEmpty)
        try session.validateReview(changes: format)

        let actions = try session.quickActions(
            path: escapeURL.path, line: 0, character: 22, diagnostics: []
        )
        let action = try #require(actions.first { $0.title.localizedCaseInsensitiveContains("unescape") })
        let reviewed = try session.reviewAction(path: escapeURL.path, payload: action.payload)
        #expect(!reviewed.isEmpty)
    }

    // MARK: - Lifecycle

    @Test("Companion sessions lazy-start on saved documents, stay warm and close only the closed document")
    func lazyStartKeepWarmAndCloseDocument() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        // Unsaved documents never start a companion session.
        var unsaved = WorkbenchDocument(id: "draft", fileName: "draft.html")
        unsaved.editableText = "<div>draft</div>"
        model.presentDocument(unsaved)
        #expect(model.languageWorkspace?.managedSession(for: .html) == nil)

        let aURL = root.appendingPathComponent("a.html")
        let bURL = root.appendingPathComponent("b.html")
        model.presentDocument(try makeSavedDocument(
            id: "a", fileName: "a.html", path: aURL,
            text: "<div><p>open</div>\n"
        ))
        let first = try #require(model.languageWorkspace?.managedSession(for: .html))
        let firstID = ObjectIdentifier(first as AnyObject)
        let firstReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == aURL.path }
        }
        try #require(firstReported)

        model.presentDocument(try makeSavedDocument(
            id: "b", fileName: "b.html", path: bURL,
            text: "<div><span>open</div>\n"
        ))
        let second = try #require(model.languageWorkspace?.managedSession(for: .html))
        #expect(ObjectIdentifier(second as AnyObject) == firstID)
        let bothReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == aURL.path }
                && model.issues.contains { $0.source == "HTML" && $0.path == bURL.path }
        }
        try #require(bothReported)

        model.closeTab("a")
        let cleared = await waitForCondition {
            !model.issues.contains { $0.source == "HTML" && $0.path == aURL.path }
        }
        #expect(cleared)
        #expect(model.issues.contains { $0.source == "HTML" && $0.path == bURL.path })

        let warm = try #require(model.languageWorkspace?.managedSession(for: .html))
        #expect(ObjectIdentifier(warm as AnyObject) == firstID)
        #expect(model.languageWorkspace?.version(for: aURL.path, language: .html) == nil)
        #expect(model.languageWorkspace?.version(for: bURL.path, language: .html) != nil)
    }

    // MARK: - Trust, plugin isolation and teardown

    @Test("Untrusted workspaces run in-process HTML/CSS and bundled tsgo while blocking SQL and Roslyn")
    func untrustedWorkspaceAllowsInProcessOnly() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)

        let model = WorkbenchViewModel(pluginPreferences: plugins)
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)

        let htmlURL = root.appendingPathComponent("index.html")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        #expect(reported, "In-process HTML/CSS diagnostics should work without trust")
        #expect(model.languageWorkspace?.managedSession(for: .html) != nil)
        #expect(model.languageWorkspace?.managedSession(for: .css) != nil)
        #expect(model.languageStatus.state == "ready")

        let tsURL = root.appendingPathComponent("app.ts")
        let tsSource = "const value: number = 'x';\nconst chain = \"abc\"\n  .trim()\n  .toUpperCase()\n  .\n"
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL,
            text: tsSource
        ))
        #expect(model.languageWorkspace?.session == nil)
        #expect(!model.languageStatus.requiresWorkspaceTrust)
        if CompanionLspService.bundledCompanionToolsDirectory != nil {
            #expect(model.languageWorkspace?.managedSession(for: .typescript) != nil)
            let tsDiagnosed = await waitForCondition(timeout: .seconds(15)) {
                model.issues.contains {
                    $0.source == "TypeScript"
                        && $0.path == tsURL.path
                        && ($0.code == "2322" || $0.message.localizedCaseInsensitiveContains("not assignable"))
                }
            }
            #expect(tsDiagnosed, "Expected bundled tsgo diagnostics in untrusted folder; issues: \(model.issues)")
            let tsDoc = model.lspDocument(for: "app.ts", text: tsSource)
            let completion = try await model.lspService.completion(
                at: 4, character: 3, in: tsDoc, reason: .memberAccess
            )
            let labels = Set(completion.items.map(\.label))
            #expect(labels.contains("slice") || labels.contains("length"), "Expected multiline chain completions, got: \(labels.prefix(20))")
        } else {
            #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
            #expect(model.languageStatus.state == "local")
        }

        let sqlURL = root.appendingPathComponent("query.sql")
        model.presentDocument(try makeSavedDocument(
            id: "query.sql", fileName: "query.sql", path: sqlURL,
            text: "SELECT * FROM\n"
        ))
        #expect(model.languageWorkspace?.managedSession(for: .sql) == nil)
        #expect(!model.issues.contains { $0.source == "SQL" })
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)
        #expect(model.languageStatus.detail.hasPrefix("Trust this workspace to use "))
        #expect(!model.languageStatus.isCompanionUnavailable)
    }

    @Test("Disabling the TypeScript plugin leaves HTML and CSS sessions untouched")
    func typescriptPluginIsolation() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        // Keep the TypeScript tool unavailable deterministically.
        model.languageWorkspace?.companionBinaryProbe = { _ in false }

        let htmlURL = root.appendingPathComponent("index.html")
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(reported)

        let htmlSession = try #require(model.languageWorkspace?.managedSession(for: .html))
        let cssSession = try #require(model.languageWorkspace?.managedSession(for: .css))
        let htmlID = ObjectIdentifier(htmlSession as AnyObject)
        let cssID = ObjectIdentifier(cssSession as AnyObject)

        let tsURL = root.appendingPathComponent("app.ts")
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL,
            text: "const value: number = 'x';\n"
        ))

        // TypeScript ships disabled: no session and the disabled local status.
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.detail == "The TypeScript plugin is disabled.")
        #expect(model.languageStatus.providerName.isEmpty)
        #expect(!model.languageStatus.isCompanionUnavailable)

        // Enabling refreshes status; tsgo is unavailable so local highlighting stays.
        plugins.setEnabled(true, for: .typescript)
        let unavailable = await waitForCondition {
            model.languageStatus.isCompanionUnavailable && model.languageStatus.providerName == "tsgo"
        }
        #expect(unavailable, "Status \(model.languageStatus)")
        #expect(model.languageStatus.state == "local")
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        #expect(model.effectiveLanguage(for: DocumentLanguage.typescript) == .typescript)

        // HTML and CSS sessions and diagnostics are unaffected by the toggle.
        let htmlAfter = try #require(model.languageWorkspace?.managedSession(for: .html))
        let cssAfter = try #require(model.languageWorkspace?.managedSession(for: .css))
        #expect(ObjectIdentifier(htmlAfter as AnyObject) == htmlID)
        #expect(ObjectIdentifier(cssAfter as AnyObject) == cssID)
        #expect(model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path })
        #expect(model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path })

        // Disabling restores the disabled local status without touching sessions.
        plugins.setEnabled(false, for: .typescript)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.detail == "The TypeScript plugin is disabled.")
        #expect(!model.languageStatus.isCompanionUnavailable)
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        let htmlFinal = try #require(model.languageWorkspace?.managedSession(for: .html))
        #expect(ObjectIdentifier(htmlFinal as AnyObject) == htmlID)
    }

    @Test("Revoking trust keeps HTML/CSS and bundled tsgo active and revokes SQL")
    func trustRevocationStopsExternalCompanionServers() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let hasBundledTools = CompanionLspService.bundledCompanionToolsDirectory != nil
        model.languageWorkspace?.companionBinaryProbe = { languageID in
            languageID == "sql" ? false : hasBundledTools
        }

        let htmlURL = root.appendingPathComponent("index.html")
        let cssURL = root.appendingPathComponent("app.css")
        let tsURL = root.appendingPathComponent("app.ts")
        let sqlURL = root.appendingPathComponent("query.sql")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(reported)
        if hasBundledTools {
            model.presentDocument(try makeSavedDocument(
                id: "app.ts", fileName: "app.ts", path: tsURL,
                text: "const value: number = 'x';\n"
            ))
            #expect(model.languageWorkspace?.managedSession(for: .typescript) != nil)
        }
        model.presentDocument(try makeSavedDocument(
            id: "query.sql", fileName: "query.sql", path: sqlURL,
            text: "SELECT * FROM\n"
        ))
        let unavailable = await waitForCondition {
            model.languageStatus.isCompanionUnavailable
                && ["SQL", "PostgreSQL", "sqls"].contains(model.languageStatus.providerName)
        }
        try #require(unavailable)
        let workspace = try #require(model.languageWorkspace)

        await model.workspaceTools?.revokeTrust()
        #expect(workspace.managedSession(for: .html) != nil)
        #expect(workspace.managedSession(for: .css) != nil)
        if hasBundledTools {
            #expect(workspace.managedSession(for: .typescript) != nil)
        }
        #expect(workspace.managedSession(for: .sql) == nil)
        #expect(model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path })
        #expect(model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path })
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)
        #expect(model.languageStatus.detail.hasPrefix("Trust this workspace to use "))
        #expect(!model.languageStatus.isCompanionUnavailable)
    }

    @Test("Stopping the workspace tears down every companion session and clears diagnostics")
    func workspaceStopTearsDownCompanionSessions() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        let workspace = try #require(model.languageWorkspace)

        let htmlURL = root.appendingPathComponent("index.html")
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(reported)

        workspace.stop()
        #expect(workspace.managedSession(for: .html) == nil)
        #expect(workspace.managedSession(for: .css) == nil)
        #expect(workspace.session == nil)
        #expect(!model.issues.contains { $0.source == "HTML" || $0.source == "CSS" })
        #expect(model.languageStatus.state == "idle")
        #expect(model.lspService is LocalLanguageService)

        model.closeWorkspaceTools()
    }

    // MARK: - Unavailable external tools

    @Test("Unavailable tsgo and SQL fall back to local highlighting without crashing")
    func unavailableExternalToolsFallback() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        model.languageWorkspace?.companionBinaryProbe = { _ in false }

        let tsURL = root.appendingPathComponent("app.ts")
        let tsText = "const value: number = 'x';\n"
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL, text: tsText
        ))

        let tsStatus = await waitForCondition {
            model.languageStatus.isCompanionUnavailable && model.languageStatus.providerName == "tsgo"
        }
        #expect(tsStatus, "Status \(model.languageStatus)")
        #expect(model.languageStatus.state == "local")
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        let tsDocument = try #require(model.documents["app.ts"])
        #expect(model.effectiveLanguage(for: tsDocument) == .typescript)
        #expect(tsDocument.codeLines.flatMap(\.tokens).contains { $0.kind != .plain })
        let tsLsp = model.lspDocument(for: "app.ts", text: tsText)
        #expect(try await model.lspService.completion(at: 0, character: 0, in: tsLsp, reason: .automatic).items.isEmpty)

        let sqlURL = root.appendingPathComponent("report.sql")
        model.presentDocument(try makeSavedDocument(
            id: "report.sql", fileName: "report.sql", path: sqlURL,
            text: "SELECT * FROM\n"
        ))
        let sqlStatus = await waitForCondition {
            model.languageStatus.isCompanionUnavailable
                && ["SQL", "PostgreSQL", "sqls"].contains(model.languageStatus.providerName)
        }
        #expect(sqlStatus, "Status \(model.languageStatus)")
        #expect(model.languageStatus.state == "local")
        #expect(model.languageWorkspace?.managedSession(for: .sql) == nil)
        #expect(!model.issues.contains { $0.source == "TypeScript" || $0.source == "SQL" })
    }

    // MARK: - Companion diagnostics isolation

    @Test("Local companion validation never overwrites live session diagnostics")
    func companionDiagnosticsPreserveLiveSessionReports() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }
        model.companionDiagnostics.debounce = .milliseconds(10)
        model.projectXML.debounce = .milliseconds(10)

        let htmlURL = root.appendingPathComponent("index.html")
        let htmlText = "<div id=\"hero\"><a href=\"#hero\">go</a><p>open</div>\n"
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL, text: htmlText
        ))
        let htmlReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
        }
        try #require(htmlReported)
        let liveHTML = try #require(model.issues.first { $0.source == "HTML" && $0.path == htmlURL.path })
        let htmlDocument = try #require(model.documents["index"])

        // Re-running the local validator must not clear the live HTML report.
        model.companionDiagnostics.documentChanged(htmlDocument)
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.issues.contains { $0.id == liveHTML.id && $0.message == liveHTML.message })

        let cssURL = root.appendingPathComponent("app.css")
        let cssText = ".btn{color:var(--brand);padding:0px;}\n"
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL, text: cssText
        ))
        let cssReported = await waitForCondition {
            model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(cssReported)
        let liveCSS = try #require(model.issues.first { $0.source == "CSS" && $0.path == cssURL.path })
        let cssDocument = try #require(model.documents["app"])

        model.companionDiagnostics.documentChanged(cssDocument)
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.issues.contains { $0.id == liveCSS.id && $0.message == liveCSS.message })

        // Synthetic live TypeScript and SQL reports must survive document changes
        // and closure handling from the local companion service.
        let tsURL = root.appendingPathComponent("app.ts")
        let sqlURL = root.appendingPathComponent("report.sql")
        let liveTS = WorkbenchDiagnostic(
            id: "lsp|typescript|\(tsURL.path)|1|0",
            code: "TS2322",
            message: "Type 'string' is not assignable to type 'number'.",
            fileName: "app.ts",
            line: 1,
            source: "TypeScript",
            path: tsURL.path
        )
        let liveSQL = WorkbenchDiagnostic(
            id: "lsp|sql|\(sqlURL.path)|1|0",
            code: "SQL001",
            message: "Relation does not exist.",
            fileName: "report.sql",
            line: 1,
            source: "SQL",
            path: sqlURL.path
        )
        model.issues.append(contentsOf: [liveTS, liveSQL])
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL, text: "const value: number = 'x';\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "report.sql", fileName: "report.sql", path: sqlURL, text: "SELECT * FROM\n"
        ))
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.issues.contains { $0.id == liveTS.id })
        #expect(model.issues.contains { $0.id == liveSQL.id })
        #expect(model.issues.contains { $0.id == liveHTML.id })
        #expect(model.issues.contains { $0.id == liveCSS.id })

        // Closing the CSS document through the local service must preserve the
        // live session report (LanguageWorkspace owns closing that document).
        model.companionDiagnostics.documentClosed("app", document: cssDocument)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.issues.contains { $0.id == liveCSS.id })
    }

    // MARK: - Routing

    @Test("MultiLanguageLspService routes normalized language identifiers")
    func multiLanguageRoutingNormalizesLanguageIDs() async throws {
        let cssService = RecordingLanguageService(label: "css")
        let csharpService = RecordingLanguageService(label: "csharp")
        let router = MultiLanguageLspService(services: [
            "css": cssService,
            "csharp": csharpService,
        ])

        func items(_ languageId: String) async throws -> [String] {
            let document = LspDocument(
                uri: "file:///tmp/sample",
                languageId: languageId,
                version: 1,
                text: ""
            )
            return try await router.completion(at: 0, character: 0, in: document, reason: .explicit)
                .items.map(\.label)
        }

        #expect(try await items("scss") == ["css"])
        #expect(try await items("C#") == ["csharp"])
        #expect(try await items("rust").isEmpty)
        let unknown = LspDocument(uri: "file:///tmp/sample", languageId: "rust", version: 1, text: "")
        #expect(try await router.hover(at: 0, character: 0, in: unknown) == nil)
        #expect(try await router.definition(at: 0, character: 0, in: unknown).isUnsupported)
    }

    // MARK: - Review regressions

    @Test("In-process HTML and CSS sessions start immediately in ready state without loading flash")
    func inProcessSessionsStartReadyWithoutLoadingFlash() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let htmlURL = root.appendingPathComponent("page.html")
        model.presentDocument(try makeSavedDocument(
            id: "page.html", fileName: "page.html", path: htmlURL, text: "<div>hi</div>\n"
        ))
        #expect(model.languageStatus.state == "ready")
        #expect(model.languageStatus.providerName == "Built-in")

        let cssURL = root.appendingPathComponent("site.css")
        model.presentDocument(try makeSavedDocument(
            id: "site.css", fileName: "site.css", path: cssURL, text: ".a { color: red; }\n"
        ))
        #expect(model.languageStatus.state == "ready")
        #expect(model.languageStatus.providerName == "Biome")
    }

    @Test("SQL providerName matches Rust routing priority across sqls and postgres configs")
    func sqlProviderNameFollowsConfigRouting() throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = root.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)

        func installStub(_ name: String) throws {
            let dir = tools.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let bin = dir.appendingPathComponent(name)
            try Data("#!/bin/sh\n".utf8).write(to: bin)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }
        try installStub("postgres-language-server")
        try installStub("sqls")

        let wsDefault = root.appendingPathComponent("ws-default", isDirectory: true)
        try FileManager.default.createDirectory(at: wsDefault, withIntermediateDirectories: true)
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsDefault.path,
            filePath: wsDefault.appendingPathComponent("query.sql").path,
            toolsDirectory: tools.path
        ) == "PostgreSQL")

        let wsSqls = root.appendingPathComponent("ws-sqls", isDirectory: true)
        try FileManager.default.createDirectory(at: wsSqls, withIntermediateDirectories: true)
        try Data("connections: []\n".utf8).write(to: wsSqls.appendingPathComponent("sqls.yml"))
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsSqls.path,
            filePath: wsSqls.appendingPathComponent("query.sql").path,
            toolsDirectory: tools.path
        ) == "sqls")
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsSqls.path,
            filePath: wsSqls.appendingPathComponent("query.pgsql").path,
            toolsDirectory: tools.path
        ) == "PostgreSQL")

        let wsPg = root.appendingPathComponent("ws-pg", isDirectory: true)
        try FileManager.default.createDirectory(at: wsPg, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: wsPg.appendingPathComponent("postgres-language-server.jsonc"))
        try Data("connections: []\n".utf8).write(to: wsPg.appendingPathComponent("sqls.yml"))
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsPg.path,
            filePath: wsPg.appendingPathComponent("query.sql").path,
            toolsDirectory: tools.path
        ) == "PostgreSQL")
    }

    @Test("Async failed status detaches dead companion session")
    func asyncFailureDetachesDeadCompanionSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let htmlURL = root.appendingPathComponent("fail.html")
        model.presentDocument(try makeSavedDocument(
            id: "fail.html", fileName: "fail.html", path: htmlURL, text: "<div>hi</div>\n"
        ))
        let workspace = try #require(model.languageWorkspace)
        let events = try #require(workspace.companionEventsForTesting(family: .html))
        #expect(workspace.managedSession(for: .html) != nil)

        workspace.receiveCompanion(
            events,
            family: .html,
            state: "failed",
            detail: "boom",
            attempt: 0,
            delay: 0
        )
        #expect(workspace.managedSession(for: .html) == nil)
        #expect(model.languageStatus.state == "failed")
        #expect(model.languageStatus.detail == "boom")
    }

    @Test("CompletionController and QuickInfoController drive live HTML and CSS sessions end-to-end")
    func liveCompletionAndQuickInfoForHtmlAndCss() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkbenchViewModel()
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)

        let htmlURL = root.appendingPathComponent("page.html")
        model.presentDocument(try makeSavedDocument(
            id: "page.html", fileName: "page.html", path: htmlURL,
            text: "<div aria-label=\"hi\"></div>"
        ))
        let completion = CompletionController(service: model.lspService, debounce: .zero)
        let quickInfo = QuickInfoController(service: model.lspService, hoverDebounce: .zero)

        let htmlTag = "<di"
        model.editDocument("page.html", text: htmlTag)
        completion.update(document: model.lspDocument(for: "page.html", text: htmlTag), caretUTF16Location: htmlTag.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "div" })

        let htmlAttr = "<div "
        completion.dismiss()
        model.editDocument("page.html", text: htmlAttr)
        completion.update(document: model.lspDocument(for: "page.html", text: htmlAttr), caretUTF16Location: htmlAttr.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "class" })

        let htmlClose = "<div></"
        completion.dismiss()
        model.editDocument("page.html", text: htmlClose)
        completion.update(document: model.lspDocument(for: "page.html", text: htmlClose), caretUTF16Location: htmlClose.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label.contains("/div") })

        let htmlHoverText = "<div aria-label=\"hi\"></div>"
        model.editDocument("page.html", text: htmlHoverText)
        let ariaHyphen = (htmlHoverText as NSString).range(of: "-").location
        quickInfo.pointerDidHover(
            characterOffset: ariaHyphen,
            document: model.lspDocument(for: "page.html", text: htmlHoverText)
        )
        #expect(await waitForCondition { quickInfo.anchor?.symbol == "aria-label" })

        let tokensURL = root.appendingPathComponent("tokens.css")
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "tokens.css", fileName: "tokens.css", path: tokensURL,
            text: ":root { --brand: #112233; }\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app.css", fileName: "app.css", path: cssURL,
            text: ".btn { background-color: var(--brand); }"
        ))
        completion.setService(model.lspService)
        quickInfo.setService(model.lspService)

        let bgText = ".btn { background-c"
        model.editDocument("app.css", text: bgText)
        completion.update(document: model.lspDocument(for: "app.css", text: bgText), caretUTF16Location: bgText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "background-color" })

        let varText = ".btn { color: var(--br"
        completion.dismiss()
        model.editDocument("app.css", text: varText)
        completion.update(document: model.lspDocument(for: "app.css", text: varText), caretUTF16Location: varText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "--brand" })

        let atText = "@me"
        completion.dismiss()
        model.editDocument("app.css", text: atText)
        completion.update(document: model.lspDocument(for: "app.css", text: atText), caretUTF16Location: atText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "@media" })
        if let mediaIndex = completion.items.firstIndex(where: { $0.label == "@media" }) {
            completion.select(index: mediaIndex)
            #expect(completion.accept()?.resultingText == "@media")
        }

        let pseudoText = "a:hov"
        completion.dismiss()
        model.editDocument("app.css", text: pseudoText)
        completion.update(document: model.lspDocument(for: "app.css", text: pseudoText), caretUTF16Location: pseudoText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "hover" })

        let cssHoverText = ".btn { background-color: var(--brand); }"
        model.editDocument("app.css", text: cssHoverText)
        let bgHyphen = (cssHoverText as NSString).range(of: "background-color").location + 10
        quickInfo.pointerDidHover(
            characterOffset: bgHyphen,
            document: model.lspDocument(for: "app.css", text: cssHoverText)
        )
        #expect(await waitForCondition { quickInfo.isPresented && quickInfo.anchor?.symbol == "background-color" })

        let brandPos = (cssHoverText as NSString).range(of: "--brand").location
        quickInfo.pointerDidHover(
            characterOffset: brandPos,
            document: model.lspDocument(for: "app.css", text: cssHoverText)
        )
        #expect(await waitForCondition { quickInfo.isPresented && quickInfo.anchor?.symbol == "--brand" })
    }

    @Test("Standalone HTML and CSS files start in-process LSP without enabling Roslyn or SQL")
    func standaloneFilesEnableInProcessOnly() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)

        let htmlURL = root.appendingPathComponent("standalone.html")
        let cssURL = root.appendingPathComponent("standalone.css")
        let tsURL = root.appendingPathComponent("standalone.ts")
        let sqlURL = root.appendingPathComponent("standalone.sql")
        let csURL = root.appendingPathComponent("Standalone.cs")
        try Data("<div><p>open</div>\n".utf8).write(to: htmlURL)
        try Data(".a { padding: 0px; }\n".utf8).write(to: cssURL)
        try Data("const n: number = 'x';\n".utf8).write(to: tsURL)
        try Data("SELECT * FROM\n".utf8).write(to: sqlURL)
        try Data("class Standalone {}\n".utf8).write(to: csURL)

        let model = WorkbenchViewModel(pluginPreferences: plugins)
        let provider = FakeWorkspaceToolsProvider(trustStore: FakeWorkspaceTrustStore(trustedPaths: []))
        let shell = DesktopShellState(
            workbenchViewModel: model,
            workspaceToolsProvider: provider,
            workspaceToolsStorageDirectory: root.path
        )
        defer { model.closeWorkspaceTools() }

        shell.openStandaloneDocument(at: htmlURL)
        let htmlReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
        }
        #expect(htmlReported, "Standalone HTML should emit live diagnostics")
        let htmlCompletion = try await model.lspService.completion(
            at: 0, character: 1, in: model.lspDocument(for: "standalone.\(htmlURL.path)", text: "<di"), reason: .explicit
        )
        #expect(!htmlCompletion.items.isEmpty)

        shell.openStandaloneDocument(at: cssURL)
        let cssReported = await waitForCondition {
            model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        #expect(cssReported, "Standalone CSS should emit live diagnostics")

        shell.openStandaloneDocument(at: tsURL)
        if CompanionLspService.bundledCompanionToolsDirectory != nil {
            #expect(model.languageWorkspace?.managedSession(for: .typescript) != nil)
        } else {
            #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
            #expect(model.languageStatus.state == "local")
        }
        #expect(!model.languageStatus.requiresWorkspaceTrust)

        shell.openStandaloneDocument(at: sqlURL)
        #expect(model.languageWorkspace?.managedSession(for: .sql) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)

        shell.openStandaloneDocument(at: csURL)
        #expect(model.languageWorkspace?.session == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)
    }

    @Test(
        "Live bundled tsgo delivers pull diagnostics, completion, hover and clean shutdown",
        .enabled(if: CompanionLspService.bundledCompanionToolsDirectory != nil)
    )
    func liveBundledTypeScriptSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }

        let tsURL = root.appendingPathComponent("app.ts")
        let source = "const x: number = \"oops\";\nconst arr = [1, 2];\narr.\n"
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL, text: source
        ))

        let session = model.languageWorkspace?.managedSession(for: .typescript)
        #expect(session != nil, "Expected bundled tsgo session; status: \(model.languageStatus)")

        let diagnosed = await waitForCondition(timeout: .seconds(15)) {
            model.issues.contains {
                $0.source == "TypeScript"
                    && $0.path == tsURL.path
                    && ($0.code == "2322" || $0.message.localizedCaseInsensitiveContains("not assignable"))
            }
        }
        #expect(diagnosed, "Expected TS2322 pull diagnostic; issues: \(model.issues)")

        let lspDoc = model.lspDocument(for: "app.ts", text: source)
        let completion = try await model.lspService.completion(
            at: 2, character: 4, in: lspDoc, reason: .memberAccess
        )
        let labels = Set(completion.items.map(\.label))
        #expect(labels.contains("push") && labels.contains("length"), "Got completion labels: \(labels.prefix(20))")

        let hover = try await model.lspService.hover(at: 0, character: 6, in: lspDoc)
        #expect(hover != nil, "Expected hover info for `x`")
    }

    @Test(
        "Live bundled tsgo quick actions resolve numeric codes, source actions and filter no-ops",
        .enabled(if: CompanionLspService.bundledCompanionToolsDirectory != nil)
    )
    func liveBundledTypeScriptQuickActions() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tsconfigURL = root.appendingPathComponent("tsconfig.json")
        let bURL = root.appendingPathComponent("b.ts")
        let aURL = root.appendingPathComponent("a.ts")
        let cleanURL = root.appendingPathComponent("clean.ts")
        let aSource = "import { foo } from './b';\nconst x = bar;\nconsole.log(x);\n"
        let cleanSource = "export const ok = 1;\n"
        try Data("{\"compilerOptions\":{\"noUnusedLocals\":true,\"strict\":true}}".utf8).write(to: tsconfigURL)
        try Data("export const foo = 1;\nexport const bar = 2;\n".utf8).write(to: bURL)
        try Data(aSource.utf8).write(to: aURL)
        try Data(cleanSource.utf8).write(to: cleanURL)

        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)

        // Open as an untrusted folder workspace (real user path).
        let model = WorkbenchViewModel(pluginPreferences: plugins)
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)

        model.presentDocument(try makeSavedDocument(
            id: "a.ts", fileName: "a.ts", path: aURL, text: aSource
        ))
        let session = try #require(model.languageWorkspace?.managedSession(for: .typescript))

        let diagnosed = await waitForCondition(timeout: .seconds(15)) {
            let tsIssues = model.issues.filter { $0.source == "TypeScript" && $0.path == aURL.path }
            return tsIssues.contains { $0.code == "6133" } && tsIssues.contains { $0.code == "2304" }
        }
        try #require(diagnosed, "Expected TS6133 and TS2304 diagnostics; got \(model.issues)")

        let barDiags = SourceActions.diagnostics(model.issues, path: aURL.path, at: LspPosition(line: 1, character: 10))
        let barActions = try session.quickActions(path: aURL.path, line: 1, character: 10, diagnostics: barDiags)
        let firstBar = try #require(barActions.first, "Expected quickfix for missing bar")
        #expect(firstBar.title.localizedCaseInsensitiveContains("Update import"), "Got \(barActions)")
        #expect(firstBar.description == "quickfix")
        let barChanges = try session.reviewAction(path: aURL.path, payload: firstBar.payload)
        try session.validateReview(changes: barChanges)
        #expect(barChanges.first?.after.contains("bar") == true)
        #expect(barChanges.first?.after.contains("import {") == true)

        let fooDiags = SourceActions.diagnostics(model.issues, path: aURL.path, at: LspPosition(line: 0, character: 9))
        let fooActions = try session.quickActions(path: aURL.path, line: 0, character: 9, diagnostics: fooDiags)
        #expect(
            fooActions.contains { $0.title == "Remove Unused Imports" || $0.title == "Organize Imports" },
            "Expected source actions for unused import; got \(fooActions)"
        )
        let removeUnused = try #require(fooActions.first { $0.title == "Remove Unused Imports" })
        let removeChanges = try session.reviewAction(path: aURL.path, payload: removeUnused.payload)
        try session.validateReview(changes: removeChanges)
        #expect(removeChanges.first?.after.contains("foo") == false)

        model.presentDocument(try makeSavedDocument(
            id: "clean.ts", fileName: "clean.ts", path: cleanURL, text: cleanSource
        ))
        let syncedClean = await waitForCondition {
            model.languageWorkspace?.version(for: cleanURL.path, language: .typescript) != nil
        }
        try #require(syncedClean)
        let cleanActions = try session.quickActions(path: cleanURL.path, line: 0, character: 0, diagnostics: [])
        #expect(cleanActions.isEmpty, "Expected no-op source actions filtered on clean.ts; got \(cleanActions)")
    }

    @Test(
        "Live bundled SQL server delivers diagnostics and shuts down cleanly",
        .enabled(if: CompanionLspService.bundledCompanionToolsDirectory != nil)
    )
    func liveBundledSqlSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let sqlURL = root.appendingPathComponent("query.sql")
        model.presentDocument(try makeSavedDocument(
            id: "query.sql", fileName: "query.sql", path: sqlURL,
            text: "SELECT * FORM users;\n"
        ))

        let session = model.languageWorkspace?.managedSession(for: .sql)
        #expect(session != nil, "Expected bundled SQL session; status: \(model.languageStatus)")

        let diagnosed = await waitForCondition(timeout: .seconds(15)) {
            model.issues.contains { $0.source == "SQL" && $0.path == sqlURL.path }
        }
        #expect(diagnosed, "Expected SQL diagnostic; status: \(model.languageStatus), issues: \(model.issues)")
    }
}

private struct RecordingLanguageService: LspService {
    let label: String

    func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        CompletionPage([CompletionItem(label: label, kind: .other)])
    }

    func hover(at line: Int, character: Int, in document: LspDocument) async throws -> QuickInfo? {
        nil
    }
}
