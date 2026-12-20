import Foundation
@testable import MinkFeatures
import Testing

@MainActor
struct LanguageServiceTests {
    @Test func untrustedWorkspaceKeepsBuffersLocal() async throws {
        let model = WorkbenchViewModel()
        model.configureWorkspaceLsp(workspaceRoot: "/tmp", selectedPath: "/tmp/A.csproj")
        var document = WorkbenchDocument(id: "a", fileName: "A.cs", iconKind: .fileCode)
        document.fileURL = URL(fileURLWithPath: "/tmp/A.cs")
        document.editableText = "class A {}"
        model.presentDocument(document)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.detail.localizedCaseInsensitiveContains("trust"))
        let snapshot = model.lspDocument(for: "a", text: "class A {}")
        let items = try await model.lspService.completion(at: 0, character: 0, in: snapshot, reason: .automatic).items
        #expect(items.isEmpty)
        model.closeTab("a")
        #expect(model.languageStatus.state == "idle")
    }
}

extension LanguageServiceTests {
    @Test func emptyReportClearsOnlyItsFileAndProvider() {
        let model = WorkbenchViewModel()
        let workspace = LanguageWorkspace(model: model, root: "/tmp", selectedPath: nil)
        let build = WorkbenchDiagnostic(code: "B", message: "Build", fileName: "A.cs", line: 1)
        let other = WorkbenchDiagnostic(code: "R", message: "Other", fileName: "A.cs", line: 2,
                                        source: "Roslyn", path: "/other/A.cs")
        let current = WorkbenchDiagnostic(code: "C", message: "Current", fileName: "A.cs", line: 3,
                                          source: "Roslyn", path: "/tmp/A.cs")
        model.issues = [build, other, current]
        model.selectedIssueId = current.id
        workspace.replaceDiagnostics(path: "/tmp/A.cs", with: [])
        #expect(model.issues == [build, other])
        #expect(model.selectedIssueId == nil)
        workspace.stop()
        #expect(model.issues == [build])
    }
}

extension LanguageServiceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MINK_TEST_ROSLYN"] == "1"))
    func liveUnsavedDiagnosticsAndTrustRevocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("Example.csproj")
        let file = root.appendingPathComponent("Example.cs")
        let manifest = """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup><TargetFramework>netstandard2.1</TargetFramework></PropertyGroup>
        </Project>
        """
        try manifest.write(to: project, atomically: true, encoding: .utf8)
        try "class Example {}".write(to: file, atomically: true, encoding: .utf8)
        let model = WorkbenchViewModel()
        let provider = FakeWorkspaceToolsProvider(trustStore: FakeWorkspaceTrustStore(trustedPaths: [project.path]))
        model.configureWorkspaceTools(path: root.path, selectedPath: project.path, storageDir: root.path,
                                      provider: provider, workspaceName: "Example")
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: project.path)
        let tools = try #require(model.workspaceTools)
        _ = await tools.ensureTrustLoaded()
        #expect(model.openDocuments.isEmpty)
        #expect(model.lspService is RoslynLspService)
        var document = WorkbenchDocument(id: "a", fileName: "Example.cs")
        document.fileURL = file
        document.baseline = try DocumentFile(data: Data(contentsOf: file))
        document.editableText = document.baseline?.text
        model.presentDocument(document)
        model.editDocument("a", text: "class Example { int x = ; }")
        model.editDocument("a", text: "class Example { /* 😀 */ int x = ; }")
        let reported = await waitForWorkspaceToolsCondition(timeout: .seconds(30)) {
            model.issues.contains { $0.code == "CS1525" }
        }
        try #require(reported, "Status \(model.languageStatus), reports \(model.issues)")
        let diagnostic = try #require(model.issues.first { $0.code == "CS1525" })
        model.toggleIssuesPanel()
        #expect(model.bottomPanelHeight == 248)
        model.selectIssue(diagnostic.id)
        #expect(model.selectedIssueDetail?.contains("/* 😀 */ int x = ;") == true)
        #expect(diagnostic.column == "class Example { /* 😀 */ int x = ".utf16.count + 1)
        model.editDocument("a", text: "class Example {}")
        let cleared = await waitForWorkspaceToolsCondition { model.issues.isEmpty }
        #expect(cleared)
        await tools.revokeTrust()
        #expect(model.languageStatus.state == "local")
        #expect(model.activeDocument?.editableText == "class Example {}")
    }
}

extension LanguageServiceTests {
    @Test func buildReportUsesCompilerCoordinatesAndKeepsMessage() throws {
        let diagnostic = try #require(WorkbenchDiagnostic.buildOutput(
            "[Build] /work/A B.cs(42,13,42,21): warning CS8602: Dereference: possible null. [/work/App.csproj]"
        ))
        #expect(diagnostic.source == "Build")
        #expect(diagnostic.fileName == "A B.cs")
        #expect(diagnostic.message == "Dereference: possible null.")
        #expect(diagnostic.column == 13 && diagnostic.endColumn == 21)
        #expect(WorkbenchDiagnostic.buildOutput("[Build] 0 Warning(s)") == nil)
    }
}
