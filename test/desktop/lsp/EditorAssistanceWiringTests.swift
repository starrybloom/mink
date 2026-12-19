import AppKit
import Foundation
@testable import MinkFeatures
import Testing

@Suite("Editor assistance wiring (#67–#69, #71)")
@MainActor
struct EditorAssistanceWiringTests {
    private func makeModel(
        text: String,
        service: any LspService,
        documentId: String = "Order.cs"
    ) throws -> WorkbenchViewModel {
        let model = WorkbenchViewModel(lspService: service)
        var document = WorkbenchDocument(
            id: documentId,
            fileName: "Order.cs",
            breadcrumbs: [
                BreadcrumbSegment(id: "file", icon: .fileCode, title: "Order.cs", isCurrent: true),
            ],
            lineEnding: "LF",
            language: "C#"
        )
        document.editableText = text
        document.baseline = try DocumentFile(data: Data(text.utf8))
        model.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: [documentId: document]
        )
        model.openDocument(documentId)
        return model
    }

    private func makeCoordinator(
        model: WorkbenchViewModel,
        text: String,
        caretUTF16Location: Int,
        documentId: String = "Order.cs"
    ) -> (coordinator: DocumentEditorCoordinator, scrollView: NativeEditorScrollView, session: DocumentEditorSession) {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = model.editorSession(for: documentId)
        let position = DocumentEditorText.lineColumn(
            forUTF16Location: caretUTF16Location,
            in: text
        )
        coordinator.configureCallbacks(for: model)
        coordinator.update(
            session: session,
            documentId: documentId,
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: position.line,
            cursorColumn: position.column,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: true,
            selection: WorkbenchSelection(location: caretUTF16Location, length: 0),
            language: .csharp
        )
        return (coordinator, scrollView, session)
    }

    private func keyEvent(
        characters: String,
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags = []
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

    @Test("Typing a member separator triggers completion anchored to the receiver")
    func typingSeparatorTriggersCompletion() async throws {
        let text = "using System;\n\nclass C\n{\n    void M()\n    {\n        var total = Order\n    }\n}\n"
        let caret = utf16Offset(of: "Order", in: text) + utf16Length("Order")
        let service = ControllableLspService()
        let model = try makeModel(text: text, service: service)
        let (coordinator, scrollView, session) = makeCoordinator(
            model: model,
            text: text,
            caretUTF16Location: caret
        )
        defer { coordinator.dismantle(scrollView: scrollView) }

        await Task.yield()
        #expect(!model.completionController.isPresented)

        session.textView.insertText(".", replacementRange: NSRange(location: caret, length: 0))
        await waitUntil { model.completionController.isPresented }

        #expect(model.completionController.receiver == "Order")
        #expect(model.completionController.items.map(\.label) == MockLspService.orderMembers.map(\.label))
        let request = try #require(await service.completionRequests.first)
        #expect(request.document.text.contains("var total = Order."))
        #expect(request.line == 6)
        #expect(request.character == utf16Length("        var total = Order."))
    }

    @Test("Return accepts once, preserves the receiver, includes imports, and undoes as one edit")
    func returnAcceptsWithSingleUndo() async throws {
        let text = "using System;\n\nclass C\n{\n    void M()\n    {\n        var total = Order.To;\n    }\n}\n"
        let caret = utf16Offset(of: "Order.To", in: text) + utf16Length("Order.To")
        let importEdit = TextEdit(
            range: LspRange(line: 0, startCharacter: 0, endCharacter: 0),
            newText: "using System.Linq;\n"
        )
        let item = CompletionItem(
            label: "Total",
            kind: .method,
            detail: "decimal",
            additionalTextEdits: [importEdit]
        )
        let service = ControllableLspService(completionResult: [item])
        let model = try makeModel(text: text, service: service)
        let (coordinator, scrollView, session) = makeCoordinator(
            model: model,
            text: text,
            caretUTF16Location: caret
        )
        defer { coordinator.dismantle(scrollView: scrollView) }

        await waitUntil { model.completionController.isPresented }

        let textView = session.textView
        textView.keyDown(with: try keyEvent(characters: "\r", keyCode: 36))

        let expected = "using System.Linq;\n" + text.replacingOccurrences(
            of: "Order.To;",
            with: "Order.Total;"
        )
        let expectedRange = (expected as NSString).range(of: "Order.Total")
        #expect(textView.string == expected)
        #expect(textView.selectedRange() == NSRange(
            location: expectedRange.location + expectedRange.length,
            length: 0
        ))
        #expect(model.documents["Order.cs"]?.editableText == expected)
        #expect(!model.completionController.isPresented)

        // Both the import and the completion must be a single undoable edit.
        textView.undo(nil)
        #expect(textView.string == text)
        #expect(model.documents["Order.cs"]?.editableText == text)
        #expect(!session.undoManager.canUndo)

        textView.redo(nil)
        #expect(textView.string == expected)
        #expect(model.documents["Order.cs"]?.editableText == expected)
    }

    @Test("Escape dismisses completion without editing")
    func escapeDismissesWithoutEditing() async throws {
        let text = "var total = Order.;\n"
        let caret = utf16Offset(of: "Order.", in: text) + utf16Length("Order.")
        let service = ControllableLspService()
        let model = try makeModel(text: text, service: service)
        let (coordinator, scrollView, session) = makeCoordinator(
            model: model,
            text: text,
            caretUTF16Location: caret
        )
        defer { coordinator.dismantle(scrollView: scrollView) }

        await waitUntil { model.completionController.isPresented }
        let textView = session.textView
        textView.keyDown(with: try keyEvent(characters: "\u{1B}", keyCode: 53))
        #expect(!model.completionController.isPresented)
        #expect(textView.string == text)
        #expect(model.documents["Order.cs"]?.editableText == text)
        #expect(!session.undoManager.canUndo)
    }

    @Test("Arrow keys move the completion selection and Return accepts the highlighted member")
    func arrowSelectionThenAccept() async throws {
        let text = "var total = Order.;\n"
        let caret = utf16Offset(of: "Order.", in: text) + utf16Length("Order.")
        let service = ControllableLspService()
        let model = try makeModel(text: text, service: service)
        let (coordinator, scrollView, session) = makeCoordinator(
            model: model,
            text: text,
            caretUTF16Location: caret
        )
        defer { coordinator.dismantle(scrollView: scrollView) }

        await waitUntil { model.completionController.isPresented }
        let textView = session.textView
        textView.keyDown(with: try keyEvent(characters: "", keyCode: 125))
        #expect(model.completionController.selectedItem?.label == "Subtotal")
        textView.keyDown(with: try keyEvent(characters: "\r", keyCode: 36))
        #expect(textView.string == "var total = Order.Subtotal;\n")
        let expectedRange = (textView.string as NSString).range(of: "Order.Subtotal")
        #expect(textView.selectedRange() == NSRange(
            location: expectedRange.location + expectedRange.length,
            length: 0
        ))
    }

    @Test("Command-I requests Quick Info at the caret and Escape clears it")
    func keyboardQuickInfoAndEscape() async throws {
        let text = "var total = Order.Total(discount);\n"
        let total = utf16Range(of: "Total", in: text)
        let caret = total.end
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let model = try makeModel(text: text, service: service)
        let (coordinator, scrollView, session) = makeCoordinator(
            model: model,
            text: text,
            caretUTF16Location: caret
        )
        defer { coordinator.dismantle(scrollView: scrollView) }

        let textView = session.textView
        textView.keyDown(with: try keyEvent(
            characters: "i",
            keyCode: 34,
            flags: [.command]
        ))
        await waitUntil { model.quickInfoController.isPresented }

        #expect(model.quickInfoController.info == MockLspService.methodQuickInfo)
        #expect(model.quickInfoController.anchor == SymbolAnchor(symbol: "Total", range: total))
        let request = try #require(await service.hoverRequests.first)
        #expect(request.character == total.location)

        textView.keyDown(with: try keyEvent(characters: "\u{1B}", keyCode: 53))
        #expect(!model.quickInfoController.isPresented)
    }

    @Test("Caret movement to an unrelated position clears presented Quick Info")
    func caretMoveClearsQuickInfo() async throws {
        let text = "var total = Order.Total(discount);\n"
        let total = utf16Range(of: "Total", in: text)
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let model = try makeModel(text: text, service: service)
        let (coordinator, scrollView, session) = makeCoordinator(
            model: model,
            text: text,
            caretUTF16Location: total.end
        )
        defer { coordinator.dismantle(scrollView: scrollView) }

        let textView = session.textView
        textView.keyDown(with: try keyEvent(characters: "i", keyCode: 34, flags: [.command]))
        await waitUntil { model.quickInfoController.isPresented }

        textView.setSelectedRange(NSRange(location: 0, length: 0))
        coordinator.textViewDidChangeSelection(
            Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
        )
        #expect(!model.quickInfoController.isPresented)
    }

    @Test("Pointer hover over a symbol in the native editor presents Quick Info")
    func pointerHoverPresentsQuickInfo() async throws {
        let text = "var total = Order.Total(discount);\n"
        let total = utf16Range(of: "Total", in: text)
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let model = try makeModel(text: text, service: service)
        let (coordinator, scrollView, session) = makeCoordinator(
            model: model,
            text: text,
            caretUTF16Location: 0
        )
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.tile()
        scrollView.layoutSubtreeIfNeeded()
        coordinator.layoutDidChange()

        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager)
        let container = try #require(textView.textContainer)
        layoutManager.ensureLayout(for: container)
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: total.location)
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: container
        )
        let origin = textView.textContainerOrigin
        let hoverPoint = CGPoint(
            x: origin.x + glyphRect.midX,
            y: origin.y + glyphRect.midY
        )

        textView.onAssistanceHoverPoint?(hoverPoint)
        // The native editor uses a real debounce. Task yields can finish before it fires.
        let deadline = ContinuousClock.now + .seconds(2)
        while !model.quickInfoController.isPresented && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.quickInfoController.info == MockLspService.methodQuickInfo)
        #expect(model.quickInfoController.anchor == SymbolAnchor(symbol: "Total", range: total))
        #expect(model.quickInfoController.anchorRect.width > 0)
        #expect(model.quickInfoController.anchorRect.height > 0)

        textView.onAssistanceHoverPoint?(nil)
        #expect(!model.quickInfoController.isPresented)
    }

    @Test("Workbench code editor triggers completion at the caret and anchors the menu")
    func workbenchCodeEditorTriggersAtCaret() async throws {
        let text = "var total = Order."
        let document = WorkbenchDocument(
            id: "Order.cs",
            fileName: "Order.cs",
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken(text, .plain)]),
            ],
            cursorLine: 1,
            cursorColumn: text.count + 1,
            language: "C#"
        )
        let service = ControllableLspService()
        let completion = CompletionController(service: service, debounce: .zero)
        let quickInfo = QuickInfoController(service: service, hoverDebounce: .zero)
        let view = WorkbenchCodeEditorView(
            document: document,
            showsCaret: true,
            completionController: completion,
            quickInfoController: quickInfo
        )
        let helper = AccessibilityAuditHelper(
            rootView: view,
            size: CGSize(width: 600, height: 400)
        )
        defer {
            helper.window.orderOut(nil)
            helper.window.close()
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        await waitUntil { completion.isPresented }
        #expect(completion.receiver == "Order")
        #expect(completion.items.map(\.label) == MockLspService.orderMembers.map(\.label))
        let metrics = WorkbenchCodeEditorView.metrics()
        let expectedX = metrics.codeLeading
            + CGFloat(text.count) * metrics.characterAdvance
        #expect(abs(completion.anchorRect.minX - expectedX) < 0.001)

        let elements = helper.snapshotElements()
        #expect(elements.contains { $0.identifier == "editor.completion.popover" })
        #expect(elements.contains { $0.identifier == "editor.completion.row.0" })
    }
}
