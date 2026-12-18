import AppKit
import Foundation
@testable import MinkFeatures
import Testing

@Suite("Document selection wiring")
@MainActor
struct DocumentSelectionWiringTests {
    @Test("Editor selection restores from the document model and reports changes back")
    func selectionRoundTrip() {
        let model = WorkbenchViewModel()
        var document = WorkbenchDocument(
            id: "Doc.cs",
            fileName: "Doc.cs",
            breadcrumbs: [BreadcrumbSegment(id: "name", icon: .fileCode, title: "Doc.cs", isCurrent: true)],
            lineEnding: "LF"
        )
        document.editableText = "hello world"
        document.baseline = try? DocumentFile(data: Data("hello world".utf8))
        model.configureWorkspace(solutionTree: [], fileTree: [], documents: ["Doc.cs": document])
        model.openDocument("Doc.cs")
        model.updateCursor(line: 1, column: 3, for: "Doc.cs")
        model.updateSelection(NSRange(location: 2, length: 3), for: "Doc.cs")

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        coordinator.configureCallbacks(for: model)
        let session = DocumentEditorSession()
        coordinator.update(
            session: session,
            documentId: "Doc.cs",
            text: "hello world",
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 3,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            selection: model.documents["Doc.cs"]?.selection
        )
        #expect(session.textView.selectedRange() == NSRange(location: 2, length: 3))

        session.textView.setSelectedRange(NSRange(location: 4, length: 2))
        coordinator.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: session.textView)
        )
        #expect(model.documents["Doc.cs"]?.selection == WorkbenchSelection(location: 4, length: 2))
        #expect(model.documents["Doc.cs"]?.cursorColumn == 7)

        model.updateSelection(NSRange(location: 0, length: 5), for: "Doc.cs")
        #expect(model.documents["Doc.cs"]?.selection == WorkbenchSelection(location: 0, length: 5))
        #expect(model.documents["Doc.cs"]?.cursorColumn == 6)
    }
}
