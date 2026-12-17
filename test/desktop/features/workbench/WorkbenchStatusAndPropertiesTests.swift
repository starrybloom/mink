import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import SwiftUI
import Testing

/// Ordinary-session guarantees for `#772` (no sample Properties data) and
/// `#777` (one global status strip derived from and cleared with the active
/// document). Reference Harbor values remain covered by the explicit
/// `makeOrderModel()` sample fixture.
@Suite("Workbench status and properties content")
@MainActor
struct WorkbenchStatusAndPropertiesTests {
    private func clearPendingMainRunLoopStop() {
        AccessibilityAuditHelper.drainMainRunLoopStop()
    }

    private func audit<V: View>(_ view: V, size: CGSize) -> [AccessibleElementSnapshot] {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }
        return AccessibilityAuditHelper.audit(view, size: size)
    }

    private func makeScratchDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkStatus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    // MARK: - Properties (#772)

    @Test("Explicit Order.cs sample fixture keeps its reference values (#772)")
    func sampleFixturePreservesReferenceData() {
        let model = WorkbenchPropertiesModel.makeOrderModel()
        #expect(model.groups.count == 5)
        #expect(model.totalPropertyCount == 20)
        #expect(model.entry(id: "file.project")?.value.displayText == "Harbor.Api")
        #expect(model.entry(id: "symbol.references")?.value.displayText == "12 usages")
        #expect(model.entry(id: "symbol.tests")?.value.displayText == "4 passed")
        #expect(model.entry(id: "sourceControl.lastCommit")?.value.displayText == "ab7e581")
        #expect(model.entry(id: "sourceControl.author")?.value.displayText == "Sam Rivera")
        #expect(model.entry(id: "build.framework")?.value.displayText == ".NET 9.0")
    }

    @Test("Ordinary Properties sessions derive document values and omit sample commit, author, and usage data (#772)")
    func ordinaryPropertiesSessionOmitsSampleData() {
        let empty = WorkbenchPropertiesModel.makeEmptyModel()
        #expect(empty.groups.isEmpty)
        #expect(empty.totalPropertyCount == 0)
        #expect(empty.documentFileName == "No Document")

        let document = WorkbenchDocument(
            id: "Notes.md",
            fileName: "Notes.md",
            iconKind: .fileText,
            breadcrumbs: [
                BreadcrumbSegment(id: "root", icon: .project, title: "Scratch"),
                BreadcrumbSegment(id: "file", icon: .fileCode, title: "Notes.md", isCurrent: true),
            ],
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken("# Notes", .plain)]),
                CodeLine(number: 2, tokens: [SyntaxToken("  indented", .plain)]),
            ],
            cursorLine: 2,
            cursorColumn: 3,
            encoding: "UTF-8 with BOM",
            lineEnding: "CRLF",
            language: "Markdown"
        )

        let model = WorkbenchPropertiesModel.makeEmptyModel()
        model.sync(to: document, workspaceTitle: "Scratch", branchName: "")

        #expect(model.documentFileName == "Notes.md")
        #expect(model.entry(id: "editor.language")?.value.displayText == "Markdown")
        #expect(model.entry(id: "editor.encoding")?.value.displayText == "UTF-8 with BOM")
        #expect(model.entry(id: "editor.lineEndings")?.value.displayText == "CRLF")
        #expect(model.entry(id: "editor.indentation")?.value.displayText == "2 spaces")
        #expect(model.entry(id: "build.framework") == nil)
        #expect(model.entry(id: "sourceControl.branch") == nil)
        #expect(model.entry(id: "sourceControl.lastCommit") == nil)
        #expect(model.entry(id: "sourceControl.author") == nil)
        #expect(model.entry(id: "symbol.references") == nil)
        #expect(model.entry(id: "symbol.tests") == nil)

        let presented = model.groups.flatMap(\.entries).flatMap { entry in
            [entry.label, entry.value.displayText, entry.helpTitle, entry.helpDescription]
        }
        for forbidden in [
            "Sam Rivera",
            "ab7e581",
            "12 usages",
            "4 passed",
            "Harbor.Api",
            "Order.cs",
            ".NET 9.0",
        ] {
            #expect(
                !presented.contains(where: { $0.contains(forbidden) }),
                "Unexpected sample value \(forbidden) in ordinary Properties session"
            )
        }

        // Real metadata supplied by a caller renders without inventing samples.
        model.sync(
            to: document,
            workspaceTitle: "Scratch",
            branchName: "feature/status",
            lastCommit: "9c2d4f0",
            author: "Taylor Kim",
            referenceCount: 3,
            passingTestCount: 2
        )
        #expect(model.entry(id: "sourceControl.branch")?.value.displayText == "feature/status")
        #expect(model.entry(id: "sourceControl.lastCommit")?.value.displayText == "9c2d4f0")
        #expect(model.entry(id: "sourceControl.author")?.value.displayText == "Taylor Kim")
        #expect(model.entry(id: "symbol.references")?.value.displayText == "3 usages")
        #expect(model.entry(id: "symbol.tests")?.value.displayText == "2 passed")

        // Clearing the document clears the previous file's details.
        model.sync(to: nil, workspaceTitle: "Scratch", branchName: "")
        #expect(model.groups.isEmpty)
        #expect(model.totalPropertyCount == 0)
        #expect(model.documentFileName == "Scratch")
        #expect(model.documentLocationSubtitle == "No file selected")
        #expect(!model.groups.flatMap(\.entries).contains { $0.value.displayText.contains("Notes.md") })
    }

    // MARK: - Document metadata (#777)

    @Test("Document metadata and status details derive from the actual file (#772, #777)")
    func documentDerivedMetadata() {
        let markdown = WorkbenchDocument(
            id: "README.md",
            fileName: "README.md",
            iconKind: .fileText,
            encoding: "UTF-8 with BOM",
            lineEnding: "CRLF",
            language: "Markdown"
        )
        #expect(markdown.sdkLabel.isEmpty)
        #expect(markdown.statusDocumentMetrics == ["Ln 1, Col 1", "Spaces: 4", "UTF-8 with BOM", "CRLF", "Markdown"])
        #expect(markdown.statusDetailText == "UTF-8 with byte order mark · Windows line endings (CRLF)")
        #expect(!markdown.statusMetricsText.contains(".NET 9.0"))

        let csharp = WorkbenchDocument(
            id: "Program.cs",
            fileName: "Program.cs",
            iconKind: .csharp,
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken("\t", .plain), SyntaxToken("public class Program {}", .keyword)]),
            ],
            cursorLine: 10,
            cursorColumn: 10
        )
        #expect(csharp.language == "C#")
        #expect(csharp.sdkLabel == ".NET 9.0")
        #expect(csharp.indentationStyle == "Tabs")
        #expect(csharp.indentationLabel == "Tabs")
        #expect(csharp.symbolAccessibility == "public")
        #expect(csharp.statusMetricsText.hasPrefix("Ln 10, Col 10     Tabs"))
        #expect(!csharp.statusMetricsText.contains("Spaces: 4"))
        #expect(csharp.statusDetailText == "UTF-8 without byte order mark · Unix line endings (LF)")

        var crOnly = csharp
        crOnly.lineEnding = "CR"
        #expect(crOnly.statusDetailText.hasSuffix("Classic Mac line endings (CR)"))
    }

    @Test("Loader records real encoding and line endings and leaves non-.NET files without a framework (#772, #777)")
    func loaderRecordsDocumentMetadata() throws {
        let root = try makeScratchDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let mdURL = root.appendingPathComponent("Note.md")
        let mdText = "# Note\r\n\r\n  indented\r\n"
        var mdData = Data([0xEF, 0xBB, 0xBF])
        mdData.append(mdText.data(using: .utf8)!)
        try mdData.write(to: mdURL)

        let csURL = root.appendingPathComponent("Program.cs")
        try "public class Program {}\n".write(to: csURL, atomically: true, encoding: .utf8)

        let note = try FileSystemWorkspaceLoader.loadDocumentSync(
            at: mdURL,
            id: "standalone.Note.md",
            workspaceTitle: root.lastPathComponent,
            folderPath: [],
            iconKind: FileSystemWorkspaceLoader.fileIconKind(for: mdURL),
            failOnReadError: true
        )
        #expect(note.language == "Markdown")
        #expect(note.sdkLabel.isEmpty)
        #expect(note.encoding == "UTF-8 with BOM")
        #expect(note.lineEnding == "CRLF")
        #expect(note.codeLines.first?.text == "# Note")
        #expect(note.statusDetailText == "UTF-8 with byte order mark · Windows line endings (CRLF)")

        let program = try FileSystemWorkspaceLoader.loadDocumentSync(
            at: csURL,
            id: "standalone.Program.cs",
            workspaceTitle: root.lastPathComponent,
            folderPath: [],
            iconKind: FileSystemWorkspaceLoader.fileIconKind(for: csURL),
            failOnReadError: true
        )
        #expect(program.language == "C#")
        #expect(program.sdkLabel == ".NET 9.0")
        #expect(program.encoding == "UTF-8")
        #expect(program.lineEnding == "LF")

        // The same standalone document produces an ordinary Properties session.
        let model = WorkbenchPropertiesModel.makeEmptyModel()
        model.sync(to: note, workspaceTitle: root.lastPathComponent, branchName: "")
        #expect(model.entry(id: "editor.encoding")?.value.displayText == "UTF-8 with BOM")
        #expect(model.entry(id: "editor.lineEndings")?.value.displayText == "CRLF")
        #expect(model.entry(id: "editor.indentation")?.value.displayText == "2 spaces")
        #expect(model.entry(id: "build.framework") == nil)
        #expect(model.entry(id: "sourceControl.lastCommit") == nil)
        #expect(model.entry(id: "sourceControl.author") == nil)
        #expect(model.entry(id: "symbol.references") == nil)
    }

    // MARK: - Status strip (#777)

    @Test("Status strip derives metrics from the active document and clears them when no document is selected (#777)")
    func statusStripDerivesAndClearsDocumentDetails() throws {
        let vm = WorkbenchViewModel()
        let first = WorkbenchDocument(
            id: "Notes.md",
            fileName: "Notes.md",
            iconKind: .fileText,
            cursorLine: 12,
            cursorColumn: 4,
            encoding: "UTF-8",
            lineEnding: "LF",
            language: "Markdown"
        )
        let second = WorkbenchDocument(
            id: "Settings.json",
            fileName: "Settings.json",
            iconKind: .braces,
            cursorLine: 3,
            cursorColumn: 2,
            encoding: "UTF-8 with BOM",
            lineEnding: "CRLF",
            language: "JSON"
        )
        vm.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [first.id: first, second.id: second]
        )
        vm.openDocument(first.id)

        let size = CGSize(width: 720, height: MinkMetrics.checkpointStatusStripHeight)
        let firstElements = audit(
            WorkbenchStatusStripView(
                viewModel: vm,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight
            ),
            size: size
        )
        let firstMetrics = try #require(
            firstElements.first { $0.identifier == "workbench.status.metrics" }
        )
        let firstLabel = firstMetrics.value ?? firstMetrics.label ?? firstMetrics.title ?? ""
        #expect(firstLabel.contains("Ln 12, Col 4"))
        #expect(firstLabel.contains("Markdown"))
        #expect(!firstLabel.contains(".NET 9.0"))
        #expect(firstElements.contains { $0.identifier == "workbench.status.details" })

        // A stale metricsText override must not resurrect the previous file's values.
        let staleElements = audit(
            WorkbenchStatusStripView(
                viewModel: vm,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight,
                metricsText: "Ln 99, Col 99     Spaces: 4     UTF-8     LF     C#     .NET 9.0"
            ),
            size: size
        )
        let staleMetrics = try #require(
            staleElements.first { $0.identifier == "workbench.status.metrics" }
        )
        let staleLabel = staleMetrics.value ?? staleMetrics.label ?? staleMetrics.title ?? ""
        #expect(staleLabel == first.statusMetricsText)

        // Switching active documents replaces the details.
        vm.openDocument(second.id)
        let secondElements = audit(
            WorkbenchStatusStripView(
                viewModel: vm,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight
            ),
            size: size
        )
        let secondMetrics = try #require(
            secondElements.first { $0.identifier == "workbench.status.metrics" }
        )
        let secondLabel = secondMetrics.value ?? secondMetrics.label ?? secondMetrics.title ?? ""
        #expect(secondLabel == second.statusMetricsText)
        #expect(secondLabel.contains("UTF-8 with BOM"))
        #expect(secondLabel.contains("CRLF"))
        #expect(!secondLabel.contains("Markdown"))

        // Closing the last tab clears every document-specific value from the strip.
        vm.closeTab(second.id)
        vm.closeTab(first.id)
        #expect(vm.activeDocument == nil)
        let emptyElements = audit(
            WorkbenchStatusStripView(
                viewModel: vm,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight
            ),
            size: size
        )
        let emptyIdentifiers = Set(emptyElements.compactMap(\.identifier))
        #expect(!emptyIdentifiers.contains("workbench.status.metrics"))
        #expect(!emptyIdentifiers.contains("workbench.status.details"))
        let emptyText = (emptyElements.compactMap(\.label) + emptyElements.compactMap(\.title))
            .joined(separator: " ")
        for forbidden in ["Ln 3, Col 2", "UTF-8 with BOM", "CRLF", "JSON", "Notes.md", ".NET 9.0"] {
            #expect(!emptyText.contains(forbidden))
        }
    }

    @Test("Legacy status strip shows no invented build result or framework in an ordinary empty session (#772)")
    func legacyStatusStripOrdinarySessionHasNoSampleValues() {
        let vm = WorkbenchViewModel()
        let elements = audit(
            WorkbenchStatusStripView(viewModel: vm, style: .legacy, height: MinkMetrics.statusStripHeight),
            size: CGSize(width: 720, height: MinkMetrics.statusStripHeight)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(!identifiers.contains("workbench.status.build"))
        #expect(!identifiers.contains("workbench.status.errors"))
        #expect(!identifiers.contains("workbench.status.warnings"))
        #expect(!identifiers.contains("workbench.status.metrics"))
        #expect(!identifiers.contains("workbench.status.sdk"))
        let text = (elements.compactMap(\.label) + elements.compactMap(\.title)).joined(separator: " ")
        #expect(!text.contains("Build succeeded"))
        #expect(!text.contains(".NET 9.0"))
        #expect(identifiers.contains("workbench.status.zoom"))
    }

    @Test("Long status details keep the complete value accessible without overflowing the strip (#777)")
    func longStatusDetailsExposeCompleteValue() throws {
        let vm = WorkbenchViewModel()
        let document = WorkbenchDocument(
            id: "Long.cs",
            fileName: "Long.cs",
            iconKind: .csharp,
            cursorLine: 120,
            cursorColumn: 45,
            language: "C#",
            sdkLabel: "Very Long Target Framework Moniker For Narrow Status Strip"
        )
        vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [document.id: document])
        vm.openDocument(document.id)

        let width: CGFloat = 420
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }
        let helper = AccessibilityAuditHelper(
            rootView: WorkbenchStatusStripView(
                viewModel: vm,
                style: .checkpoint,
                height: MinkMetrics.checkpointStatusStripHeight
            ),
            size: CGSize(width: width, height: MinkMetrics.checkpointStatusStripHeight)
        )
        let windowFrame = helper.window.frame
        let elements = helper.snapshotElements()
        helper.window.orderOut(nil)
        helper.window.close()
        AccessibilityAuditHelper.drainMainRunLoopStop()

        let metrics = try #require(elements.first { $0.identifier == "workbench.status.metrics" })
        let details = try #require(elements.first { $0.identifier == "workbench.status.details" })
        let zoom = try #require(elements.first { $0.identifier == "workbench.status.zoom" })

        #expect((metrics.value ?? metrics.label ?? metrics.title ?? "") == document.statusMetricsText)
        #expect((metrics.value ?? metrics.label ?? "").contains("Very Long Target Framework Moniker"))
        #expect(metrics.frame.maxX <= details.frame.maxX + 2)
        #expect(zoom.frame.maxX <= metrics.frame.minX + 2)
        #expect(details.frame.maxX <= windowFrame.maxX + 2)
    }
}
