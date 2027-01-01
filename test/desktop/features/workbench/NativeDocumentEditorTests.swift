import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("Native document editor")
@MainActor
struct NativeDocumentEditorTests {
    // MARK: - Helpers

    private func apply(
        _ coordinator: DocumentEditorCoordinator,
        session: DocumentEditorSession,
        documentId: String = "doc",
        text: String,
        lineEnding: String = "LF",
        cursorLine: Int = 1,
        cursorColumn: Int = 1,
        scrollOffset: CGFloat = 0,
        zoomPercent: Int = 100,
        isFocused: Bool = false
    ) {
        coordinator.update(
            session: session,
            documentId: documentId,
            text: text,
            isEditable: true,
            lineEnding: lineEnding,
            cursorLine: cursorLine,
            cursorColumn: cursorColumn,
            scrollOffset: scrollOffset,
            zoomPercent: zoomPercent,
            isFocused: isFocused
        )
        pumpMainRunLoop()
    }

    private func pumpMainRunLoop() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }

    private func settle(
        _ scrollView: NativeEditorScrollView,
        _ coordinator: DocumentEditorCoordinator
    ) {
        pumpMainRunLoop()
        scrollView.tile()
        scrollView.layoutSubtreeIfNeeded()
        coordinator.layoutDidChange()
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - Text helpers

    @Test("LF, CRLF and CR are resolved and detected without losing bytes")
    func lineEndings() {
        #expect(DocumentEditorText.resolveLineEnding(named: "LF", text: "") == "\n")
        #expect(DocumentEditorText.resolveLineEnding(named: "CRLF", text: "") == "\r\n")
        #expect(DocumentEditorText.resolveLineEnding(named: "CR", text: "") == "\r")
        #expect(DocumentEditorText.resolveLineEnding(named: "", text: "a\r\nb") == "\r\n")
        #expect(DocumentEditorText.resolveLineEnding(named: "unknown", text: "a\rb") == "\r")
        #expect(DocumentEditorText.resolveLineEnding(named: "", text: "a\nb") == "\n")
        #expect(DocumentEditorText.resolveLineEnding(named: "", text: "plain") == "\n")

        #expect(DocumentEditorText.lineStarts(in: "") == [0])
        #expect(DocumentEditorText.lineStarts(in: "a\r\nb\rc\nd") == [0, 3, 5, 7])
        #expect(DocumentEditorText.lineStarts(in: "a\n") == [0, 2])
        #expect(DocumentEditorText.lineStarts(in: "a\r\n") == [0, 3])
    }

    @Test("Unicode cursor positions round-trip through UTF-16 ranges and columns")
    func unicodeCursorMapping() {
        let text = "a😀b\r\ncafé\rlast"
        let starts = DocumentEditorText.lineStarts(in: text)
        #expect(starts == [0, 6, 11])

        let afterEmoji = DocumentEditorText.utf16Location(line: 1, column: 3, in: text)
        #expect(afterEmoji == 3)
        let position = DocumentEditorText.lineColumn(
            forUTF16Location: afterEmoji,
            in: text
        )
        #expect(position.line == 1)
        #expect(position.column == 3)

        let thirdLine = DocumentEditorText.utf16Location(line: 3, column: 3, in: text)
        #expect(thirdLine == 13)
        let thirdPosition = DocumentEditorText.lineColumn(
            forUTF16Location: thirdLine,
            in: text
        )
        #expect(thirdPosition.line == 3)
        #expect(thirdPosition.column == 3)

        #expect(DocumentEditorText.lineNumber(forUTF16Location: 0, lineStarts: starts) == 1)
        #expect(DocumentEditorText.lineNumber(forUTF16Location: starts[1], lineStarts: starts) == 2)
        #expect(DocumentEditorText.lineNumber(forUTF16Location: starts[2], lineStarts: starts) == 3)

        let clamped = DocumentEditorText.clampedSelection(
            NSRange(location: 99, length: 10),
            in: text
        )
        #expect(clamped == NSRange(location: (text as NSString).length, length: 0))
    }

    // MARK: - Editing and undo

    @Test("Editing marks only its own session and keeps independent undo and redo")
    func independentUndoRedo() {
        let sessionA = DocumentEditorSession()
        let sessionB = DocumentEditorSession()
        let originalA = "café\r\nsecond\r\n"

        #expect(
            sessionA.loadIfNeeded(
                documentId: "a",
                text: originalA,
                lineEnding: "CRLF",
                initialLine: 1,
                initialColumn: 1,
                initialScrollOffset: 0,
                isEditable: true,
                zoomPercent: 100
            )
        )
        #expect(
            sessionB.loadIfNeeded(
                documentId: "b",
                text: "beta\nsecond",
                lineEnding: "LF",
                initialLine: 1,
                initialColumn: 1,
                initialScrollOffset: 0,
                isEditable: true,
                zoomPercent: 100
            )
        )

        let tvA = sessionA.textView
        tvA.setSelectedRange(NSRange(location: 0, length: 4))
        tvA.insertText("thé 😀", replacementRange: tvA.selectedRange())

        #expect(tvA.string == "thé 😀\r\nsecond\r\n")
        #expect(sessionB.textView.string == "beta\nsecond")
        #expect(sessionA.undoManager.canUndo)
        #expect(!sessionB.undoManager.canUndo)
        #expect(sessionA.textView.undoManager === sessionA.undoManager)

        // The document model echo of the current text must not clear undo.
        let echoed = sessionA.loadIfNeeded(
            documentId: "a",
            text: tvA.string,
            lineEnding: "CRLF",
            initialLine: 1,
            initialColumn: 1,
            initialScrollOffset: 0,
            isEditable: true,
            zoomPercent: 100
        )
        #expect(!echoed)
        #expect(sessionA.undoManager.canUndo)

        tvA.undo(nil)
        #expect(tvA.string == originalA)
        #expect(sessionB.textView.string == "beta\nsecond")

        tvA.redo(nil)
        #expect(tvA.string == "thé 😀\r\nsecond\r\n")
        #expect(!sessionB.undoManager.canUndo)
    }

    @Test("Return inserts the document's line ending and preserves existing line endings")
    func returnUsesDocumentEnding() {
        let endings: [(String, String)] = [
            ("LF", "\n"),
            ("CRLF", "\r\n"),
            ("CR", "\r"),
        ]
        for (name, ending) in endings {
            let session = DocumentEditorSession()
            let original = "a\(ending)b\(ending)"
            #expect(
                session.loadIfNeeded(
                    documentId: "doc-\(name)",
                    text: original,
                    lineEnding: name,
                    initialLine: 1,
                    initialColumn: 1,
                    initialScrollOffset: 0,
                    isEditable: true,
                    zoomPercent: 100
                )
            )
            let textView = session.textView
            #expect(textView.string == original)
            textView.setSelectedRange(NSRange(location: 1, length: 0))
            textView.insertNewline(nil)
            let expected = "a\(ending)\(ending)b\(ending)"
            #expect(textView.string == expected)
            #expect(textView.lineEnding == ending)

            textView.undo(nil)
            #expect(textView.string == original)
            textView.redo(nil)
            #expect(textView.string == expected)
        }

        let detected = DocumentEditorSession()
        #expect(
            detected.loadIfNeeded(
                documentId: "detect",
                text: "x\r\ny",
                lineEnding: "",
                initialLine: 1,
                initialColumn: 1,
                initialScrollOffset: 0,
                isEditable: true,
                zoomPercent: 100
            )
        )
        #expect(detected.textView.lineEnding == "\r\n")
    }

    // MARK: - Coordinator, state restoration and remount

    @Test("Selection and scroll restore per tab across switches and remounts")
    func selectionAndScrollRestore() throws {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 160)
        let sessionA = DocumentEditorSession()
        let textA = (1...120).map { "line \($0)" }.joined(separator: "\n")

        apply(coordinator, session: sessionA, documentId: "a", text: textA)
        settle(scrollView, coordinator)

        let tvA = sessionA.textView
        let selectionA = NSRange(location: 24, length: 6)
        tvA.setSelectedRange(selectionA)
        coordinator.textViewDidChangeSelection(
            Notification(
                name: NSTextView.didChangeSelectionNotification,
                object: tvA
            )
        )
        #expect(sessionA.savedSelection == selectionA)

        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 180))
        scrollView.reflectScrolledClipView(clip)
        coordinator.clipViewBoundsDidChange()
        #expect(abs(sessionA.savedScrollOffset.y - 180) < 1)

        let sessionB = DocumentEditorSession()
        apply(coordinator, session: sessionB, documentId: "b", text: "beta\ntwo")
        settle(scrollView, coordinator)
        #expect(coordinator.session === sessionB)
        #expect(scrollView.documentView === sessionB.textView)
        sessionB.textView.setSelectedRange(NSRange(location: 2, length: 2))
        coordinator.textViewDidChangeSelection(
            Notification(
                name: NSTextView.didChangeSelectionNotification,
                object: sessionB.textView
            )
        )

        apply(coordinator, session: sessionA, documentId: "a", text: textA)
        settle(scrollView, coordinator)
        #expect(coordinator.session === sessionA)
        #expect(scrollView.documentView === tvA)
        #expect(tvA.selectedRange() == selectionA)
        #expect(abs(scrollView.contentView.bounds.origin.y - 180) < 1)

        coordinator.dismantle(scrollView: scrollView)

        let remounted = DocumentEditorCoordinator()
        let scrollView2 = remounted.makeScrollView()
        scrollView2.frame = NSRect(x: 0, y: 0, width: 360, height: 160)
        apply(remounted, session: sessionA, documentId: "a", text: textA)
        settle(scrollView2, remounted)
        #expect(scrollView2.documentView === tvA)
        #expect(tvA.selectedRange() == selectionA)
        #expect(abs(scrollView2.contentView.bounds.origin.y - 180) < 1)
    }

    @Test("Undo history survives remount within its session")
    func undoSurvivesRemount() {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        let session = DocumentEditorSession()
        apply(coordinator, session: session, documentId: "doc", text: "alpha\nbeta")

        let textView = session.textView
        textView.setSelectedRange(NSRange(location: 0, length: 5))
        textView.insertText("gamma", replacementRange: textView.selectedRange())
        #expect(textView.string == "gamma\nbeta")
        #expect(session.undoManager.canUndo)
        coordinator.dismantle(scrollView: scrollView)

        let remounted = DocumentEditorCoordinator()
        let scrollView2 = remounted.makeScrollView()
        scrollView2.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        var emitted: [String] = []
        remounted.onTextChange = { _, text in emitted.append(text) }
        apply(remounted, session: session, documentId: "doc", text: textView.string)

        textView.undo(nil)
        #expect(textView.string == "alpha\nbeta")
        #expect(emitted.last == "alpha\nbeta")
    }

    // MARK: - IME

    @Test("IME marked text is not pushed to the model or replaced by external updates")
    func markedTextIsolation() {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        let session = DocumentEditorSession()
        var emitted: [String] = []
        coordinator.onTextChange = { _, text in emitted.append(text) }
        apply(coordinator, session: session, documentId: "doc", text: "hello")

        let textView = session.textView
        textView.setMarkedText(
            "にほん",
            selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(textView.hasMarkedText())

        // A change notification during composition must not be emitted.
        coordinator.textDidChange(
            Notification(name: NSText.didChangeNotification, object: textView)
        )
        #expect(emitted.isEmpty)

        // External document updates must not disturb the marked text.
        apply(coordinator, session: session, documentId: "doc", text: "external")
        #expect(textView.hasMarkedText())
        #expect(textView.string != "external")

        textView.unmarkText()
        #expect(!textView.hasMarkedText())
        let committed = textView.string
        coordinator.textDidChange(
            Notification(name: NSText.didChangeNotification, object: textView)
        )
        #expect(emitted.last == committed)
    }

    // MARK: - Document view swap and first-open gutter (#862)

    @Test("Document view swaps are deferred to the next main-loop turn and stale sessions are dropped (#862)")
    func deferredDocumentViewSwap() {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        let sessionA = DocumentEditorSession()
        let sessionB = DocumentEditorSession()
        func update(_ session: DocumentEditorSession, id: String) {
            coordinator.update(
                session: session,
                documentId: id,
                text: "let value = 1",
                isEditable: true,
                lineEnding: "LF",
                cursorLine: 1,
                cursorColumn: 1,
                scrollOffset: 0,
                zoomPercent: 100,
                isFocused: false
            )
        }
        update(sessionA, id: "a")
        #expect(scrollView.documentView !== sessionA.textView)
        update(sessionB, id: "b")
        #expect(scrollView.documentView !== sessionB.textView)
        pumpMainRunLoop()
        #expect(scrollView.documentView === sessionB.textView)
        #expect(scrollView.documentView !== sessionA.textView)
        #expect(coordinator.session === sessionB)

        // Updating with the session already shown does not swap or detach it.
        let delegate = sessionB.textView.delegate
        update(sessionB, id: "b")
        pumpMainRunLoop()
        #expect(scrollView.documentView === sessionB.textView)
        #expect(sessionB.textView.delegate === delegate)
    }

    @Test("Gutter is upright and attached on first open after the deferred swap (#862)")
    func gutterUprightOnFirstOpen() throws {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        let session = DocumentEditorSession()
        let text = (1...80).map { "line \($0)" }.joined(separator: "\n")
        apply(coordinator, session: session, documentId: "doc", text: text)
        scrollView.tile()
        scrollView.layoutSubtreeIfNeeded()

        let ruler = try #require(coordinator.rulerView)
        #expect(scrollView.documentView === session.textView)
        #expect(ruler.clientView === session.textView)
        #expect(ruler.isFlipped)
        #expect(ruler.bounds.height > 0)
        let origin = ruler.convert(NSPoint.zero, from: session.textView)
        #expect(abs(origin.y) < 0.5)
        #expect(ruler.lineStarts.count == 80)
    }

    // MARK: - Appearance, zoom, focus

    @Test("Zoom scales the monospaced font and gutter without resetting text or selection")
    func zoomAndLineNumbers() throws {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        let session = DocumentEditorSession()
        let text = "one\ntwo\nthree"
        apply(coordinator, session: session, documentId: "doc", text: text)
        settle(scrollView, coordinator)

        let textView = session.textView
        #expect(textView.focusRingType == .none)
        #expect(scrollView.focusRingType == .none)
        #expect(scrollView.hasVerticalRuler)
        #expect(scrollView.rulersVisible)
        let ruler = try #require(coordinator.rulerView)
        #expect(ruler.focusRingType == NSFocusRingType.none)
        #expect(ruler.lineStarts.count == 3)

        let baseFont = MinkTypography.nsFont(for: .source, scale: 1)
        let baseGutter = MinkTypography.nsFont(for: .gutter, scale: 1)
        #expect(textView.font?.pointSize == baseFont.pointSize)
        #expect(ruler.font.pointSize == baseGutter.pointSize)
        let storageFont = try #require(
            textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        )
        #expect(storageFont.pointSize == baseFont.pointSize)

        let selection = NSRange(location: 4, length: 3)
        textView.setSelectedRange(selection)
        coordinator.textViewDidChangeSelection(
            Notification(
                name: NSTextView.didChangeSelectionNotification,
                object: textView
            )
        )
        let initialThickness = ruler.ruleThickness

        apply(
            coordinator,
            session: session,
            documentId: "doc",
            text: text,
            zoomPercent: 150
        )
        settle(scrollView, coordinator)

        let zoomFont = MinkTypography.nsFont(for: .source, scale: 1.5)
        let zoomGutter = MinkTypography.nsFont(for: .gutter, scale: 1.5)
        #expect(textView.font?.pointSize == zoomFont.pointSize)
        #expect(ruler.font.pointSize == zoomGutter.pointSize)
        #expect(textView.string == text)
        #expect(textView.selectedRange() == selection)
        #expect(ruler.ruleThickness > initialThickness)
    }

    @Test("Editor takes first responder when focused and resigns when blurred")
    func focusAndNoBlueRing() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        window.contentView = scrollView
        scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        let session = DocumentEditorSession()
        apply(
            coordinator,
            session: session,
            documentId: "doc",
            text: "focus me",
            isFocused: true
        )
        coordinator.windowDidChange()
        #expect(window.firstResponder === session.textView)
        #expect(session.textView.focusRingType == .none)

        apply(
            coordinator,
            session: session,
            documentId: "doc",
            text: "focus me",
            isFocused: false
        )
        #expect(window.firstResponder !== session.textView)

        var focusCalls = 0
        coordinator.onFocus = { focusCalls += 1 }
        _ = window.makeFirstResponder(session.textView)
        #expect(focusCalls == 1)
    }

    @Test("NativeDocumentEditor exposes the view model, document and session initializer")
    func editorInitializerContract() {
        let viewModel = WorkbenchViewModel()
        let document = SampleHarborWorkspace.orderServiceDocument
        let session = DocumentEditorSession()
        let editor = NativeDocumentEditor(
            viewModel: viewModel,
            document: document,
            session: session
        )
        _ = editor
    }

    @Test("Sessions and coordinators release without retain cycles")
    func releasesWithoutRetainCycles() async throws {
        weak var weakSession: DocumentEditorSession?
        weak var weakCoordinator: DocumentEditorCoordinator?
        weak var weakTextView: NativeDocumentTextView?
        weak var weakScrollView: NativeEditorScrollView?
        autoreleasepool {
            var coordinator: DocumentEditorCoordinator? = DocumentEditorCoordinator()
            let scrollView = coordinator!.makeScrollView()
            scrollView.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
            var session: DocumentEditorSession? = DocumentEditorSession()
            apply(coordinator!, session: session!, documentId: "doc", text: "text")
            weakSession = session
            weakTextView = session?.textView
            weakCoordinator = coordinator
            weakScrollView = scrollView
            coordinator?.dismantle(scrollView: scrollView)
            coordinator = nil
            session = nil
        }
        // AppKit releases deferred text-layout work on the next run-loop turn.
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(20))
            if autoreleasepool(invoking: { weakTextView == nil }) { break }
        }
        #expect(weakSession == nil)
        #expect(weakCoordinator == nil)
        #expect(weakTextView == nil)
        #expect(weakScrollView == nil)
    }

    // MARK: - Horizontal scroll and ruler contentInsets

    @Test("Wide document opens at the left edge with vertical ruler visible")
    func wideDocumentOpensAtLeftEdgeWithRuler() throws {
        let wideLine = "just server migration <name> " + String(repeating: "abcdef0123456789 ", count: 14)
        let text80 = (1...80).map { "line \($0): \(wideLine)" }.joined(separator: "\n")

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.scrollerStyle = .legacy
        let sessionA = DocumentEditorSession()

        // Start from zero frame matching SwiftUI's NSViewRepresentable lifecycle.
        apply(coordinator, session: sessionA, documentId: "wide-a", text: text80)
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        settle(scrollView, coordinator)

        let clip = scrollView.contentView
        let ruler = try #require(coordinator.rulerView)
        #expect(clip.contentInsets.left >= 48)
        #expect(abs(clip.bounds.origin.x + clip.contentInsets.left) < 0.5)
        #expect(abs(scrollView.horizontalScroller?.doubleValue ?? -1) < 0.001)
        #expect(sessionA.savedScrollOffset.x == 0)
        let col1X = sessionA.textView.convert(
            NSPoint(x: sessionA.textView.textContainerOrigin.x, y: 0),
            to: scrollView
        ).x
        #expect(col1X >= ruler.ruleThickness + sessionA.textView.textContainerInset.width - 0.5)

        // Vertical scrolling keeps horizontal scroll flush left.
        clip.scroll(
            to: NSPoint(
                x: -clip.contentInsets.left,
                y: 120 - clip.contentInsets.top
            )
        )
        scrollView.reflectScrolledClipView(clip)
        coordinator.clipViewBoundsDidChange()
        #expect(abs(clip.bounds.origin.x + clip.contentInsets.left) < 0.5)
        #expect(abs(scrollView.horizontalScroller?.doubleValue ?? -1) < 0.001)
        #expect(sessionA.savedScrollOffset.x == 0)

        // Tab switch away and back preserves the left-edge origin.
        let sessionB = DocumentEditorSession()
        apply(coordinator, session: sessionB, documentId: "short-b", text: "beta\ntwo")
        settle(scrollView, coordinator)
        apply(coordinator, session: sessionA, documentId: "wide-a", text: text80)
        settle(scrollView, coordinator)
        #expect(abs(clip.bounds.origin.x + clip.contentInsets.left) < 0.5)
        #expect(abs(scrollView.horizontalScroller?.doubleValue ?? -1) < 0.001)
        #expect(sessionA.savedScrollOffset.x == 0)

        // Remounting into a new coordinator/scrollView stays flush left.
        coordinator.dismantle(scrollView: scrollView)
        let remounted = DocumentEditorCoordinator()
        let scrollView2 = remounted.makeScrollView()
        defer { remounted.dismantle(scrollView: scrollView2) }
        scrollView2.scrollerStyle = .legacy
        apply(remounted, session: sessionA, documentId: "wide-a", text: text80)
        scrollView2.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        settle(scrollView2, remounted)

        let clip2 = scrollView2.contentView
        let ruler2 = try #require(remounted.rulerView)
        let initialThickness = ruler2.ruleThickness
        #expect(abs(clip2.bounds.origin.x + clip2.contentInsets.left) < 0.5)
        #expect(abs(scrollView2.horizontalScroller?.doubleValue ?? -1) < 0.001)
        #expect(sessionA.savedScrollOffset.x == 0)

        // Growing to 1,200 lines widens ruleThickness and triggers tile() directly.
        let text1200 = (1...1200).map { "line \($0): \(wideLine)" }.joined(separator: "\n")
        apply(remounted, session: sessionA, documentId: "wide-a", text: text1200)
        #expect(ruler2.ruleThickness > initialThickness)
        #expect(abs(clip2.bounds.origin.x + clip2.contentInsets.left) < 0.5)
        #expect(abs(scrollView2.horizontalScroller?.doubleValue ?? -1) < 0.001)

        // Direct ruleThickness change outside update()/layout() keeps left edge via tile().
        ruler2.ruleThickness = ruler2.ruleThickness + 16
        #expect(abs(clip2.bounds.origin.x + clip2.contentInsets.left) < 0.5)
        #expect(abs(scrollView2.horizontalScroller?.doubleValue ?? -1) < 0.001)
    }

    @Test("Horizontal scroll restores logical offset across tab switch and remount")
    func horizontalScrollRestoresLogicalOffsetAcrossTabSwitchAndRemount() throws {
        let wideLine = String(repeating: "segment_0123456789 ", count: 16)
        let textA = (1...80).map { "line \($0): \(wideLine)" }.joined(separator: "\n")

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.scrollerStyle = .legacy
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        let sessionA = DocumentEditorSession()

        apply(coordinator, session: sessionA, documentId: "wide-a", text: textA)
        settle(scrollView, coordinator)

        let clip = scrollView.contentView
        #expect(clip.contentInsets.left >= 48)
        clip.scroll(
            to: NSPoint(
                x: 120 - clip.contentInsets.left,
                y: 40 - clip.contentInsets.top
            )
        )
        scrollView.reflectScrolledClipView(clip)
        coordinator.clipViewBoundsDidChange()
        #expect(abs(sessionA.savedScrollOffset.x - 120) < 1)
        #expect((scrollView.horizontalScroller?.doubleValue ?? 0) > 0)

        let sessionB = DocumentEditorSession()
        apply(coordinator, session: sessionB, documentId: "short-b", text: "beta\ntwo")
        settle(scrollView, coordinator)

        apply(coordinator, session: sessionA, documentId: "wide-a", text: textA)
        settle(scrollView, coordinator)
        #expect(abs((clip.bounds.origin.x + clip.contentInsets.left) - 120) < 1)
        #expect((scrollView.horizontalScroller?.doubleValue ?? 0) > 0)

        coordinator.dismantle(scrollView: scrollView)

        let remounted = DocumentEditorCoordinator()
        let scrollView2 = remounted.makeScrollView()
        defer { remounted.dismantle(scrollView: scrollView2) }
        scrollView2.scrollerStyle = .legacy
        scrollView2.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        apply(remounted, session: sessionA, documentId: "wide-a", text: textA)
        settle(scrollView2, remounted)

        let clip2 = scrollView2.contentView
        #expect(abs((clip2.bounds.origin.x + clip2.contentInsets.left) - 120) < 1)
        #expect((scrollView2.horizontalScroller?.doubleValue ?? 0) > 0)

        // Scrolling back to logical x = 0 returns the horizontal scroller to 0.
        clip2.scroll(to: NSPoint(x: -clip2.contentInsets.left, y: clip2.bounds.origin.y))
        scrollView2.reflectScrolledClipView(clip2)
        remounted.clipViewBoundsDidChange()
        #expect(abs(scrollView2.horizontalScroller?.doubleValue ?? -1) < 0.001)
        #expect(sessionA.savedScrollOffset.x == 0)
    }
}
