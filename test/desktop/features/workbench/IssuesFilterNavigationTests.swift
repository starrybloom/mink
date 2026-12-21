import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import MinkShell
import SwiftUI
import Testing

/// Coverage for Workbench Issues filtering, personal filter persistence and
/// problem navigation (milestone 10, #56, #57).
@Suite("Issues filtering, persistence and navigation (#56, #57)")
@MainActor
struct IssuesFilterNavigationTests {
    // MARK: - Helpers

    private func clearPendingMainRunLoopStop() {
        AccessibilityAuditHelper.drainMainRunLoopStop()
    }

    private func audit<V: View>(
        _ view: V,
        size: CGSize,
        appearance: NSAppearance.Name = .darkAqua
    ) -> [AccessibleElementSnapshot] {
        clearPendingMainRunLoopStop()
        defer { clearPendingMainRunLoopStop() }
        return AccessibilityAuditHelper.audit(view, size: size, appearance: appearance)
    }

    private func text(of element: AccessibleElementSnapshot?) -> String {
        [element?.value, element?.label, element?.title]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    private func makeIssue(
        id: String,
        code: String = "CS0001",
        message: String = "Problem",
        fileName: String = "Program.cs",
        line: Int = 1,
        detail: String? = nil,
        severity: WorkbenchDiagnosticSeverity = .error,
        source: String = "Roslyn",
        column: Int = 1,
        endLine: Int? = nil,
        endColumn: Int? = nil,
        path: String? = nil
    ) -> WorkbenchDiagnostic {
        WorkbenchDiagnostic(
            id: id,
            code: code,
            message: message,
            fileName: fileName,
            line: line,
            detail: detail,
            severity: severity,
            source: source,
            column: column,
            endLine: endLine,
            endColumn: endColumn,
            path: path
        )
    }

    /// Eight issues matching the Section 38 reference counts: 3 errors,
    /// 4 warnings and 1 info. Two errors are in Program.cs from Roslyn.
    private func makeEightIssues() -> [WorkbenchDiagnostic] {
        [
            makeIssue(
                id: "err-roslyn-program-18",
                code: "CS0103",
                message: "The name ‘café’ does not exist in this context.",
                fileName: "Program.cs",
                line: 18,
                detail: "Program.cs  ›  Line 18     Console.Write(café);",
                severity: .error,
                source: "Roslyn",
                column: 15,
                endLine: 18,
                endColumn: 19,
                path: "/workspace/Program.cs"
            ),
            makeIssue(
                id: "err-roslyn-program-21",
                code: "CS1002",
                message: "; expected",
                fileName: "Program.cs",
                line: 21,
                severity: .error,
                source: "Roslyn",
                column: 10,
                endLine: 21,
                endColumn: 11,
                path: "/workspace/Program.cs"
            ),
            makeIssue(
                id: "err-build-service",
                code: "CS0029",
                message: "Cannot implicitly convert type",
                fileName: "OrderService.cs",
                line: 12,
                severity: .error,
                source: "Build",
                column: 5,
                endLine: 12,
                endColumn: 18,
                path: "/workspace/Services/OrderService.cs"
            ),
            makeIssue(
                id: "warn-build-service",
                code: "CS8602",
                message: "Dereference of a possibly null reference.",
                fileName: "OrderService.cs",
                line: 42,
                severity: .warning,
                source: "Build",
                column: 13,
                endLine: 42,
                endColumn: 21,
                path: "/workspace/Services/OrderService.cs"
            ),
            makeIssue(
                id: "warn-xml-project",
                code: "XML001",
                message: "Unexpected element ‘Target’.",
                fileName: "Harbor.Api.csproj",
                line: 12,
                severity: .warning,
                source: "XML",
                column: 4,
                endLine: 12,
                endColumn: 10,
                path: "/workspace/Harbor.Api.csproj"
            ),
            makeIssue(
                id: "warn-roslyn-program-3",
                code: "CS0168",
                message: "The variable is declared but never used",
                fileName: "Program.cs",
                line: 3,
                severity: .warning,
                source: "Roslyn",
                column: 1,
                endLine: 3,
                endColumn: 10,
                path: "/workspace/Program.cs"
            ),
            makeIssue(
                id: "warn-roslyn-service",
                code: "CS0219",
                message: "The variable is assigned but its value is never used",
                fileName: "OrderService.cs",
                line: 44,
                severity: .warning,
                source: "Roslyn",
                column: 9,
                endLine: 44,
                endColumn: 15,
                path: "/workspace/Services/OrderService.cs"
            ),
            makeIssue(
                id: "info-roslyn-program-3",
                code: "IDE0005",
                message: "Remove unnecessary using directive",
                fileName: "Program.cs",
                line: 3,
                severity: .info,
                source: "Roslyn",
                column: 1,
                endLine: 3,
                endColumn: 19,
                path: "/workspace/Program.cs"
            ),
        ]
    }

    private func makeDocument(
        id: String,
        fileName: String,
        source: String,
        path: String? = nil
    ) throws -> WorkbenchDocument {
        var document = WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: .csharp,
            lineEnding: "LF"
        )
        if let path {
            document.fileURL = URL(fileURLWithPath: path)
        }
        document.editableText = source
        document.baseline = try DocumentFile(data: Data(source.utf8))
        document.codeLines = SourceSyntaxTokenizer.tokenize(
            text: source,
            documentLanguage: .csharp
        )
        return document
    }

    private struct LocatedRange {
        let range: NSRange
        let line: Int
        let column: Int
        let endLine: Int
        let endColumn: Int
    }

    /// Locates a single-line substring using UTF-16 offsets/columns, matching
    /// the diagnostic coordinate contract.
    private func locate(_ target: String, in source: String) throws -> LocatedRange {
        let ns = source as NSString
        let range = ns.range(of: target)
        try #require(range.location != NSNotFound)
        let starts = DocumentEditorText.lineStarts(in: ns)
        let lineIndex = DocumentEditorText.lineIndex(
            forUTF16Location: range.location,
            lineStarts: starts
        )
        let lineStart = starts[lineIndex]
        let column = range.location - lineStart + 1
        let endColumn = column + range.length
        return LocatedRange(
            range: range,
            line: lineIndex + 1,
            column: column,
            endLine: lineIndex + 1,
            endColumn: endColumn
        )
    }

    private func diagnostic(
        id: String,
        located: LocatedRange,
        fileName: String,
        path: String,
        source: String = "Roslyn",
        severity: WorkbenchDiagnosticSeverity = .error,
        code: String = "CS0103",
        message: String = "Problem"
    ) -> WorkbenchDiagnostic {
        WorkbenchDiagnostic(
            id: id,
            code: code,
            message: message,
            fileName: fileName,
            line: located.line,
            severity: severity,
            source: source,
            column: located.column,
            endLine: located.endLine,
            endColumn: located.endColumn,
            path: path
        )
    }

    // MARK: - #56 Filtering, counts and selection

    @Test("Severity, source and text filters combine and keep pre-filter counts")
    func combinedFiltersAndCounts() {
        let vm = WorkbenchViewModel()
        let issues = makeEightIssues()
        vm.issues = issues

        #expect(vm.filteredIssues.map(\.id) == issues.map(\.id))
        #expect(vm.issueCount(for: .error) == 3)
        #expect(vm.issueCount(for: .warning) == 4)
        #expect(vm.issueCount(for: .info) == 1)
        #expect(vm.issueCountText == "8 of 8 issues")
        #expect(vm.issueNavigationPositionText == "0 of 8")

        vm.issuesFilter = IssuesFilterState(
            severities: [.error],
            source: nil,
            text: "Program.cs"
        )
        #expect(vm.filteredIssues.map(\.id) == ["err-roslyn-program-18", "err-roslyn-program-21"])
        #expect(vm.issueCount(for: .error) == 3)
        #expect(vm.issueCount(for: .warning) == 4)
        #expect(vm.issueCount(for: .info) == 1)
        #expect(vm.issueCountText == "2 of 8 issues")
        #expect(vm.availableIssueSources.contains("Roslyn"))
        #expect(vm.availableIssueSources.contains("Build"))
        #expect(vm.availableIssueSources.contains("XML"))

        // Adding a source condition narrows the same rows; hidden rows remain
        // part of the pre-filter totals.
        vm.setIssueSourceFilter("Build")
        #expect(vm.filteredIssues.isEmpty)
        #expect(vm.issueCountText == "0 of 8 issues")
        #expect(vm.issueCount(for: .error) == 3)

        vm.setIssueSourceFilter("Roslyn")
        #expect(vm.filteredIssues.map(\.id) == ["err-roslyn-program-18", "err-roslyn-program-21"])

        // Text matches case-insensitively on codes, messages, files, sources
        // and details, and combines with severity/source using AND.
        vm.issuesFilter = IssuesFilterState(
            severities: [.warning],
            source: "Roslyn",
            text: "never used"
        )
        #expect(
            vm.filteredIssues.map(\.id)
                == ["warn-roslyn-program-3", "warn-roslyn-service"]
        )

        vm.clearIssueFilters()
        #expect(vm.filteredIssues.map(\.id) == issues.map(\.id))
        #expect(vm.issueCountText == "8 of 8 issues")
        #expect(!vm.issuesFilter.isActive)
    }

    @Test("Resolving an issue shrinks totals while hidden issues stay counted separately")
    func hiddenVersusResolved() {
        let vm = WorkbenchViewModel()
        var issues = makeEightIssues()
        vm.issues = issues
        vm.issuesFilter = IssuesFilterState(severities: [.error], source: nil, text: "Program.cs")
        #expect(vm.filteredIssues.count == 2)
        #expect(vm.issueCountText == "2 of 8 issues")

        // Hidden warning resolved by its provider: pre-filter totals shrink,
        // filtered results stay the same and hidden errors remain discoverable.
        issues.removeAll { $0.id == "warn-xml-project" }
        vm.issues = issues
        #expect(vm.filteredIssues.count == 2)
        #expect(vm.issueCount(for: .warning) == 3)
        #expect(vm.issueCountText == "2 of 7 issues")

        // Resolving a matching issue reduces both counts.
        issues.removeAll { $0.id == "err-roslyn-program-21" }
        vm.issues = issues
        #expect(vm.filteredIssues.map(\.id) == ["err-roslyn-program-18"])
        #expect(vm.issueCount(for: .error) == 2)
        #expect(vm.issueCountText == "1 of 6 issues")
    }

    @Test("Incoming reports remain subject to active filters")
    func incomingReportsStayFiltered() {
        let vm = WorkbenchViewModel()
        var issues = makeEightIssues()
        vm.issues = issues
        vm.issuesFilter = IssuesFilterState(severities: [.error], source: nil, text: "Program.cs")

        let matching = makeIssue(
            id: "err-new-matching",
            code: "CS1513",
            message: "} expected",
            fileName: "Program.cs",
            line: 30,
            severity: .error,
            source: "Roslyn",
            path: "/workspace/Program.cs"
        )
        let hidden = makeIssue(
            id: "warn-new-hidden",
            code: "CS8600",
            message: "Converting null literal",
            fileName: "Program.cs",
            line: 31,
            severity: .warning,
            source: "Roslyn",
            path: "/workspace/Program.cs"
        )
        issues.append(contentsOf: [matching, hidden])
        vm.issues = issues

        #expect(
            vm.filteredIssues.map(\.id)
                == ["err-roslyn-program-18", "err-roslyn-program-21", "err-new-matching"]
        )
        #expect(vm.issueCount(for: .error) == 4)
        #expect(vm.issueCount(for: .warning) == 5)
        #expect(vm.issueCountText == "3 of 10 issues")
    }

    @Test("Filtering out the selected issue clears the selection")
    func selectionReconciledWithFilter() {
        let vm = WorkbenchViewModel()
        let issues = makeEightIssues()
        vm.issues = issues
        vm.selectedIssueId = "err-roslyn-program-18"
        #expect(vm.selectedIssue?.id == "err-roslyn-program-18")

        vm.issuesFilter = IssuesFilterState(source: "Build", text: "")
        #expect(vm.selectedIssueId == nil)
        #expect(vm.selectedIssue == nil)
        #expect(vm.filteredIssues.map(\.id) == ["err-build-service", "warn-build-service"])

        // Removing the selected issue from the report clears it as well.
        vm.issuesFilter = IssuesFilterState()
        vm.selectedIssueId = "warn-build-service"
        vm.issues = issues.filter { $0.id != "warn-build-service" }
        #expect(vm.selectedIssueId == nil)
    }

    @Test("Filter model matches each condition independently")
    func filterModelMatching() {
        let issue = WorkbenchDiagnostic(
            id: "model-1",
            code: "CS0103",
            message: "The name ‘café’ does not exist",
            fileName: "Program.cs",
            line: 18,
            detail: "Console.Write(café);",
            severity: .error,
            source: "Roslyn",
            column: 15,
            endLine: 18,
            endColumn: 19,
            path: "/workspace/Program.cs"
        )

        #expect(IssuesFilterState().matches(issue))
        #expect(!IssuesFilterState().isActive)
        #expect(IssuesFilterState(severities: [.error]).matches(issue))
        #expect(!IssuesFilterState(severities: [.warning]).matches(issue))
        #expect(
            IssuesFilterState(severities: [.warning, .error]).matches(issue)
        )
        #expect(IssuesFilterState(source: "roslyn").matches(issue))
        #expect(!IssuesFilterState(source: "Build").matches(issue))
        #expect(IssuesFilterState(text: "  PROGRAM.CS  ").matches(issue))
        #expect(IssuesFilterState(text: "café").matches(issue))
        #expect(IssuesFilterState(text: "cs0103").matches(issue))
        #expect(!IssuesFilterState(text: "missing").matches(issue))
        #expect(IssuesFilterState(source: "   ").source == nil || !IssuesFilterState(source: "   ").isActive)
    }

    // MARK: - #56 Personal persistence

    @Test("Personal issue filters survive reopening and clearing persists")
    func filtersPersistAcrossReopen() {
        let suiteName = "mink.tests.issuesFilter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Exercise a pre-existing personal/project-adjacent key to ensure the
        // filter store writes only its own personal key.
        defaults.set("project-value", forKey: "mink.workspaceSessions.v1./tmp/Harbor")
        defaults.set(125, forKey: DesktopPreferenceID.editorZoomPercent.storageKey)

        let store = IssuesFilterStore(defaults: defaults)
        let vm = WorkbenchViewModel(issuesFilterStore: store)
        vm.issues = makeEightIssues()
        vm.issuesFilter = IssuesFilterState(
            severities: [.error],
            source: nil,
            text: "Program.cs"
        )
        #expect(vm.filteredIssues.count == 2)
        #expect(store.load() == vm.issuesFilter)
        #expect(defaults.data(forKey: IssuesFilterStore.defaultKey) != nil)

        // A fresh model over the same defaults domain simulates app relaunch.
        let reopened = WorkbenchViewModel(
            issuesFilterStore: IssuesFilterStore(defaults: defaults)
        )
        #expect(reopened.issuesFilter == vm.issuesFilter)
        reopened.issues = makeEightIssues()
        #expect(reopened.filteredIssues.count == 2)
        #expect(reopened.issueCountText == "2 of 8 issues")

        // Clearing filters restores every row and the cleared state survives.
        reopened.clearIssueFilters()
        #expect(reopened.issuesFilter == IssuesFilterState())
        #expect(reopened.filteredIssues.count == 8)
        let reloaded = IssuesFilterStore(defaults: defaults).load()
        #expect(reloaded == IssuesFilterState())

        // Unrelated stored values and personal desktop settings are untouched.
        #expect(defaults.string(forKey: "mink.workspaceSessions.v1./tmp/Harbor") == "project-value")
        #expect(defaults.integer(forKey: DesktopPreferenceID.editorZoomPercent.storageKey) == 125)
    }

    @Test("Damaged saved filters fall back to showing every issue")
    func corruptSavedFiltersFallBack() {
        let suiteName = "mink.tests.issuesFilter.corrupt.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(Data("not-json".utf8), forKey: IssuesFilterStore.defaultKey)

        let store = IssuesFilterStore(defaults: defaults)
        #expect(store.load() == IssuesFilterState())
        let vm = WorkbenchViewModel(issuesFilterStore: store)
        vm.issues = makeEightIssues()
        #expect(vm.filteredIssues.count == 8)
    }

    // MARK: - #57 Navigation and exact UTF-16 selection

    @Test("Activating a row selects its exact UTF-16 range across files after non-ASCII text")
    func activationSelectsExactUTF16RangeAcrossFiles() throws {
        let programLine = "    string s = \"😀 café\";"
        let programSource = """
        using System;
        class Program {
        \(programLine)
        }
        """
        let serviceLine = "    void Run() { var é = \"naïve\"; }"
        let serviceSource = """
        class OrderService {
        \(serviceLine)
        }
        """
        let program = try makeDocument(
            id: "Program.cs",
            fileName: "Program.cs",
            source: programSource,
            path: "/workspace/Program.cs"
        )
        let service = try makeDocument(
            id: "OrderService.cs",
            fileName: "OrderService.cs",
            source: serviceSource,
            path: "/workspace/Services/OrderService.cs"
        )
        let programLocation = try locate("café", in: programSource)
        let serviceLocation = try locate("é", in: serviceSource)
        let programIssue = diagnostic(
            id: "program-issue",
            located: programLocation,
            fileName: "Program.cs",
            path: "/workspace/Program.cs"
        )
        let serviceIssue = diagnostic(
            id: "service-issue",
            located: serviceLocation,
            fileName: "OrderService.cs",
            path: "/workspace/Services/OrderService.cs",
            severity: .warning
        )

        let vm = WorkbenchViewModel()
        vm.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [program.id: program, service.id: service]
        )
        // Start in the service document while only it is open; the program
        // document must be opened and brought forward by activation.
        vm.openDocument(service.id)
        #expect(vm.activeDocumentId == service.id)
        vm.issues = [programIssue, serviceIssue]
        vm.focusRegion(.bottomPanel)

        vm.selectIssue(programIssue.id)
        #expect(vm.selectedIssueId == programIssue.id)
        #expect(vm.activeDocumentId == program.id)
        #expect(vm.openDocumentIds.contains(program.id))
        #expect(vm.focusedRegion == .editor)
        #expect(vm.issueNavigationNotice == nil)

        let selectedProgramRange = try #require(vm.documents[program.id]?.selection?.range)
        #expect(selectedProgramRange == programLocation.range)
        #expect((programSource as NSString).substring(with: selectedProgramRange) == "café")
        let expectedEnd = DocumentEditorText.lineColumn(
            forUTF16Location: programLocation.range.location + programLocation.range.length,
            in: programSource
        )
        #expect(vm.documents[program.id]?.cursorLine == expectedEnd.line)
        #expect(vm.documents[program.id]?.cursorColumn == expectedEnd.column)
        #expect(vm.documents[program.id]?.editableText == programSource)
        #expect(vm.documents[program.id]?.isDirty == false)

        // Now activate the issue in the other document, not open yet.
        vm.selectIssue(serviceIssue.id)
        #expect(vm.activeDocumentId == service.id)
        #expect(vm.openDocumentIds.contains(service.id))
        let selectedServiceRange = try #require(vm.documents[service.id]?.selection?.range)
        #expect(selectedServiceRange == serviceLocation.range)
        #expect((serviceSource as NSString).substring(with: selectedServiceRange) == "é")
        // The earlier document's selection is retained for returning to it.
        #expect(
            vm.documents[program.id]?.selection
                == WorkbenchSelection(programLocation.range)
        )
    }

    @Test("Multiple problems at one position remain separate navigation steps")
    func multipleProblemsAtSamePosition() throws {
        let source = """
        class A {
            void M() { Console.Write(café); }
        }
        """
        let location = try locate("café", in: source)
        let document = try makeDocument(
            id: "A.cs",
            fileName: "A.cs",
            source: source,
            path: "/workspace/A.cs"
        )
        let first = diagnostic(
            id: "same-position-1",
            located: location,
            fileName: "A.cs",
            path: "/workspace/A.cs",
            code: "CS0103",
            message: "The name ‘café’ does not exist"
        )
        let second = diagnostic(
            id: "same-position-2",
            located: location,
            fileName: "A.cs",
            path: "/workspace/A.cs",
            source: "Build",
            code: "CS0103",
            message: "Duplicate report from build"
        )
        let third = diagnostic(
            id: "same-position-3",
            located: location,
            fileName: "A.cs",
            path: "/workspace/A.cs",
            severity: .warning,
            code: "IDE0005",
            message: "Using directive is unnecessary"
        )

        let vm = WorkbenchViewModel()
        vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [document.id: document])
        vm.openDocument(document.id)
        vm.issues = [first, second, third]

        vm.selectIssue(first.id)
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == second.id)
        #expect(vm.documents[document.id]?.selection?.range == location.range)
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == third.id)
        // Wraps past the last row back to the first.
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == first.id)
        // Wraps backwards from the first row to the last.
        vm.selectPreviousIssue()
        #expect(vm.selectedIssueId == third.id)
        vm.selectPreviousIssue()
        #expect(vm.selectedIssueId == second.id)
    }

    @Test("Next and Previous follow the filtered visible order and wrap")
    func nextPreviousFollowFilteredOrderAndWrap() {
        let vm = WorkbenchViewModel()
        let issues = makeEightIssues()
        vm.issues = issues
        vm.issuesFilter = IssuesFilterState(
            severities: [.error],
            source: "Roslyn",
            text: "Program.cs"
        )
        // Visible sequence: err-roslyn-program-18, err-roslyn-program-21.
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-18")
        #expect(vm.issueNavigationPositionText == "1 of 2")
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-21")
        #expect(vm.issueNavigationPositionText == "2 of 2")
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-18")
        vm.selectPreviousIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-21")

        // Hidden warnings are never visited by navigation.
        for _ in 0..<5 {
            vm.selectNextIssue()
            #expect(
                vm.selectedIssueId == "err-roslyn-program-18"
                    || vm.selectedIssueId == "err-roslyn-program-21"
            )
        }
        vm.clearIssueFilters()
        vm.selectedIssueId = nil
        vm.selectPreviousIssue()
        #expect(vm.selectedIssueId == "info-roslyn-program-3")
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-18")
    }

    @Test("A missing destination keeps the problem readable without navigating elsewhere")
    func missingDestinationKeepsDiagnosticReadable() throws {
        let source = """
        class A {
            void M() { }
        }
        """
        let document = try makeDocument(
            id: "A.cs",
            fileName: "A.cs",
            source: source,
            path: "/workspace/A.cs"
        )
        let initialSelection = NSRange(location: 6, length: 1)
        let validIssue = makeIssue(
            id: "valid",
            code: "CS0168",
            message: "Unused variable",
            fileName: "A.cs",
            line: 2,
            detail: "A.cs  ›  Line 2     Unused variable",
            severity: .warning,
            source: "Build",
            column: 5,
            endLine: 2,
            endColumn: 12,
            path: "/workspace/A.cs"
        )
        let missingIssue = makeIssue(
            id: "missing",
            code: "CS8602",
            message: "Dereference of a possibly null reference.",
            fileName: "OrderService.cs",
            line: 42,
            detail: "OrderService.cs  ›  Line 42     Possible null reference: customer",
            severity: .warning,
            source: "Build",
            column: 13,
            endLine: 42,
            endColumn: 21,
            path: "/workspace/Services/OrderService.cs"
        )
        let wrongFolderIssue = makeIssue(
            id: "wrong-folder",
            code: "CS0103",
            message: "The name does not exist",
            fileName: "A.cs",
            line: 1,
            severity: .error,
            source: "Roslyn",
            column: 1,
            endLine: 1,
            endColumn: 6,
            path: "/workspace/Other/A.cs"
        )

        let vm = WorkbenchViewModel()
        vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [document.id: document])
        vm.openDocument(document.id)
        vm.updateSelection(initialSelection, for: document.id)
        vm.issues = [validIssue, missingIssue, wrongFolderIssue]
        vm.focusRegion(.bottomPanel)

        vm.documentLoaders["/workspace/Services/OrderService.cs"] = {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var showedDialog = false
        vm.onDocumentReadFailure = { _, _ in showedDialog = true }
        vm.selectIssue(missingIssue.id)
        #expect(!showedDialog)
        #expect(vm.selectedIssueId == missingIssue.id)
        #expect(vm.activeDocumentId == document.id)
        #expect(vm.openDocumentIds == [document.id])
        #expect(vm.documents[document.id]?.selection?.range == initialSelection)
        #expect(vm.focusedRegion == .bottomPanel)
        #expect(vm.selectedIssue?.id == missingIssue.id)
        #expect(vm.selectedIssueDetail?.contains("OrderService.cs") == true)
        #expect(vm.issueNavigationNotice?.issueId == missingIssue.id)
        #expect(vm.issueNavigationNotice?.fileName == "OrderService.cs")
        #expect(vm.issueNavigationNotice?.title == "File unavailable")
        #expect(
            vm.issueNavigationNotice?.message
                == "OrderService.cs was moved or deleted."
        )

        // A same-named file in a different folder is not a substitute for the
        // missing destination and must not be navigated to.
        vm.selectIssue(wrongFolderIssue.id)
        #expect(vm.selectedIssueId == wrongFolderIssue.id)
        #expect(vm.activeDocumentId == document.id)
        #expect(vm.documents[document.id]?.selection?.range == initialSelection)
        #expect(
            vm.issueNavigationNotice?.message
                == "A.cs was moved or deleted."
        )

        // Selecting a resolvable problem clears the warning and navigates.
        vm.selectIssue(validIssue.id)
        #expect(vm.issueNavigationNotice == nil)
        #expect(vm.selectedIssueId == validIssue.id)
        let expected = try #require(
            DocumentDiagnosticMarkers.resolvedRange(
                for: validIssue,
                in: source as NSString
            )
        )
        #expect(vm.documents[document.id]?.selection?.range == expected)
        #expect(vm.focusedRegion == .editor)
    }

    // MARK: - Issues panel UI

    private func makeIssuesPanelModel() -> WorkbenchViewModel {
        let vm = WorkbenchViewModel()
        vm.languageStatus = LanguageStatus(
            state: "ready",
            project: "Harbor.Api.csproj",
            language: "C#"
        )
        vm.bottomPanelVisible = true
        vm.activeBottomPanelTab = .issues
        vm.issues = makeEightIssues()
        return vm
    }

    @Test("Local XML issues remain filterable while the language service is idle")
    func idleXMLPanel() {
        let vm = makeIssuesPanelModel()
        vm.languageStatus = LanguageStatus()
        vm.issues = [WorkbenchDiagnostic(code: "XML001", message: "Invalid",
                                         fileName: "App.csproj", line: 1, source: "XML")]
        vm.isIssuesFilterBarVisible = true
        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        #expect(elements.contains { $0.identifier == "workbench.issues.filter.bar" })
    }

    @Test("Filter bar exposes counts, conditions, clear action and filtered result count")
    func issuesFilterBarUI() throws {
        let vm = makeIssuesPanelModel()
        vm.isIssuesFilterBarVisible = true
        vm.issuesFilter = IssuesFilterState(
            severities: [.error],
            source: nil,
            text: "Program.cs"
        )
        vm.selectedIssueId = "err-roslyn-program-18"

        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.issues.filter.bar"))
        #expect(identifiers.contains("workbench.issues.filter.severity.error"))
        #expect(identifiers.contains("workbench.issues.filter.severity.warning"))
        #expect(identifiers.contains("workbench.issues.filter.severity.info"))
        #expect(identifiers.contains("workbench.issues.filter.source"))
        #expect(identifiers.contains("workbench.issues.filter.search"))
        #expect(identifiers.contains("workbench.issues.filter.clear"))
        #expect(identifiers.contains("workbench.issues.filter.status"))

        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.severity.error" })
                .contains("Errors  3")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.severity.warning" })
                .contains("Warnings  4")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.severity.info" })
                .contains("Info  1")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.source" })
                .contains("All Sources")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.search" })
                .contains("Program.cs")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.clear" })
                .contains("Clear Filters")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.status" })
                .contains("2 of 8 issues")
        )

        // Rows are filtered to the matching issues; hidden rows are absent.
        #expect(identifiers.contains("workbench.issues.row.err-roslyn-program-18"))
        #expect(identifiers.contains("workbench.issues.row.err-roslyn-program-21"))
        #expect(!identifiers.contains("workbench.issues.row.warn-roslyn-program-3"))
        #expect(!identifiers.contains("workbench.issues.row.err-build-service"))
        #expect(!identifiers.contains("workbench.issues.row.info-roslyn-program-3"))

        // Filter bar occupies the 40pt strip below the panel header.
        let bar = try #require(elements.first { $0.identifier == "workbench.issues.filter.bar" })
        #expect(abs(bar.frame.height - 40) < 1.5)
    }

    @Test("No matching issues shows the filtered empty state with clear action")
    func issuesFilteredEmptyStateUI() throws {
        let vm = makeIssuesPanelModel()
        vm.isIssuesFilterBarVisible = true
        vm.issuesFilter = IssuesFilterState(
            severities: [.error],
            source: "XML",
            text: ""
        )
        vm.selectedIssueId = "err-roslyn-program-18"

        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.issues.empty.title"))
        #expect(identifiers.contains("workbench.issues.empty.message"))
        #expect(identifiers.contains("workbench.issues.empty.clear"))
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.empty.title" })
                == "No matching issues"
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.empty.message" })
                == "Try changing or clearing your filters."
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.empty.clear" })
                .contains("Clear Filters")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.filter.status" })
                .contains("0 of 8 issues")
        )
        #expect(!elements.contains { ($0.identifier ?? "").hasPrefix("workbench.issues.row.") })
        #expect(!identifiers.contains("workbench.issues.detail"))
        #expect(!identifiers.contains("workbench.issues.summary"))

        // Clearing through the model restores every row and the empty state
        // disappears.
        vm.clearIssueFilters()
        let restored = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        let restoredIDs = Set(restored.compactMap(\.identifier))
        #expect(!restoredIDs.contains("workbench.issues.empty.title"))
        #expect(restoredIDs.contains("workbench.issues.row.info-roslyn-program-3"))
        #expect(
            text(of: restored.first { $0.identifier == "workbench.issues.filter.status" })
                .contains("8 of 8 issues")
        )
    }

    @Test("Missing file warning appears beside readable diagnostic details")
    func issuesUnavailableDestinationUI() throws {
        let vm = makeIssuesPanelModel()
        let missing = makeIssue(
            id: "missing-service",
            code: "CS8602",
            message: "Dereference of a possibly null reference.",
            fileName: "OrderService.cs",
            line: 42,
            detail: "OrderService.cs  ›  Line 42     Possible null reference: customer",
            severity: .warning,
            source: "Build",
            column: 13,
            endLine: 42,
            endColumn: 21,
            path: "/workspace/Services/OrderService.cs"
        )
        vm.issues = [missing]
        vm.selectIssue(missing.id)

        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.issues.notice"))
        let notice = elements.first { $0.identifier == "workbench.issues.notice" }
        #expect(text(of: notice).contains("File unavailable"))
        #expect(text(of: notice).contains("OrderService.cs was moved or deleted."))
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.detail" })
                .contains("Possible null reference: customer")
        )
        #expect(identifiers.contains("workbench.issues.row.missing-service"))
    }

    @Test("Issues header exposes previous/next navigation with visible position")
    func issuesNavigationHeaderUI() throws {
        let vm = makeIssuesPanelModel()
        vm.selectNextIssue()

        let elements = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workbench.issues.navigation.previous"))
        #expect(identifiers.contains("workbench.issues.navigation.next"))
        #expect(identifiers.contains("workbench.issues.navigation.position"))
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.navigation.previous" })
                .contains("Previous Issue")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.navigation.next" })
                .contains("Next Issue")
        )
        #expect(
            text(of: elements.first { $0.identifier == "workbench.issues.navigation.position" })
                .contains("1 of 8")
        )

        vm.selectNextIssue()
        let second = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        #expect(
            text(of: second.first { $0.identifier == "workbench.issues.navigation.position" })
                .contains("2 of 8")
        )

        // Opening the filter bar keeps the header focused on filtering.
        vm.toggleIssueFilterBar()
        let filtered = audit(
            WorkbenchBottomPanelView(viewModel: vm, style: .checkpointOutput),
            size: CGSize(width: 1096, height: 248)
        )
        let filteredIDs = Set(filtered.compactMap(\.identifier))
        #expect(!filteredIDs.contains("workbench.issues.navigation.previous"))
        #expect(filteredIDs.contains("workbench.issues.filter.bar"))
    }

    @Test("Mounted editor adopts and reveals the activated UTF-16 range")
    func mountedEditorAdoptsIssueRange() throws {
        let line = "    string s = \"😀 café\";"
        let source = """
        class Program {
        \(line)
        }
        """
        let located = try locate("café", in: source)
        let document = try makeDocument(
            id: "Program.cs",
            fileName: "Program.cs",
            source: source,
            path: "/workspace/Program.cs"
        )
        let issue = diagnostic(
            id: "editor-range",
            located: located,
            fileName: "Program.cs",
            path: "/workspace/Program.cs"
        )

        let model = WorkbenchViewModel()
        model.configureWorkspace(solutionTree: [], fileTree: [], documents: [document.id: document])
        model.openDocument(document.id)
        model.issues = [issue]

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 200)
        coordinator.configureCallbacks(for: model)
        let session = model.editorSession(for: document.id)
        coordinator.update(
            session: session,
            documentId: document.id,
            text: source,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            selection: model.documents[document.id]?.selection,
            language: .csharp
        )
        #expect(session.textView.selectedRange() == NSRange(location: 0, length: 0))

        model.selectIssue(issue.id)
        let updated = try #require(model.documents[document.id])
        coordinator.update(
            session: session,
            documentId: document.id,
            text: source,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: updated.cursorLine,
            cursorColumn: updated.cursorColumn,
            scrollOffset: updated.scrollOffset,
            zoomPercent: 100,
            isFocused: true,
            selection: updated.selection,
            language: .csharp,
            issueNavigationRevealToken: model.issueNavigationRevealToken
        )
        #expect(session.textView.selectedRange() == located.range)
        #expect((session.textView.string as NSString).substring(with: session.textView.selectedRange()) == "café")
    }

    @Test("An unlisted build file opens through the background loader at the reported range")
    func unlistedBuildFile() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".cs")
        try "😀 café".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let vm = WorkbenchViewModel()
        let shell = DesktopShellState(workbenchViewModel: vm)
        vm.loadsDocumentsInBackground = true
        vm.issues = [makeIssue(id: "build", fileName: url.lastPathComponent, source: "Build",
                               column: 4, endColumn: 8, path: url.path)]
        vm.selectIssue("build")
        await vm.pendingDocumentLoad?.value
        #expect(shell.workbenchViewModel.activeDocument?.selection?.range == NSRange(location: 3, length: 4))
        #expect(vm.issueNavigationNotice == nil)
    }

    // MARK: - Shell commands

    @Test("Shell routes Issues panel and next/previous problem commands")
    func shellIssueCommands() {
        let vm = WorkbenchViewModel()
        vm.issues = makeEightIssues()
        let state = DesktopShellState(workbenchViewModel: vm)
        state.surface = .workbench

        state.toggleIssuesPanel()
        #expect(vm.bottomPanelVisible)
        #expect(vm.activeBottomPanelTab == .issues)

        state.selectNextIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-18")
        vm.selectNextIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-21")
        vm.selectPreviousIssue()
        #expect(vm.selectedIssueId == "err-roslyn-program-18")
        vm.selectPreviousIssue()
        #expect(vm.selectedIssueId == "info-roslyn-program-3")
    }
}
