import AppKit
import Foundation
@testable import MinkFeatures
import Testing

@Suite("Editor interaction features (#49–#52)")
@MainActor
struct EditorInteractionTests {
    // MARK: - Helpers

    private func makeEditor(
        text: String,
        language: DocumentLanguage = .csharp,
        lineEnding: String = "LF",
        isEditable: Bool = true,
        documentId: String = "doc"
    ) -> (coordinator: DocumentEditorCoordinator, scrollView: NativeEditorScrollView, session: DocumentEditorSession) {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        let session = DocumentEditorSession()
        coordinator.update(
            session: session,
            documentId: documentId,
            text: text,
            isEditable: isEditable,
            lineEnding: lineEnding,
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            language: language
        )
        return (coordinator, scrollView, session)
    }

    private func reportSelection(
        _ coordinator: DocumentEditorCoordinator,
        _ textView: NativeDocumentTextView
    ) {
        coordinator.textViewDidChangeSelection(
            Notification(
                name: NSTextView.didChangeSelectionNotification,
                object: textView
            )
        )
    }

    private func keyEvent(
        characters: String,
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    @Test func formatSelectionRequiresCommandKThenCommandF() throws {
        let (coordinator, scroll, session) = makeEditor(text: "int x=1;")
        defer { coordinator.dismantle(scrollView: scroll) }
        let editor = session.textView
        var commands: [EditorAssistanceKey] = []
        editor.onAssistanceKey = { commands.append($0); return true }
        let k = try keyEvent(characters: "k", keyCode: 40, flags: .command)
        let f = try keyEvent(characters: "f", keyCode: 3, flags: .command)
        #expect(!editor.handleEditorShortcut(k))
        editor.setSelectedRange(NSRange(location: 0, length: 8))
        #expect(!editor.handleEditorShortcut(f))
        #expect(editor.handleEditorShortcut(k))
        #expect(editor.handleEditorShortcut(f))
        #expect(!editor.handleEditorShortcut(f))
        #expect(editor.handleEditorShortcut(k))
        let x = try keyEvent(characters: "x", keyCode: 7, flags: .command)
        #expect(!editor.handleEditorShortcut(x))
        #expect(!editor.handleEditorShortcut(f))
        #expect(commands == [.formatSelection])
        #expect(editor.string == "int x=1;")
    }

    @Test func f2RoutesToRenameAndTextFieldsOwnOptionBrackets() throws {
        let (coordinator, scroll, session) = makeEditor(text: "var total = 1;")
        defer { coordinator.dismantle(scrollView: scroll) }
        let editor = session.textView
        var commands: [EditorAssistanceKey] = []
        editor.onAssistanceKey = { commands.append($0); return true }
        let f2 = try keyEvent(characters: "\u{F705}", keyCode: 120, flags: [])
        #expect(editor.handleEditorShortcut(f2))
        #expect(commands == [.renameSymbol])
        editor.onAssistanceKey = { _ in false }
        #expect(!editor.handleEditorShortcut(f2))

        #expect(!isTextEntryFieldResponder(editor))
        #expect(isTextEntryFieldResponder(NSTextView()))
        #expect(isTextEntryFieldResponder(NSTextField()))

        let optionLeft = try keyEvent(characters: "[", keyCode: 33, flags: .option)
        let optionRight = try keyEvent(characters: "]", keyCode: 30, flags: .option)
        #expect(optionLeft.modifierFlags.contains(.option))
        #expect(optionRight.modifierFlags.contains(.option))
    }

    // MARK: - #49 Bracket highlighting

    @Test("Bracket highlight marks only the corresponding nested pair without touching selection or undo")
    func bracketHighlightNestedPair() throws {
        let text = "outer(inner[value]{x})"
        let (coordinator, scrollView, session) = makeEditor(text: text)
        defer { coordinator.dismantle(scrollView: scrollView) }
        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager)

        // Caret after the outer opener.
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges == [
            NSRange(location: 5, length: 1),
            NSRange(location: 21, length: 1),
        ])
        #expect(layoutManager.temporaryAttribute(.underlineStyle, atCharacterIndex: 5, effectiveRange: nil) == nil)
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 5,
            effectiveRange: nil
        ) != nil)
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 21,
            effectiveRange: nil
        ) != nil)
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 6,
            effectiveRange: nil
        ) == nil)
        #expect(textView.selectedRange() == NSRange(location: 6, length: 0))
        #expect(!session.undoManager.canUndo)

        // Move to the inner square opener: the previous outer highlight is
        // replaced by the inner pair only.
        textView.setSelectedRange(NSRange(location: 12, length: 0))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges == [
            NSRange(location: 11, length: 1),
            NSRange(location: 17, length: 1),
        ])
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 5,
            effectiveRange: nil
        ) == nil)
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 21,
            effectiveRange: nil
        ) == nil)
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 11,
            effectiveRange: nil
        ) != nil)
        #expect(textView.selectedRange() == NSRange(location: 12, length: 0))
        #expect(!session.undoManager.canUndo)

        // At the inner brace closer's end, only the inner brace pair matches.
        textView.setSelectedRange(NSRange(location: 21, length: 0))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges == [
            NSRange(location: 18, length: 1),
            NSRange(location: 20, length: 1),
        ])
    }

    @Test("Unmatched delimiter and moves away clear previous bracket highlights")
    func bracketHighlightClears() throws {
        let text = "(a))"
        let (coordinator, scrollView, session) = makeEditor(text: text)
        defer { coordinator.dismantle(scrollView: scrollView) }
        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager)

        textView.setSelectedRange(NSRange(location: 1, length: 0))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges == [
            NSRange(location: 0, length: 1),
            NSRange(location: 2, length: 1),
        ])
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 0,
            effectiveRange: nil
        ) != nil)

        // Caret after the unmatched final closer clears the old highlight.
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges.isEmpty)
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 0,
            effectiveRange: nil
        ) == nil)
        #expect(layoutManager.temporaryAttribute(
            .backgroundColor,
            atCharacterIndex: 2,
            effectiveRange: nil
        ) == nil)
        #expect(textView.selectedRange() == NSRange(location: 4, length: 0))
        #expect(!session.undoManager.canUndo)

        // Highlight a pair again, then move to text with no adjacent bracket.
        let editor = makeEditor(text: "(ab)")
        defer { editor.coordinator.dismantle(scrollView: editor.scrollView) }
        let second = editor.session.textView
        second.setSelectedRange(NSRange(location: 1, length: 0))
        reportSelection(editor.coordinator, second)
        #expect(!second.bracketHighlightRanges.isEmpty)
        second.setSelectedRange(NSRange(location: 2, length: 0))
        reportSelection(editor.coordinator, second)
        #expect(second.bracketHighlightRanges.isEmpty)
    }

    @Test("Deleting one side of a pair clears its bracket highlight")
    func bracketHighlightClearsOnEdit() {
        let (coordinator, scrollView, session) = makeEditor(text: "(x)")
        defer { coordinator.dismantle(scrollView: scrollView) }
        let textView = session.textView

        textView.setSelectedRange(NSRange(location: 1, length: 0))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges == [
            NSRange(location: 0, length: 1),
            NSRange(location: 2, length: 1),
        ])

        // Delete the closer; the remaining opener has no match.
        textView.insertText("", replacementRange: NSRange(location: 2, length: 1))
        #expect(textView.string == "(x")
        #expect(textView.bracketHighlightRanges.isEmpty)
    }

    @Test("Direct caret changes refresh the bracket highlight immediately")
    func bracketHighlightFollowsSelectionSetter() {
        let (coordinator, scrollView, session) = makeEditor(text: "outer(inner)")
        defer { coordinator.dismantle(scrollView: scrollView) }
        let textView = session.textView

        textView.setSelectedRange(NSRange(location: 6, length: 0))
        #expect(textView.bracketHighlightRanges == [
            NSRange(location: 5, length: 1),
            NSRange(location: 11, length: 1),
        ])
        textView.setSelectedRange(NSRange(location: 7, length: 0))
        #expect(textView.bracketHighlightRanges.isEmpty)
    }

    @Test("A non-empty selection clears bracket highlighting")
    func bracketHighlightRequiresCaret() {
        let (coordinator, scrollView, session) = makeEditor(text: "(ab)")
        defer { coordinator.dismantle(scrollView: scrollView) }
        let textView = session.textView
        textView.setSelectedRange(NSRange(location: 1, length: 0))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges.count == 2)

        textView.setSelectedRange(NSRange(location: 1, length: 2))
        reportSelection(coordinator, textView)
        #expect(textView.bracketHighlightRanges.isEmpty)
    }

    // MARK: - #50 Toggle line comment

    @Test("Toggling comments is a single undoable edit and reports text changes")
    func toggleCommentUndo() {
        let original = "    one\n    two"
        let (coordinator, scrollView, session) = makeEditor(
            text: original,
            language: .csharp
        )
        defer { coordinator.dismantle(scrollView: scrollView) }
        var emitted: [String] = []
        coordinator.onTextChange = { _, text in emitted.append(text) }
        let textView = session.textView
        textView.setSelectedRange(NSRange(
            location: 0,
            length: (original as NSString).length
        ))

        textView.toggleLineComment(nil)
        #expect(textView.string == "    // one\n    // two")
        #expect(emitted.last == "    // one\n    // two")
        #expect(session.undoManager.canUndo)

        textView.undo(nil)
        #expect(textView.string == original)
        #expect(emitted.last == original)
        #expect(!session.undoManager.canUndo)

        textView.redo(nil)
        #expect(textView.string == "    // one\n    // two")
    }

    @Test("Toggle comment is a no-op for unsupported languages and read-only documents")
    func toggleCommentNoOps() {
        let plain = "one\ntwo"
        let (plainCoordinator, plainScroll, plainSession) = makeEditor(
            text: plain,
            language: .plainText
        )
        defer { plainCoordinator.dismantle(scrollView: plainScroll) }
        var emitted: [String] = []
        plainCoordinator.onTextChange = { _, text in emitted.append(text) }
        let plainView = plainSession.textView
        let selection = NSRange(location: 0, length: 7)
        plainView.setSelectedRange(selection)
        plainView.toggleLineComment(nil)
        #expect(plainView.string == plain)
        #expect(plainView.selectedRange() == selection)
        #expect(!plainSession.undoManager.canUndo)
        #expect(emitted.isEmpty)

        let readOnly = "one\ntwo"
        let (roCoordinator, roScroll, roSession) = makeEditor(
            text: readOnly,
            language: .csharp,
            isEditable: false
        )
        defer { roCoordinator.dismantle(scrollView: roScroll) }
        let roView = roSession.textView
        roView.setSelectedRange(NSRange(location: 0, length: 0))
        roView.toggleLineComment(nil)
        roView.moveLineDown(nil)
        roView.duplicateLine(nil)
        #expect(roView.string == readOnly)
        #expect(!roSession.undoManager.canUndo)
    }

    // MARK: - #51 Move lines

    @Test("Moving lines is reversible with a single undo and boundary moves are no-ops")
    func moveLinesUndoAndBoundaries() {
        let original = "one\ntwo\nthree"
        let (coordinator, scrollView, session) = makeEditor(text: original)
        defer { coordinator.dismantle(scrollView: scrollView) }
        var emitted: [String] = []
        coordinator.onTextChange = { _, text in emitted.append(text) }
        let textView = session.textView

        // Move the second line down.
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        textView.moveLineDown(nil)
        #expect(textView.string == "one\nthree\ntwo")
        #expect(emitted.last == "one\nthree\ntwo")
        #expect(textView.selectedRange() == NSRange(location: 10, length: 0))
        #expect(session.undoManager.canUndo)
        #expect(!textView.string.hasSuffix("\n"))

        textView.undo(nil)
        #expect(textView.string == original)
        #expect(emitted.last == original)
        #expect(!session.undoManager.canUndo)

        // Moving the first line up or the last line down changes nothing.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.moveLineUp(nil)
        #expect(textView.string == original)
        textView.setSelectedRange(NSRange(location: 8, length: 0))
        textView.moveLineDown(nil)
        #expect(textView.string == original)
        #expect(!session.undoManager.canUndo)
    }

    // MARK: - #52 Duplicate line or block

    @Test("Duplicating the last line is one undo and never touches the clipboard")
    func duplicateLineUndoAndClipboard() {
        let original = "a\nb"
        let (coordinator, scrollView, session) = makeEditor(text: original)
        defer { coordinator.dismantle(scrollView: scrollView) }
        var emitted: [String] = []
        coordinator.onTextChange = { _, text in emitted.append(text) }
        let textView = session.textView

        let pasteboardChangeCount = NSPasteboard.general.changeCount
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        textView.duplicateLine(nil)
        #expect(textView.string == "a\nb\nb")
        #expect(emitted.last == "a\nb\nb")
        #expect(textView.selectedRange() == NSRange(location: 4, length: 0))
        #expect(NSPasteboard.general.changeCount == pasteboardChangeCount)
        #expect(session.undoManager.canUndo)

        textView.undo(nil)
        #expect(textView.string == original)
        #expect(emitted.last == original)
        #expect(!session.undoManager.canUndo)
    }

    @Test("Duplicating a block preserves CRLF endings")
    func duplicateBlockEndings() {
        let original = "  one\r\n    two\r\ntail"
        let (coordinator, scrollView, session) = makeEditor(
            text: original,
            lineEnding: "CRLF"
        )
        defer { coordinator.dismantle(scrollView: scrollView) }
        let textView = session.textView
        let tailLocation = (original as NSString).range(of: "tail").location
        textView.setSelectedRange(NSRange(location: 0, length: tailLocation))

        textView.duplicateLine(nil)
        #expect(textView.string == "  one\r\n    two\r\n  one\r\n    two\r\ntail")
        #expect(session.undoManager.canUndo)
        textView.undo(nil)
        #expect(textView.string == original)
        #expect(!session.undoManager.canUndo)
    }

    // MARK: - Key equivalents

    @Test("Editor key equivalents trigger the line commands")
    func editorKeyEquivalents() throws {
        let (coordinator, scrollView, session) = makeEditor(text: "one\ntwo")
        defer { coordinator.dismantle(scrollView: scrollView) }
        let textView = session.textView

        // Option+Down moves the first line down.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.keyDown(with: try keyEvent(
            characters: "",
            keyCode: 125,
            flags: [.option]
        ))
        #expect(textView.string == "two\none")
        textView.undo(nil)
        #expect(textView.string == "one\ntwo")

        // Both Cmd+/ and Cmd+Shift+7 toggle the line comment.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.keyDown(with: try keyEvent(
            characters: "/",
            keyCode: 44,
            flags: [.command]
        ))
        #expect(textView.string == "// one\ntwo")
        textView.undo(nil)
        #expect(textView.string == "one\ntwo")

        textView.keyDown(with: try keyEvent(
            characters: "7",
            keyCode: 26,
            flags: [.command, .shift]
        ))
        #expect(textView.string == "// one\ntwo")
        textView.undo(nil)
        #expect(textView.string == "one\ntwo")

        // Cmd+Shift+D duplicates the current line.
        textView.setSelectedRange(NSRange(location: 4, length: 0))
        textView.keyDown(with: try keyEvent(
            characters: "D",
            keyCode: 2,
            flags: [.command, .shift]
        ))
        #expect(textView.string == "one\ntwo\ntwo")
    }

    // MARK: - View model command wiring

    @Test("View model commands edit the active bound editor session and update the document")
    func viewModelCommands() throws {
        let model = WorkbenchViewModel()
        let original = "one\ntwo"
        var document = WorkbenchDocument(
            id: "Doc.cs",
            fileName: "Doc.cs",
            lineEnding: "LF",
            language: "C#"
        )
        document.editableText = original
        document.baseline = try DocumentFile(data: Data(original.utf8))
        model.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: ["Doc.cs": document]
        )
        model.openDocument("Doc.cs")
        let session = model.editorSession(for: "Doc.cs")

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        coordinator.configureCallbacks(for: model)
        coordinator.update(
            session: session,
            documentId: "Doc.cs",
            text: original,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 2,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            language: .csharp
        )

        model.moveLineUp()
        #expect(session.textView.string == "two\none")
        #expect(model.documents["Doc.cs"]?.editableText == "two\none")

        session.textView.undo(nil)
        #expect(session.textView.string == original)
        #expect(model.documents["Doc.cs"]?.editableText == original)

        session.textView.setSelectedRange(NSRange(location: 0, length: 7))
        model.toggleLineComment()
        #expect(session.textView.string == "// one\n// two")

        session.textView.setSelectedRange(NSRange(location: 1, length: 0))
        model.duplicateLine()
        #expect(session.textView.string == "// one\n// one\n// two")
    }
}
