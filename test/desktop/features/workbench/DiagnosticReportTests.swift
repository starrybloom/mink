import Foundation
@testable import MinkFeatures
import Testing

@Suite("Diagnostic report ingestion (#55)")
@MainActor
struct DiagnosticReportTests {
    @Test("A scoped replay preserves selection and other targets at the same range")
    func selectedReportReplay() {
        let model = WorkbenchViewModel()
        let path = "/work/Order.cs"
        func finding(_ target: String) -> WorkbenchDiagnostic {
            WorkbenchDiagnostic(code: "E", message: "Invalid", fileName: "Order.cs",
                                line: 1, path: path, target: target)
        }
        let a = finding("/work/A.csproj")
        let b = finding("/work/B.csproj")
        #expect(a.id != b.id)
        model.issues = [a, b]
        model.selectIssue(a.id)
        model.replaceDiagnosticReport(source: "Build", path: path, target: a.target, with: [a])
        #expect(model.issues == [a, b])
        #expect(model.selectedIssueId == a.id)
    }

    private func makeSymlinkedDocument() throws -> (root: URL, realFile: URL, linkFile: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-diagnostics-\(UUID().uuidString)", isDirectory: true)
        let realDirectory = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: realDirectory, withIntermediateDirectories: true)
        let realFile = realDirectory.appendingPathComponent("Order.cs")
        try "class Order {}".write(to: realFile, atomically: true, encoding: .utf8)
        let linkDirectory = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkDirectory, withDestinationURL: realDirectory)
        return (root, realFile, linkDirectory.appendingPathComponent("Order.cs"))
    }

    private func roslyn(
        id: String,
        message: String,
        line: Int = 2,
        column: Int = 5,
        endColumn: Int = 6,
        path: String
    ) -> WorkbenchDiagnostic {
        WorkbenchDiagnostic(
            id: id,
            code: "CS1525",
            message: message,
            fileName: "Order.cs",
            line: line,
            severity: .error,
            source: "Roslyn",
            column: column,
            endLine: line,
            endColumn: endColumn,
            path: path
        )
    }

    private func build(
        id: String,
        message: String,
        line: Int = 2,
        column: Int = 5,
        endColumn: Int = 6,
        path: String
    ) -> WorkbenchDiagnostic {
        WorkbenchDiagnostic(
            id: id,
            code: "CS8602",
            message: message,
            fileName: "Order.cs",
            line: line,
            severity: .warning,
            source: "Build",
            column: column,
            endLine: line,
            endColumn: endColumn,
            path: path
        )
    }

    @Test("Independent sources on the same line stay separate and replay once")
    func independentSourcesStaySeparateAndReplayIsIdempotent() {
        let model = WorkbenchViewModel()
        let workspace = LanguageWorkspace(model: model, root: "/tmp", selectedPath: nil)
        let oldRoslyn = roslyn(id: "roslyn-old", message: "Analyzer problem", path: "/tmp/Order.cs")
        let compiler = build(id: "build-1", message: "Compiler problem", path: "/tmp/Order.cs")
        let freshRoslyn = roslyn(id: "roslyn-new", message: "Analyzer problem", path: "/tmp/Order.cs")
        model.issues = [oldRoslyn, compiler]

        workspace.replaceDiagnostics(path: "/tmp/Order.cs", with: [freshRoslyn])
        #expect(model.issues == [compiler, freshRoslyn])
        #expect(model.issues.first { $0.id == compiler.id }?.source == "Build")
        #expect(model.issues.first { $0.id == compiler.id }?.severity == .warning)
        #expect(model.issues.first { $0.id == freshRoslyn.id }?.source == "Roslyn")
        #expect(model.issues.first { $0.id == freshRoslyn.id }?.message == "Analyzer problem")

        // Replaying the same report replaces it instead of duplicating rows.
        workspace.replaceDiagnostics(path: "/tmp/Order.cs", with: [freshRoslyn])
        #expect(model.issues.map(\.id) == [compiler.id, freshRoslyn.id])
    }

    @Test("Refreshing one source matches the same document across symlinked path spellings")
    func refreshMatchesTargetIdentity() throws {
        let files = try makeSymlinkedDocument()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let model = WorkbenchViewModel()
        let workspace = LanguageWorkspace(model: model, root: files.root.path, selectedPath: nil)
        let stale = roslyn(id: "roslyn-stale", message: "Stale Roslyn", path: files.linkFile.path)
        let compiler = build(id: "build-current", message: "Compiler", path: files.realFile.path)
        let fresh = roslyn(id: "roslyn-fresh", message: "Fresh Roslyn", path: files.realFile.path)
        model.issues = [stale, compiler]

        workspace.replaceDiagnostics(path: files.realFile.path, with: [fresh])
        #expect(model.issues.map(\.id) == [compiler.id, fresh.id])

        // Clearing through either path spelling removes the same target's rows
        // while leaving the other source untouched.
        workspace.replaceDiagnostics(path: files.linkFile.path, with: [])
        #expect(model.issues.map(\.id) == [compiler.id])
    }

    @Test("Default diagnostic identifiers keep sources and ranges on the same line distinct")
    func defaultIdentifiersDistinguishSourcesAndColumns() {
        let analyzer = WorkbenchDiagnostic(
            code: "CS1525",
            message: "Same",
            fileName: "Order.cs",
            line: 4,
            severity: .error,
            source: "Roslyn",
            column: 3,
            endLine: 4,
            endColumn: 4
        )
        let compiler = WorkbenchDiagnostic(
            code: "CS1525",
            message: "Same",
            fileName: "Order.cs",
            line: 4,
            severity: .error,
            source: "Build",
            column: 3,
            endLine: 4,
            endColumn: 4
        )
        let later = WorkbenchDiagnostic(
            code: "CS1525",
            message: "Same",
            fileName: "Order.cs",
            line: 4,
            severity: .error,
            source: "Roslyn",
            column: 9,
            endLine: 4,
            endColumn: 10
        )
        #expect(analyzer.id != compiler.id)
        #expect(analyzer.id != later.id)
        #expect(Set([analyzer.id, compiler.id, later.id]).count == 3)
    }

    @Test("Build findings from different targets coexist and replay once")
    func buildFindingsRetainTargetsAndReplayIsIdempotent() async throws {
        let path = "/tmp/MinkDiagnosticReports-\(UUID().uuidString)"
        let provider = FakeWorkspaceToolsProvider(
            trustStore: FakeWorkspaceTrustStore(trustedPaths: [path])
        )
        let model = WorkbenchViewModel()
        model.configureWorkspaceTools(
            path: path,
            selectedPath: path,
            storageDir: path,
            provider: provider,
            workspaceName: "Example"
        )
        defer { model.closeWorkspaceTools() }
        let tools = try #require(model.workspaceTools)
        let instance = try #require(provider.instance(for: path))
        _ = await tools.ensureTrustLoaded()

        let analyzer = roslyn(id: "roslyn-current", message: "Missing", endColumn: 2, path: "/work/Order.cs")
        let oldBuild = build(id: "build-old", message: "Old", path: "/work/Order.cs")
        model.issues = [analyzer, oldBuild]

        await tools.perform(.build)
        let firstBuild = try #require(tools.operations.last?.id)
        #expect(model.issues.map(\.id) == [analyzer.id])

        let appLine = "/work/Order.cs(2,5,2,6): warning CS8602: Possible null. [/work/App.csproj]"
        let libraryLine = "/work/Order.cs(2,5,2,6): warning CS8602: Possible null. [/work/Lib.csproj]"

        instance.emit(id: firstBuild, kind: "progress", message: appLine)
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(2)) {
            model.issues.filter { $0.source == "Build" }.count == 1
        })

        // Replaying the same line is deduplicated.
        instance.emit(id: firstBuild, kind: "progress", message: appLine)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(model.issues.filter { $0.source == "Build" }.count == 1)

        // A second project reporting the same location is a distinct finding.
        instance.emit(id: firstBuild, kind: "progress", message: libraryLine)
        let bothTargets = await waitForWorkspaceToolsCondition(timeout: .seconds(2)) {
            model.issues.filter { $0.source == "Build" }.count == 2
        }
        #expect(bothTargets, "Issues \(model.issues)")
        let buildFindings = model.issues.filter { $0.source == "Build" }
        #expect(Set(buildFindings.map(\.id)).count == 2)
        #expect(buildFindings.allSatisfy {
            $0.severity == .warning && $0.line == 2 && $0.column == 5 && $0.endColumn == 6
        })

        // A fresh Build report replaces only Build rows; Roslyn survives.
        await tools.perform(.build)
        let secondBuild = try #require(tools.operations.last?.id)
        #expect(model.issues.map(\.id) == [analyzer.id])
        instance.emit(id: secondBuild, kind: "progress", message: appLine)
        #expect(await waitForWorkspaceToolsCondition(timeout: .seconds(2)) {
            model.issues.count == 2
        })
    }

    @Test("Build output retains its project target and coordinates")
    func buildOutputRetainsTarget() throws {
        let app = try #require(WorkbenchDiagnostic.buildOutput(
            "[Build] /work/A B.cs(42,13,42,21): warning CS8602: Dereference: possible null. [/work/App.csproj]"
        ))
        #expect(app.source == "Build")
        #expect(app.target == "/work/App.csproj")
        #expect(app.message == "Dereference: possible null.")
        #expect(app.column == 13 && app.endColumn == 21)

        let library = try #require(WorkbenchDiagnostic.buildOutput(
            "[Check] /work/A B.cs(42,13,42,21): warning CS8602: Dereference: possible null. [/work/Lib.csproj]"
        ))
        #expect(library.target == "/work/Lib.csproj")
        #expect(library.id != app.id)

        let targetless = try #require(WorkbenchDiagnostic.buildOutput(
            "/work/A B.cs(42,13): error CS0001: Bad input"
        ))
        #expect(targetless.target == nil)
        #expect(targetless.endLine == 42 && targetless.endColumn == 13)
    }

    @Test("A target-scoped report replaces only that target's findings")
    func targetScopedReportReplacesOnlyCoveredFindings() {
        let model = WorkbenchViewModel()
        let appOld = WorkbenchDiagnostic(
            id: "build-app-old",
            code: "CS8602",
            message: "App old",
            fileName: "Order.cs",
            line: 2,
            source: "Build",
            path: "/work/Order.cs",
            target: "/work/App.csproj"
        )
        let libraryOld = WorkbenchDiagnostic(
            id: "build-lib-old",
            code: "CS8602",
            message: "Lib old",
            fileName: "Order.cs",
            line: 2,
            source: "Build",
            path: "/work/Order.cs",
            target: "/work/Lib.csproj"
        )
        let analyzer = roslyn(id: "roslyn-current", message: "Analyzer", path: "/work/Order.cs")
        model.issues = [appOld, libraryOld, analyzer]
        let appNew = WorkbenchDiagnostic(
            id: "build-app-new",
            code: "CS8602",
            message: "App new",
            fileName: "Order.cs",
            line: 2,
            source: "Build",
            path: "/work/Order.cs",
            target: "/work/App.csproj"
        )

        model.replaceDiagnosticReport(
            source: "Build",
            target: "/work/App.csproj",
            with: [appNew]
        )
        #expect(model.issues == [libraryOld, analyzer, appNew])
    }

    @Test("Replaying a build finding through a symlinked path keeps one row")
    func replayThroughSymlinkedPathDoesNotDuplicate() throws {
        let files = try makeSymlinkedDocument()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let model = WorkbenchViewModel()
        let real = try #require(WorkbenchDiagnostic.buildOutput(
            "\(files.realFile.path)(2,5,2,6): warning CS8602: Possible null. [/work/App.csproj]"
        ))
        let linked = try #require(WorkbenchDiagnostic.buildOutput(
            "\(files.linkFile.path)(2,5,2,6): warning CS8602: Possible null. [/work/App.csproj]"
        ))
        #expect(real.id != linked.id)

        model.appendDiagnosticFinding(real)
        model.appendDiagnosticFinding(linked)
        #expect(model.issues.map(\.id) == [real.id])
    }
}
