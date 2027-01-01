import SwiftUI
import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import Testing

@Suite("Workbench outline navigation and panel (#54, #31)")
@MainActor
struct WorkbenchOutlineWorkbenchTests {
    // MARK: - Helpers

    private func makeDocument(
        id: String,
        fileName: String,
        source: String,
        iconKind: WorkspaceTreeIconKind = .csharp
    ) throws -> WorkbenchDocument {
        var document = WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: iconKind,
            cursorLine: 1,
            cursorColumn: 1
        )
        document.baseline = try DocumentFile(data: Data(source.utf8))
        document.editableText = source
        return document
    }

    private func makeViewModel(
        documents: [WorkbenchDocument],
        activeID: String? = nil
    ) -> WorkbenchViewModel {
        let vm = WorkbenchViewModel()
        let map = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        vm.configureWorkspace(solutionTree: [], fileTree: [], documents: map)
        for document in documents {
            vm.openDocument(document.id)
        }
        if let activeID {
            vm.activateDocument(activeID)
        }
        return vm
    }

    private func firstEntry(
        named name: String,
        in outline: DocumentOutline
    ) -> DocumentOutlineEntry? {
        func search(_ entries: [DocumentOutlineEntry]) -> DocumentOutlineEntry? {
            for entry in entries {
                if entry.name == name { return entry }
                if let found = search(entry.children) { return found }
            }
            return nil
        }
        return search(outline.entries)
    }

    private let ordersSource = """
    namespace App;
    public class Order
    {
        public void Run() { }
        public int Count { get; set; }
    }
    """

    // MARK: - Navigation and refresh

    @Test("Selecting an outline entry moves the caret to its declaration and returns focus to the editor")
    func selectEntryNavigatesAndReturnsFocus() throws {
        let id = "Order.cs"
        let doc = try makeDocument(id: id, fileName: id, source: ordersSource)
        let vm = makeViewModel(documents: [doc], activeID: id)
        let outline = vm.outline(for: id)
        let run = try #require(firstEntry(named: "Run", in: outline))
        #expect(run.line == 4)
        #expect(run.column == 17)

        vm.focusRegion(.inspector)
        vm.selectOutlineEntry(run, for: id)
        #expect(vm.activeDocument?.cursorLine == 4)
        #expect(vm.activeDocument?.cursorColumn == 17)
        #expect(vm.focusedRegion == .editor)

        // The panel resolves selection through the same caret position.
        #expect(vm.outline(for: id).entry(onLine: 4)?.id == run.id)
    }

    @Test("Editing a markdown heading or C# declaration refreshes the outline immediately")
    func editingRefreshesOutline() throws {
        let mdID = "README.md"
        let readme = try makeDocument(
            id: mdID,
            fileName: mdID,
            source: "# First\n\nBody\n"
        )
        let vm = makeViewModel(documents: [readme], activeID: mdID)
        #expect(vm.outline(for: mdID).entries.map(\.name) == ["First"])

        let revisionBefore = vm.outlineRevision(for: mdID)
        vm.editDocument(mdID, text: "# Renamed\n\n## Child\n\nBody\n")
        #expect(vm.outlineRevision(for: mdID) > revisionBefore)
        let edited = vm.outline(for: mdID)
        #expect(edited.entries.map(\.name) == ["Renamed"])
        #expect(edited.entries.first?.children.map(\.name) == ["Child"])

        let csID = "Order.cs"
        let cs = try makeDocument(id: csID, fileName: csID, source: ordersSource)
        let csVM = makeViewModel(documents: [cs], activeID: csID)
        #expect(firstEntry(named: "Run", in: csVM.outline(for: csID)) != nil)
        let rewritten = ordersSource.replacingOccurrences(of: "Run", with: "Walk")
        csVM.editDocument(csID, text: rewritten)
        let refreshed = csVM.outline(for: csID)
        #expect(firstEntry(named: "Walk", in: refreshed) != nil)
        #expect(firstEntry(named: "Run", in: refreshed) == nil)
    }

    @Test("Outline derivation uses unsaved editable text rather than stale code lines")
    func derivesFromUnsavedTextInViewModel() throws {
        var doc = WorkbenchDocument(
            id: "Order.cs",
            fileName: "Order.cs",
            iconKind: .csharp,
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken("public class Old { }", .plain)]),
            ]
        )
        doc.editableText = "public class Current\n{\n    public void Go() { }\n}"
        let vm = makeViewModel(documents: [doc], activeID: doc.id)
        let names = vm.outline(for: doc.id).entries.first?.children.map(\.name)
        #expect(vm.outline(for: doc.id).entries.map(\.name) == ["Current"])
        #expect(names == ["Go"])
    }

    @Test("Outline results are cached per revision and stale derivations are discarded")
    func cacheRevisionAndStaleDiscard() throws {
        let id = "README.md"
        let first = try makeDocument(id: id, fileName: id, source: "# Old\n")
        let vm = makeViewModel(documents: [first], activeID: id)

        var deriveCalls = 0
        vm.outlineDeriver = { document in
            deriveCalls += 1
            return DocumentOutline.derive(from: document)
        }

        #expect(vm.outline(for: id).entries.map(\.name) == ["Old"])
        #expect(deriveCalls == 1)
        // Repeated renders and cursor-only updates reuse the cached outline.
        vm.updateCursor(line: 1, column: 3, for: id)
        #expect(vm.outline(for: id).entries.map(\.name) == ["Old"])
        #expect(deriveCalls == 1)

        vm.editDocument(id, text: "# New\n")
        #expect(vm.outline(for: id).entries.map(\.name) == ["New"])
        #expect(deriveCalls == 2)

        // A document change that arrives while derivation is in flight drops
        // the outdated entries and derives the current revision instead.
        let staleID = "Notes.md"
        let staleDoc = try makeDocument(id: staleID, fileName: staleID, source: "# Stale\n")
        let staleVM = makeViewModel(documents: [staleDoc], activeID: staleID)
        var staleCalls = 0
        staleVM.outlineDeriver = { document in
            staleCalls += 1
            if staleCalls == 1 {
                staleVM.editDocument(staleID, text: "# Fresh\n")
            }
            return DocumentOutline.derive(from: document)
        }
        let fresh = staleVM.outline(for: staleID)
        #expect(staleCalls == 2)
        #expect(fresh.entries.map(\.name) == ["Fresh"])
        #expect(staleVM.outline(for: staleID).entries.map(\.name) == ["Fresh"])
        #expect(staleCalls == 2)
    }

    // MARK: - Outline panel UI

    @Test("Outline panel renders nested rows and clears previous entries for unsupported documents")
    func panelRowsAndUnsupportedClearing() throws {
        let csID = "Order.cs"
        let jsonID = "appsettings.json"
        let order = try makeDocument(id: csID, fileName: csID, source: ordersSource)
        var json = WorkbenchDocument(
            id: jsonID,
            fileName: jsonID,
            iconKind: .braces
        )
        json.editableText = "{\"setting\": true}"
        let vm = makeViewModel(documents: [order, json], activeID: csID)

        let outline = vm.outline(for: csID)
        let namespace = try #require(outline.entries.first)
        let type = try #require(namespace.children.first)
        let method = try #require(type.children.first)
        let rowID = "workbench.outline.row.\(method.id)"
        let toggleID = "workbench.outline.toggle.\(type.id)"

        let csElements = AccessibilityAuditHelper.audit(
            WorkbenchOutlinePanelView(viewModel: vm, style: .checkpoint, rowHeight: 24),
            size: CGSize(width: 336, height: 500)
        )
        let csIDs = csElements.compactMap(\.identifier)
        #expect(csElements.first { $0.identifier == "workbench.outline.title" }?.label == "Document Outline")
        for control in ["follow", "collapse", "kinds", "more", "filter"] {
            #expect(csIDs.contains("workbench.outline.\(control)"))
        }
        #expect(csIDs.contains("workbench.outline.row.\(namespace.id)"))
        #expect(csIDs.contains("workbench.outline.row.\(type.id)"))
        #expect(csIDs.contains(rowID))
        #expect(csIDs.contains(toggleID))
        #expect(!csIDs.contains("workbench.outline.empty"))

        vm.activateDocument(jsonID)
        #expect(vm.outline(for: jsonID).isEmpty)

        let jsonElements = AccessibilityAuditHelper.audit(
            WorkbenchOutlinePanelView(viewModel: vm, style: .checkpoint, rowHeight: 24),
            size: CGSize(width: 336, height: 500)
        )
        let jsonIDs = jsonElements.compactMap(\.identifier)
        #expect(jsonIDs.contains("workbench.outline.empty"))
        #expect(!jsonIDs.contains(rowID))
        #expect(!jsonIDs.contains(toggleID))
        #expect(!jsonIDs.contains("workbench.outline.row.\(type.id)"))
        let empty = try #require(jsonElements.first { $0.identifier == "workbench.outline.empty" })
        #expect(empty.label?.contains("Outline") == true)
    }

    @Test("Outline panel shows an empty state without an active document or symbols")
    func panelEmptyStates() throws {
        let emptyVM = WorkbenchViewModel()
        let noDocumentElements = AccessibilityAuditHelper.audit(
            WorkbenchOutlinePanelView(viewModel: emptyVM, style: .checkpoint, rowHeight: 24),
            size: CGSize(width: 336, height: 400)
        )
        let noDocumentEmpty = try #require(
            noDocumentElements.first { $0.identifier == "workbench.outline.empty" }
        )
        #expect(noDocumentEmpty.label == "Open a document to see its outline.")
        AccessibilityAuditHelper.drainMainRunLoopStop()

        let blankID = "Empty.cs"
        let blank = try makeDocument(id: blankID, fileName: blankID, source: "\n\n")
        let blankVM = makeViewModel(documents: [blank], activeID: blankID)
        let blankElements = AccessibilityAuditHelper.audit(
            WorkbenchOutlinePanelView(viewModel: blankVM, style: .checkpoint, rowHeight: 24),
            size: CGSize(width: 336, height: 400)
        )
        let blankEmpty = try #require(
            blankElements.first { $0.identifier == "workbench.outline.empty" }
        )
        #expect(blankEmpty.label == "No symbols found in this document.")
        AccessibilityAuditHelper.drainMainRunLoopStop()
    }

    // MARK: - #31 panel behavior

    @Test("Opening the outline selects it, opening again hides it, and no duplicate panel appears")
    func outlinePanelSelectsTogglesWithoutDuplicates() throws {
        let id = "Order.cs"
        let doc = try makeDocument(id: id, fileName: id, source: ordersSource)
        let vm = makeViewModel(documents: [doc], activeID: id)
        #expect(!vm.isInspectorVisible)
        #expect(vm.selectedRightRailTab == .properties)

        vm.selectInspector(.outline)
        #expect(vm.isInspectorVisible)
        #expect(vm.selectedRightRailTab == .outline)

        #expect(vm.inspectorWidth == 336)
        vm.selectInspector(.properties)
        #expect(vm.inspectorWidth == WorkbenchPropertiesModel.defaultWidth)
        vm.selectInspector(.outline)
        #expect(vm.inspectorWidth == 336)
        let editorSession = vm.editorSession(for: id)
        let openElements = AccessibilityAuditHelper.audit(
            WorkbenchView(viewModel: vm, usesLiveResponsiveLayout: true),
            size: CGSize(width: 1280, height: 900)
        )
        #expect(editorSession.textView.superview == nil)
        #expect(editorSession.textView.delegate == nil)
        let openIDs = openElements.compactMap(\.identifier)
        #expect(openIDs.filter { $0 == "workbench.outline.title" }.count == 1)
        #expect(openIDs.filter { $0 == "workbench.outline.close" }.count == 1)
        #expect(openIDs.filter { $0 == "workbench.outline.panel" }.count == 1)
        let root = try #require(vm.outline(for: id).entries.first)
        #expect(openIDs.filter { $0 == "workbench.outline.row.\(root.id)" }.count == 1)
        AccessibilityAuditHelper.drainMainRunLoopStop()

        // Re-invoking the active tool toggles the panel off rather than
        // creating another instance.
        vm.selectInspector(.outline)
        #expect(!vm.isInspectorVisible)
        #expect(vm.selectedRightRailTab == .outline)
        let hiddenElements = AccessibilityAuditHelper.audit(
            WorkbenchView(viewModel: vm, usesLiveResponsiveLayout: true),
            size: CGSize(width: 1280, height: 900)
        )
        #expect(editorSession.textView.superview == nil)
        #expect(editorSession.textView.delegate == nil)
        let hiddenIDs = hiddenElements.compactMap(\.identifier)
        #expect(!hiddenIDs.contains("workbench.outline.title"))
        #expect(!hiddenIDs.contains("workbench.outline.panel"))
        AccessibilityAuditHelper.drainMainRunLoopStop()

        // Selecting it again reopens the single outline panel.
        vm.selectInspector(.outline)
        #expect(vm.isInspectorVisible)
        #expect(vm.selectedRightRailTab == .outline)
        let reopenedElements = AccessibilityAuditHelper.audit(
            WorkbenchView(viewModel: vm, usesLiveResponsiveLayout: true),
            size: CGSize(width: 1280, height: 900)
        )
        #expect(editorSession.textView.superview == nil)
        #expect(editorSession.textView.delegate == nil)
        let reopenedIDs = reopenedElements.compactMap(\.identifier)
        #expect(reopenedIDs.filter { $0 == "workbench.outline.title" }.count == 1)
        #expect(reopenedIDs.filter { $0 == "workbench.outline.row.\(root.id)" }.count == 1)
        AccessibilityAuditHelper.drainMainRunLoopStop()
    }

    @Test("Hiding the focused outline panel returns focus to the editor")
    func hidingFocusedOutlineReturnsFocusToEditor() {
        let vm = SampleHarborWorkspace.makeViewModel(for: .debug)

        vm.selectInspector(.outline)
        #expect(vm.isInspectorVisible)
        vm.focusRegion(.inspector)
        vm.selectInspector(.outline)
        #expect(!vm.isInspectorVisible)
        #expect(vm.focusedRegion == .editor)

        vm.selectInspector(.outline)
        vm.focusRegion(.inspector)
        vm.toggleInspector()
        #expect(!vm.isInspectorVisible)
        #expect(vm.focusedRegion == .editor)

        vm.selectInspector(.outline)
        vm.focusRegion(.inspector)
        vm.isInspectorVisible = false
        #expect(vm.focusedRegion == .editor)
    }

    @Test("Resizing the inspector keeps the editor and outline accessible")
    func resizingKeepsEditorAndOutlineAccessible() throws {
        let id = "Order.cs"
        let doc = try makeDocument(id: id, fileName: id, source: ordersSource)
        let vm = makeViewModel(documents: [doc], activeID: id)
        vm.selectInspector(.outline)
        let root = try #require(vm.outline(for: id).entries.first)
        let rowID = "workbench.outline.row.\(root.id)"

        let windowWidth: CGFloat = 1280
        let railWidth = MinkMetrics.toolRailWidth
        let reservedInspector = WorkbenchPropertiesModel.minimumWidth
        let sidebarWidth = vm.effectiveSidebarWidth(
            forAvailableWidth: max(0, windowWidth - 2 * railWidth - 280 - reservedInspector)
        )
        let centralWidth = windowWidth - railWidth - (railWidth + sidebarWidth)

        for width in [CGFloat(220), 336, 420] {
            vm.setInspectorWidth(width)
            #expect(vm.inspectorWidth == width)
            let inspectorWidth = vm.effectiveInspectorWidth(
                forAvailableWidth: max(0, centralWidth - 280)
            )
            let editorColumnWidth = centralWidth - inspectorWidth
            #expect(inspectorWidth == width)
            #expect(editorColumnWidth >= 280)
            #expect(inspectorWidth >= WorkbenchPropertiesModel.minimumWidth)

            let elements = AccessibilityAuditHelper.audit(
                WorkbenchView(viewModel: vm, usesLiveResponsiveLayout: false),
                size: CGSize(width: windowWidth, height: 900)
            )
            let ids = Set(elements.compactMap(\.identifier))
            let editorScrollAreas = elements.filter { element in
                element.role == "AXScrollArea"
                    && element.frame.height > 100
                    && abs(element.frame.width - editorColumnWidth) <= 1
            }
            #expect(!editorScrollAreas.isEmpty)
            let panel = try #require(elements.first { $0.identifier == "workbench.outline.panel" })
            #expect(abs(panel.frame.width - inspectorWidth) <= 1)
            #expect(ids.contains(rowID))
            #expect(ids.contains("workbench.outline.title"))
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }
    }
}

extension DesktopAppKitTestSuite {
    @Test("Document Outline matches board 36 in both appearances and expansion states")
    @MainActor
    static func outlineVisualTests() throws {
        let harness = VisualSnapshotHarness()
        let source = """
        using System;

        namespace Harbor.Api.Models;

        /// <summary>
        /// Represents a confirmed customer order.
        /// </summary>
        public sealed record Order(
            Guid Id,
            Guid CustomerId,
            decimal Subtotal,
            DateTimeOffset CreatedAt)
        {
            public decimal Total(decimal discount)
            {
                if (discount < 0 || discount > Subtotal)
                    throw new ArgumentOutOfRangeException(
                        nameof(discount));

                return Subtotal - discount;
            }
        }

        internal sealed class OrderPricing(Order order)
        {
            private decimal TaxRate => 0.08m;

            public decimal Payable(decimal discount) =>
                order.Total(discount) + Tax(order.Total(discount));

            private decimal Tax(decimal amount) => amount * TaxRate;
        }

        internal sealed class OrderValidator(Order order)
        {
            private bool HasCustomer => order.CustomerId != Guid.Empty;

            public bool IsValid() => HasCustomer && HasSubtotal();

            private bool HasSubtotal() => order.Subtotal > 0m;
        }
        """
        var doc = WorkbenchDocument(id: "Order.cs", fileName: "Order.cs", iconKind: .csharp)
        doc.editableText = source
        let vm = WorkbenchViewModel()
        vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [doc.id: doc])
        vm.openDocument(doc.id)
        let outline = vm.outline()
        let order = try #require(outline.entry(onLine: 8))
        for collapsed in [false, true] {
            vm.selectOutlineEntry(try #require(outline.entry(onLine: collapsed ? 8 : 14)))
            let path = vm.outlineBreadcrumbDocument(try #require(vm.activeDocument)).breadcrumbs.map(\.title)
            #expect(path == (collapsed ? ["Order.cs", "Order"] : ["Order.cs", "Order", "Total(decimal)"]))
            for dark in [false, true] {
                let name = "outline-" + (collapsed ? "collapsed-" : "expanded-") + (dark ? "dark" : "light")
                let image = try harness.renderView(
                    WorkbenchOutlinePanelView(viewModel: vm, collapsedIDs: collapsed ? [order.id] : [])
                        .overlay(alignment: .leading) { MinkPalette.line.color.frame(width: 1) },
                    size: CGSize(width: 336, height: 1034),
                    appearance: dark ? .darkAqua : .aqua
                )
                let report = try harness.compare(actual: image, referenceName: name)
                #expect(report.ssim >= 0.994, "\(name): \(report)")
                #expect(report.mismatchPercent <= 0.15, "\(name): \(report)")
                #expect(report.rawMismatchPercent <= 1.5, "\(name): \(report)")
            }
        }
    }
}
