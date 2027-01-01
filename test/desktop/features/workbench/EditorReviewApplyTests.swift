import AppKit
import Foundation
@testable import MinkFeatures
import Testing

@Suite("Editor review apply (#79)")
@MainActor
struct EditorReviewApplyTests {
    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    private func writeFile(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private func makeEditableDocument(
        id: String,
        url: URL,
        text: String,
        baselineText: String? = nil,
        recoveryRevision: Int = 1
    ) throws -> WorkbenchDocument {
        var document = WorkbenchDocument(
            id: id,
            fileName: url.lastPathComponent,
            iconKind: .csharp,
            cursorLine: 1,
            cursorColumn: 1,
            lineEnding: "LF"
        )
        document.fileURL = url
        document.baseline = try DocumentFile(data: Data((baselineText ?? text).utf8))
        document.editableText = text
        document.recoveryRevision = recoveryRevision
        return document
    }

    private func makeModel(
        documents: [WorkbenchDocument],
        activeID: String? = nil
    ) -> WorkbenchViewModel {
        let model = WorkbenchViewModel()
        model.draftAutosaver = nil
        model.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        )
        for document in documents {
            model.openDocument(document.id)
        }
        if let activeID {
            model.activateDocument(activeID)
        }
        return model
    }

    private func mount(
        _ model: WorkbenchViewModel,
        documentID: String,
        session: DocumentEditorSession,
        text: String,
        window: NSWindow
    ) -> (coordinator: DocumentEditorCoordinator, scrollView: NativeEditorScrollView) {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 220)
        coordinator.configureCallbacks(for: model)
        coordinator.update(
            session: session,
            documentId: documentID,
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: true,
            language: model.effectiveLanguage(forDocumentId: documentID)
        )
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        coordinator.windowDidChange()
        return (coordinator, scrollView)
    }

    private func uri(_ url: URL) -> String {
        url.absoluteString
    }

    @Test func reviewReplacementPreservesUnicodeBoundaries() throws {
        for (old, new) in [("A😀B", "A😃B"), ("A😀B", "A🨀B"), ("A\r\nB", "A\nB")] {
            let edit = try #require(DocumentEditorText.reviewReplacement(from: old, to: new))
            let range = try #require(Range(edit.range, in: old))
            #expect(old.replacingCharacters(in: range, with: edit.replacement).utf8.elementsEqual(new.utf8))
        }
    }

    // MARK: - Open buffers

    @Test("Accepting a valid proposal updates open buffers unsaved with per-document undo")
    func openBuffersApplyUnsavedWithUndo() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("First.cs")
        let secondURL = directory.appendingPathComponent("Second.cs")
        let firstBefore = "class First\n{\n    int x = 1;\n}\n"
        let secondBefore = "class Second\n{\n    int y = 2;\n}\n"
        try writeFile(firstBefore, to: firstURL)
        try writeFile(secondBefore, to: secondURL)

        let first = try makeEditableDocument(
            id: "First.cs",
            url: firstURL,
            text: firstBefore
        )
        let second = try makeEditableDocument(
            id: "Second.cs",
            url: secondURL,
            text: secondBefore
        )
        let model = makeModel(documents: [first, second], activeID: first.id)
        model.focusRegion(.editor)

        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let firstSession = model.editorSession(for: first.id)
        let mounted = mount(
            model,
            documentID: first.id,
            session: firstSession,
            text: firstBefore,
            window: window
        )
        defer { mounted.coordinator.dismantle(scrollView: mounted.scrollView) }
        _ = window.makeFirstResponder(firstSession.textView)
        #expect(window.firstResponder === firstSession.textView)
        firstSession.textView.setSelectedRange(NSRange(location: 3, length: 0))
        let selectionBefore = firstSession.textView.selectedRange()

        let firstAfter = "class First\n{\n    int x = 42;\n}\n"
        let secondAfter = "class Second\n{\n    int y = 99;\n}\n"
        try model.applyReview([
            EditorReviewChange(
                uri: uri(firstURL),
                version: 1,
                before: firstBefore,
                after: firstAfter
            ),
            EditorReviewChange(
                uri: uri(secondURL),
                version: 1,
                before: secondBefore,
                after: secondAfter
            ),
        ])

        // Model updates are unsaved, dirty, and keep the active editor/focus.
        #expect(model.documents[first.id]?.editableText == firstAfter)
        #expect(model.documents[first.id]?.isDirty == true)
        #expect(model.documents[first.id]?.recoveryRevision == 2)
        #expect(model.documents[second.id]?.editableText == secondAfter)
        #expect(model.documents[second.id]?.isDirty == true)
        #expect(model.activeDocumentId == first.id)
        #expect(model.focusedRegion == .editor)
        #expect(window.firstResponder === firstSession.textView)

        // The mounted active editor shows the after text as one undoable edit.
        #expect(firstSession.textView.string == firstAfter)
        #expect(firstSession.undoManager.canUndo)
        #expect(firstSession.textView.selectedRange() == selectionBefore)

        let secondSession = model.editorSession(for: second.id)
        #expect(secondSession.textView.string == secondAfter)
        #expect(secondSession.undoManager.canUndo)

        // Disk contents were never written.
        #expect(try String(contentsOf: firstURL, encoding: .utf8) == firstBefore)
        #expect(try String(contentsOf: secondURL, encoding: .utf8) == secondBefore)

        // Undo is per document: undoing First leaves Second untouched.
        firstSession.textView.undo(nil)
        #expect(firstSession.textView.string == firstBefore)
        #expect(model.documents[first.id]?.editableText == firstBefore)
        #expect(model.documents[first.id]?.isDirty == false)
        #expect(secondSession.textView.string == secondAfter)
        #expect(model.documents[second.id]?.editableText == secondAfter)
        #expect(model.documents[second.id]?.isDirty == true)

        // Undo on an unmounted document session updates its own model text.
        secondSession.textView.undo(nil)
        #expect(secondSession.textView.string == secondBefore)
        #expect(model.documents[second.id]?.editableText == secondBefore)
        #expect(model.documents[second.id]?.isDirty == false)
        #expect(firstSession.textView.string == firstBefore)

        // Redo stays scoped to its document as well.
        firstSession.textView.redo(nil)
        #expect(firstSession.textView.string == firstAfter)
        #expect(model.documents[first.id]?.editableText == firstAfter)
        #expect(model.documents[second.id]?.editableText == secondBefore)
    }

    @Test("Review proposals use current unsaved content instead of the disk baseline")
    func openUnsavedBufferUsesCurrentText() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Unsaved.cs")
        let diskText = "class Unsaved { }\n"
        let unsavedBefore = "class Unsaved\n{\n    // current unsaved edit\n}\n"
        let after = "class Unsaved\n{\n    // renamed\n}\n"
        try writeFile(diskText, to: url)

        var document = try makeEditableDocument(
            id: "Unsaved.cs",
            url: url,
            text: unsavedBefore,
            baselineText: diskText
        )
        document.isDirty = true
        let model = makeModel(documents: [document], activeID: document.id)

        // Stale proposal based on disk text is rejected atomically.
        #expect(throws: EditorReviewError.contentChanged(uri: uri(url))) {
            try model.applyReview([EditorReviewChange(
                uri: uri(url),
                version: 1,
                before: diskText,
                after: after
            )])
        }
        #expect(model.documents[document.id]?.editableText == unsavedBefore)
        #expect(!model.editorSession(for: document.id).undoManager.canUndo)

        try model.applyReview([EditorReviewChange(
            uri: uri(url),
            version: 1,
            before: unsavedBefore,
            after: after
        )])
        #expect(model.documents[document.id]?.editableText == after)
        #expect(model.documents[document.id]?.isDirty == true)
        #expect(try String(contentsOf: url, encoding: .utf8) == diskText)

        let session = model.editorSession(for: document.id)
        session.textView.undo(nil)
        #expect(model.documents[document.id]?.editableText == unsavedBefore)
        #expect(model.documents[document.id]?.isDirty == true)
        #expect(try String(contentsOf: url, encoding: .utf8) == diskText)
    }

    @Test("A no-op change validates without dirtying or adding undo history")
    func noOpChangeIsValidatedWithoutMutation() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Same.cs")
        let text = "class Same { }\n"
        try writeFile(text, to: url)
        let document = try makeEditableDocument(id: "Same.cs", url: url, text: text)
        let model = makeModel(documents: [document], activeID: document.id)

        try model.applyReview([EditorReviewChange(
            uri: uri(url),
            version: 1,
            before: text,
            after: text
        )])
        #expect(model.documents[document.id]?.editableText == text)
        #expect(model.documents[document.id]?.isDirty == false)
        #expect(model.documents[document.id]?.recoveryRevision == 1)
        #expect(!model.editorSession(for: document.id).undoManager.canUndo)
    }

    // MARK: - Unopened files

    @Test("Unopened files open as unsaved background tabs with their own undo")
    func unopenedFileOpensUnsavedInBackground() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let activeURL = directory.appendingPathComponent("Active.cs")
        let closedURL = directory.appendingPathComponent("Closed File.cs")
        let activeText = "class Active { }\n"
        let closedBefore = "class Closed { }\n"
        let closedAfter = "class Closed\n{\n    int value = 7;\n}\n"
        try writeFile(activeText, to: activeURL)
        try writeFile(closedBefore, to: closedURL)

        let active = try makeEditableDocument(
            id: "Active.cs",
            url: activeURL,
            text: activeText
        )
        let model = makeModel(documents: [active], activeID: active.id)
        model.workspaceTitle = "Harbor"
        model.workspaceLocationPath = directory.path
        model.focusRegion(.inspector)

        try model.applyReview([EditorReviewChange(
            uri: uri(closedURL),
            version: 0,
            before: closedBefore,
            after: closedAfter
        )])

        // The unopened file became an open dirty tab without stealing focus.
        let opened = try #require(model.openDocuments.first {
            $0.fileURL?.path == closedURL.resolvingSymlinksInPath().path
        })
        #expect(model.openDocumentIds.contains(opened.id))
        #expect(model.documents[opened.id]?.editableText == closedAfter)
        #expect(model.documents[opened.id]?.baseline?.text == closedBefore)
        #expect(model.documents[opened.id]?.isDirty == true)
        #expect(model.activeDocumentId == active.id)
        #expect(model.focusedRegion == .inspector)
        #expect(try String(contentsOf: closedURL, encoding: .utf8) == closedBefore)

        // The newly opened tab has a single undoable review edit.
        let session = model.editorSession(for: opened.id)
        #expect(session.textView.string == closedAfter)
        #expect(session.undoManager.canUndo)
        session.textView.undo(nil)
        #expect(session.textView.string == closedBefore)
        #expect(model.documents[opened.id]?.editableText == closedBefore)
        #expect(model.documents[opened.id]?.isDirty == false)
        session.textView.redo(nil)
        #expect(session.textView.string == closedAfter)
        #expect(model.documents[opened.id]?.editableText == closedAfter)
        #expect(model.documents[opened.id]?.isDirty == true)
        #expect(try String(contentsOf: closedURL, encoding: .utf8) == closedBefore)
    }

    @Test("Unopened file changes reject stale disk versions and disk-to-open races")
    func unopenedFileStaleChecks() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Destination.cs")
        let before = "class Destination { }\n"
        let after = "class Destination { int x; }\n"
        try writeFile(before, to: url)

        let model = WorkbenchViewModel()
        model.draftAutosaver = nil

        // Version 0 is the only valid binding for a disk-only destination.
        #expect(throws: EditorReviewError.staleVersion(
            uri: uri(url),
            proposed: 3,
            current: 0
        )) {
            try model.applyReview([EditorReviewChange(
                uri: uri(url),
                version: 3,
                before: before,
                after: after
            )])
        }
        #expect(model.openDocuments.isEmpty)

        // A file modified on disk after review is rejected without opening it.
        try writeFile("class Destination { int diskChange; }\n", to: url)
        #expect(throws: EditorReviewError.contentChanged(uri: uri(url))) {
            try model.applyReview([EditorReviewChange(
                uri: uri(url),
                version: 0,
                before: before,
                after: after
            )])
        }
        #expect(model.openDocuments.isEmpty)
        #expect(model.documents.isEmpty)

        // If the file became open before apply, the disk version no longer binds.
        try writeFile(before, to: url)
        let opened = try makeEditableDocument(
            id: "Destination.cs",
            url: url,
            text: before
        )
        let openModel = makeModel(documents: [opened], activeID: opened.id)
        #expect(throws: EditorReviewError.staleVersion(
            uri: uri(url),
            proposed: 0,
            current: 1
        )) {
            try openModel.applyReview([EditorReviewChange(
                uri: uri(url),
                version: 0,
                before: before,
                after: after
            )])
        }
        #expect(openModel.documents[opened.id]?.editableText == before)

        // Missing files are reported as unavailable.
        let missing = directory.appendingPathComponent("Missing.cs")
        #expect(throws: EditorReviewError.documentUnavailable(uri: uri(missing))) {
            try model.applyReview([EditorReviewChange(
                uri: uri(missing),
                version: 0,
                before: before,
                after: after
            )])
        }
    }

    // MARK: - Atomic rejection

    @Test("Any stale destination rejects the whole proposal without partial edits")
    func atomicRejectionAcrossDocuments() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = directory.appendingPathComponent("First.cs")
        let secondURL = directory.appendingPathComponent("Second.cs")
        let newURL = directory.appendingPathComponent("New.cs")
        let firstBefore = "class First { }\n"
        let secondBefore = "class Second { }\n"
        let newBefore = "class New { }\n"
        try writeFile(firstBefore, to: firstURL)
        try writeFile(secondBefore, to: secondURL)
        try writeFile(newBefore, to: newURL)

        let first = try makeEditableDocument(
            id: "First.cs",
            url: firstURL,
            text: firstBefore
        )
        let second = try makeEditableDocument(
            id: "Second.cs",
            url: secondURL,
            text: secondBefore
        )
        let model = makeModel(documents: [first, second], activeID: first.id)
        let firstSession = model.editorSession(for: first.id)

        // Second document has a stale version.
        #expect(throws: EditorReviewError.staleVersion(
            uri: uri(secondURL),
            proposed: 2,
            current: 1
        )) {
            try model.applyReview([
                EditorReviewChange(
                    uri: uri(firstURL),
                    version: 1,
                    before: firstBefore,
                    after: "class First { int x; }\n"
                ),
                EditorReviewChange(
                    uri: uri(secondURL),
                    version: 2,
                    before: secondBefore,
                    after: "class Second { int y; }\n"
                ),
            ])
        }
        #expect(model.documents[first.id]?.editableText == firstBefore)
        #expect(model.documents[first.id]?.isDirty == false)
        #expect(model.documents[first.id]?.recoveryRevision == 1)
        #expect(model.documents[second.id]?.editableText == secondBefore)
        #expect(!firstSession.undoManager.canUndo)

        // A conflicting unopened destination prevents the open document edit.
        let diskChanged = "class New { int diskChange; }\n"
        try writeFile(diskChanged, to: newURL)
        #expect(throws: EditorReviewError.contentChanged(uri: uri(newURL))) {
            try model.applyReview([
                EditorReviewChange(
                    uri: uri(firstURL),
                    version: 1,
                    before: firstBefore,
                    after: "class First { int x; }\n"
                ),
                EditorReviewChange(
                    uri: uri(newURL),
                    version: 0,
                    before: newBefore,
                    after: "class New { int z; }\n"
                ),
            ])
        }
        #expect(model.documents[first.id]?.editableText == firstBefore)
        #expect(model.openDocumentIds == [first.id, second.id])
        #expect(try String(contentsOf: newURL, encoding: .utf8) == diskChanged)
    }

    @Test("Invalid, duplicate, read-only, and IME-busy destinations are rejected before edits")
    func invalidDestinationsRejectAtomically() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Doc.cs")
        let text = "class Doc { }\n"
        try writeFile(text, to: url)
        let document = try makeEditableDocument(id: "Doc.cs", url: url, text: text)
        let model = makeModel(documents: [document], activeID: document.id)

        #expect(throws: EditorReviewError.invalidURI(uri: "untitled:Doc")) {
            try model.applyReview([EditorReviewChange(
                uri: "untitled:Doc",
                version: 1,
                before: text,
                after: "class Doc { int x; }\n"
            )])
        }

        // Different URI spellings of the same file are duplicate destinations.
        let duplicateURL = URL(fileURLWithPath: url.path).absoluteString
        #expect(throws: EditorReviewError.duplicateDocument(uri: duplicateURL)) {
            try model.applyReview([
                EditorReviewChange(
                    uri: uri(url),
                    version: 1,
                    before: text,
                    after: "class Doc { int x; }\n"
                ),
                EditorReviewChange(
                    uri: duplicateURL,
                    version: 1,
                    before: text,
                    after: "class Doc { int y; }\n"
                ),
            ])
        }
        #expect(model.documents[document.id]?.editableText == text)

        // Read-only open documents cannot receive review edits.
        var readOnly = document
        readOnly.editableText = nil
        let readOnlyModel = makeModel(documents: [readOnly], activeID: readOnly.id)
        #expect(throws: EditorReviewError.notEditable(uri: uri(url))) {
            try readOnlyModel.applyReview([EditorReviewChange(
                uri: uri(url),
                version: 1,
                before: text,
                after: "class Doc { int x; }\n"
            )])
        }

        // An active IME composition rejects the proposal without changes.
        let session = model.editorSession(for: document.id)
        session.bindForReview(
            documentId: document.id,
            text: text,
            lineEnding: "LF",
            selection: nil,
            language: .csharp,
            zoomPercent: 100
        )
        session.textView.setMarkedText(
            "にほん",
            selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(throws: EditorReviewError.editorBusy(uri: uri(url))) {
            try model.applyReview([EditorReviewChange(
                uri: uri(url),
                version: 1,
                before: text,
                after: "class Doc { int x; }\n"
            )])
        }
        #expect(document.editableText == text)
        #expect(model.documents[document.id]?.editableText == text)
        #expect(model.documents[document.id]?.isDirty == false)
        #expect(session.textView.hasMarkedText())
        session.textView.unmarkText()
    }

    @Test("Review apply records one distinct undo action after existing editor history")
    func reviewUndoIsSeparateFromPriorEdits() throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("History.cs")
        let before = "abc"
        try writeFile(before, to: url)
        let document = try makeEditableDocument(
            id: "History.cs",
            url: url,
            text: before,
            recoveryRevision: 1
        )
        let model = makeModel(documents: [document], activeID: document.id)
        let session = model.editorSession(for: document.id)
        session.bindForReview(
            documentId: document.id,
            text: before,
            lineEnding: "LF",
            selection: nil,
            language: .csharp,
            zoomPercent: 100
        )
        session.textView.setSelectedRange(NSRange(location: 3, length: 0))
        session.textView.insertText("d", replacementRange: NSRange(location: 3, length: 0))
        // Finish the typing event so its undo group closes, as it would before
        // a separate review action is accepted in the running app.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        #expect(session.textView.string == "abcd")
        #expect(model.documents[document.id]?.editableText == "abcd")
        let edited = try #require(model.documents[document.id]?.recoveryRevision)

        try model.applyReview([EditorReviewChange(
            uri: uri(url),
            version: Int64(edited),
            before: "abcd",
            after: "xyz"
        )])
        #expect(session.textView.string == "xyz")
        #expect(model.documents[document.id]?.editableText == "xyz")

        // One undo reverts only the review change, preserving the earlier edit.
        session.textView.undo(nil)
        #expect(session.textView.string == "abcd")
        #expect(model.documents[document.id]?.editableText == "abcd")
        session.textView.undo(nil)
        #expect(session.textView.string == before)
        #expect(model.documents[document.id]?.editableText == before)
    }

    @Test("An empty proposal applies nothing")
    func emptyProposalIsNoOp() {
        let model = WorkbenchViewModel()
        model.draftAutosaver = nil
        #expect(throws: Never.self) {
            try model.applyReview([])
        }
        #expect(model.openDocuments.isEmpty)
    }
}
