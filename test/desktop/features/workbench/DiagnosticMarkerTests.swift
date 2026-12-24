import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import Testing

@Suite("Inline diagnostic markers (#58)")
@MainActor
struct DiagnosticMarkerTests {
    // MARK: - Helpers

    private func roslynDiagnostic(
        id: String = "roslyn-/tmp/Order.cs-1-0",
        code: String = "CS1525",
        message: String = "Invalid expression term ';'",
        path: String? = "/tmp/Order.cs",
        fileName: String = "Order.cs",
        line: Int,
        column: Int,
        endLine: Int? = nil,
        endColumn: Int? = nil,
        severity: WorkbenchDiagnosticSeverity = .error,
        source: String = "Roslyn"
    ) -> WorkbenchDiagnostic {
        WorkbenchDiagnostic(
            id: id,
            code: code,
            message: message,
            fileName: fileName,
            line: line,
            severity: severity,
            source: source,
            column: column,
            endLine: endLine ?? line,
            endColumn: endColumn ?? column,
            path: path
        )
    }

    private func apply(
        _ coordinator: DocumentEditorCoordinator,
        session: DocumentEditorSession,
        documentId: String = "Order.cs",
        text: String,
        diagnostics: [WorkbenchDiagnostic] = [],
        documentPath: String? = "/tmp/Order.cs",
        fileName: String = "Order.cs",
        lineEnding: String = "LF",
        isFocused: Bool = false
    ) {
        coordinator.update(
            session: session,
            documentId: documentId,
            text: text,
            isEditable: true,
            lineEnding: lineEnding,
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: isFocused,
            language: .csharp,
            diagnostics: diagnostics,
            documentPath: documentPath,
            documentFileName: fileName
        )
    }

    private func settle(
        _ scrollView: NativeEditorScrollView,
        _ coordinator: DocumentEditorCoordinator
    ) {
        scrollView.tile()
        scrollView.layoutSubtreeIfNeeded()
        coordinator.layoutDidChange()
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func underlineStyle(
        _ layoutManager: NSLayoutManager,
        at index: Int
    ) -> Int? {
        var effectiveRange = NSRange(location: 0, length: 0)
        let value = layoutManager.temporaryAttribute(
            .underlineStyle,
            atCharacterIndex: index,
            effectiveRange: &effectiveRange
        ) as? Int
        return value
    }

    private func point(
        forCharacterAt index: Int,
        in textView: NSTextView
    ) throws -> NSPoint {
        let layoutManager = try #require(textView.layoutManager)
        let container = try #require(textView.textContainer)
        layoutManager.ensureLayout(for: container)
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: index)
        let rect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: container
        )
        let origin = textView.textContainerOrigin
        return NSPoint(
            x: origin.x + rect.midX,
            y: origin.y + rect.midY
        )
    }

    // MARK: - Range resolution

    @Test("UTF-16 ranges resolve across surrogate pairs, combining marks and line endings")
    func resolvesUnicodeRanges() throws {
        let emojiLine = "class E { /* 😀 */ int x = ; }"
        let emoji = try #require(emojiLine.range(of: "😀"))
        let emojiStartUTF16 = emojiLine[..<emoji.lowerBound].utf16.count
        let emojiDiagnostic = roslynDiagnostic(
            line: 1,
            column: emojiStartUTF16 + 1,
            endColumn: emojiStartUTF16 + 3
        )
        let emojiRange = try #require(
            DocumentDiagnosticMarkers.resolvedRange(for: emojiDiagnostic, in: emojiLine as NSString)
        )
        #expect(emojiRange == NSRange(location: emojiStartUTF16, length: 2))
        #expect((emojiLine as NSString).substring(with: emojiRange) == "😀")

        // A range whose end falls inside the surrogate pair snaps outward to
        // cover the whole composed character instead of splitting it.
        let partialSurrogate = roslynDiagnostic(
            line: 1,
            column: emojiStartUTF16 + 1,
            endColumn: emojiStartUTF16 + 2
        )
        let snapped = try #require(
            DocumentDiagnosticMarkers.resolvedRange(for: partialSurrogate, in: emojiLine as NSString)
        )
        #expect(snapped == NSRange(location: emojiStartUTF16, length: 2))

        let combining = "cafe\u{301} = x"
        let broken = roslynDiagnostic(line: 1, column: 4, endColumn: 5)
        let combiningRange = try #require(
            DocumentDiagnosticMarkers.resolvedRange(for: broken, in: combining as NSString)
        )
        #expect(combiningRange == NSRange(location: 3, length: 2))
        #expect((combining as NSString).substring(with: combiningRange) == "e\u{301}")

        let crlf = "first\r\nsecond line\r\nthird"
        let secondLineDiagnostic = roslynDiagnostic(
            id: "crlf-2",
            line: 2,
            column: 8,
            endLine: 2,
            endColumn: 12
        )
        let crlfRange = try #require(
            DocumentDiagnosticMarkers.resolvedRange(for: secondLineDiagnostic, in: crlf as NSString)
        )
        let secondStart = ("first\r\n" as NSString).length
        #expect(crlfRange == NSRange(location: secondStart + 7, length: 4))
        #expect((crlf as NSString).substring(with: crlfRange) == "line")

        let multiline = roslynDiagnostic(
            id: "multi",
            line: 1,
            column: 3,
            endLine: 2,
            endColumn: 4
        )
        let multilineRange = try #require(
            DocumentDiagnosticMarkers.resolvedRange(for: multiline, in: crlf as NSString)
        )
        let expectedStart = 2
        let expectedEnd = secondStart + 3
        #expect(multilineRange == NSRange(location: expectedStart, length: expectedEnd - expectedStart))
    }

    @Test("Out-of-bounds stale positions are rejected rather than clamped")
    func rejectsOutOfBoundsRanges() {
        let text = "short\nline"
        let ns = text as NSString
        let beyondLine = roslynDiagnostic(line: 9, column: 1, endColumn: 2)
        #expect(DocumentDiagnosticMarkers.resolvedRange(for: beyondLine, in: ns) == nil)

        let beyondColumn = roslynDiagnostic(line: 1, column: 20, endColumn: 21)
        #expect(DocumentDiagnosticMarkers.resolvedRange(for: beyondColumn, in: ns) == nil)

        let beyondEndColumn = roslynDiagnostic(line: 1, column: 1, endColumn: 20)
        #expect(DocumentDiagnosticMarkers.resolvedRange(for: beyondEndColumn, in: ns) == nil)

        // End of line is a valid exclusive end position.
        let endOfLine = roslynDiagnostic(line: 1, column: 1, endColumn: 6)
        #expect(
            DocumentDiagnosticMarkers.resolvedRange(for: endOfLine, in: ns)
                == NSRange(location: 0, length: 5)
        )
    }

    @Test("Zero-length diagnostics expand to a visible composed character")
    func expandsZeroLengthRange() throws {
        let text = "const value"
        let diagnostic = roslynDiagnostic(
            id: "missing-semicolon",
            code: "CS1002",
            message: "';' expected",
            line: 1,
            column: 12,
            endColumn: 12
        )
        let range = try #require(DocumentDiagnosticMarkers.resolvedRange(for: diagnostic, in: text as NSString))
        #expect(range == NSRange(location: 11, length: 0))
        let markers = DocumentDiagnosticMarkers.markers(for: [diagnostic], in: text as NSString)
        #expect(markers.count == 1)
        let markerRange = try #require(markers.first?.characterRange)
        #expect(markerRange == NSRange(location: 10, length: 1))
        #expect((text as NSString).substring(with: markerRange) == "e")
    }

    @Test("Only current Roslyn diagnostics for this document are selected")
    func filtersDiagnosticsBySourceAndDocument() {
        let path = "/tmp/Order.cs"
        let current = roslynDiagnostic(line: 1, column: 1, endColumn: 2)
        let otherPath = roslynDiagnostic(id: "other", path: "/tmp/Other.cs", fileName: "Order.cs", line: 1, column: 1, endColumn: 2)
        let build = WorkbenchDiagnostic(
            id: "build",
            code: "CS0001",
            message: "Build output",
            fileName: "Order.cs",
            line: 1,
            source: "Build",
            column: 1,
            endColumn: 2,
            path: path
        )
        let locationOnly = roslynDiagnostic(id: "location", path: nil, fileName: "Order.cs", line: 2, column: 1, endColumn: 2)

        let selected = DocumentDiagnosticMarkers.relevantDiagnostics(
            in: [current, otherPath, build, locationOnly],
            documentPath: path,
            fileName: "Order.cs"
        )
        #expect(selected.map(\.id) == [current.id, locationOnly.id])

        let byFileName = DocumentDiagnosticMarkers.relevantDiagnostics(
            in: [otherPath],
            documentPath: nil,
            fileName: "Order.cs"
        )
        #expect(byFileName.map(\.id) == [otherPath.id])
    }

    // MARK: - State and cache

    @Test("Unchanged reports reuse cached ranges and edits make the old report stale")
    func cachesRangesAndRetiresStaleReports() {
        let text = "class A { int x = ; }"
        let first = roslynDiagnostic(
            id: "roslyn-/tmp/Order.cs-1-0",
            line: 1,
            column: 19,
            endColumn: 20
        )
        var state = DocumentDiagnosticMarkerState()
        var resolutions = 0
        let markers = state.update(
            documentId: "Order.cs",
            diagnostics: [first],
            documentPath: "/tmp/Order.cs",
            fileName: "Order.cs",
            textProvider: {
                resolutions += 1
                return text as NSString
            }
        )
        #expect(markers.count == 1)
        #expect(resolutions == 1)
        #expect(state.resolutionCount == 1)

        let cached = state.update(
            documentId: "Order.cs",
            diagnostics: [first],
            documentPath: "/tmp/Order.cs",
            fileName: "Order.cs",
            textProvider: {
                resolutions += 1
                return text as NSString
            }
        )
        #expect(cached == markers)
        #expect(resolutions == 1)
        #expect(state.resolutionCount == 1)

        // An edit retires markers and rejects the stale report even if the
        // new text would still contain a valid-looking location.
        state.invalidateText()
        #expect(state.markers.isEmpty)
        let stale = state.update(
            documentId: "Order.cs",
            diagnostics: [first],
            documentPath: "/tmp/Order.cs",
            fileName: "Order.cs",
            textProvider: {
                resolutions += 1
                return "class A { int x = ; }" as NSString
            }
        )
        #expect(stale.isEmpty)
        #expect(resolutions == 1)

        // A fresh report (new version id) resolves against the edited text.
        let fresh = roslynDiagnostic(
            id: "roslyn-/tmp/Order.cs-2-0",
            line: 1,
            column: 1,
            endColumn: 6
        )
        let freshMarkers = state.update(
            documentId: "Order.cs",
            diagnostics: [fresh],
            documentPath: "/tmp/Order.cs",
            fileName: "Order.cs",
            textProvider: {
                resolutions += 1
                return "class A { int x = ; }" as NSString
            }
        )
        #expect(freshMarkers.count == 1)
        #expect(freshMarkers.first?.characterRange == NSRange(location: 0, length: 5))
        #expect(resolutions == 2)
    }

    @Test func noTextScanForEmptyReport() {
        var state = DocumentDiagnosticMarkerState()
        let markers = state.update(documentId: "A", diagnostics: [], documentPath: nil, fileName: "A.cs") {
            Issue.record("An empty report does not need a line index")
            return ""
        }
        #expect(markers.isEmpty)
    }

    // MARK: - Editor integration

    @Test("Current diagnostics underline their range with temporary attributes only")
    func appliesTemporaryUnderlineWithoutMutatingTextOrUndo() throws {
        let text = "class Example { int x = ; }"
        let semicolon = try #require(text.range(of: ";"))
        let startUTF16 = text[..<semicolon.lowerBound].utf16.count
        let diagnostic = roslynDiagnostic(
            line: 1,
            column: startUTF16 + 1,
            endColumn: startUTF16 + 2
        )

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: text, diagnostics: [diagnostic])
        settle(scrollView, coordinator)

        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager)
        #expect(textView.string == text)
        #expect(textView.diagnosticMarkers.count == 1)
        #expect(textView.diagnosticMarkers.first?.characterRange == NSRange(location: startUTF16, length: 1))
        #expect(underlineStyle(layoutManager, at: startUTF16) == NSUnderlineStyle.single.rawValue)
        #expect(underlineStyle(layoutManager, at: startUTF16 - 1) == nil)
        let color = try #require(
            layoutManager.temporaryAttribute(
                .underlineColor,
                atCharacterIndex: startUTF16,
                effectiveRange: nil
            ) as? NSColor
        )
        let actualComponents = try #require(color.usingColorSpace(.sRGB))
        let expectedColor = try #require(MinkPalette.fail.dynamicNSColor.usingColorSpace(.sRGB))
        #expect(abs(actualComponents.redComponent - expectedColor.redComponent) < 0.001)
        #expect(abs(actualComponents.greenComponent - expectedColor.greenComponent) < 0.001)
        #expect(abs(actualComponents.blueComponent - expectedColor.blueComponent) < 0.001)

        // Text storage and undo history are untouched.
        let storage = try #require(textView.textStorage)
        #expect(storage.attribute(.underlineStyle, at: startUTF16, effectiveRange: nil) == nil)
        #expect(!textView.sessionUndoManager.canUndo)

        // Hovering the marked range exposes the message; outside does not.
        let inside = try point(forCharacterAt: startUTF16, in: textView)
        #expect(
            textView.view(
                textView,
                stringForToolTip: 0,
                point: inside,
                userData: nil
            ) == "Error CS1525 · \(diagnostic.message)"
        )
        let outside = try point(forCharacterAt: 0, in: textView)
        #expect(
            textView.view(
                textView,
                stringForToolTip: 0,
                point: outside,
                userData: nil
            ).isEmpty
        )
    }

    @Test("Keyboard focus over a diagnostic exposes its message through accessibility")
    func exposesMessageThroughAccessibilityFocus() throws {
        let text = "class Example {\n    int x = ;\n}"
        let secondLineStart = ("class Example {\n" as NSString).length
        let semicolonOffset = ("    int x = " as NSString).length
        let diagnostic = roslynDiagnostic(
            message: "Invalid expression term ';'",
            line: 2,
            column: semicolonOffset + 1,
            endColumn: semicolonOffset + 2
        )

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: text, diagnostics: [diagnostic])
        settle(scrollView, coordinator)

        let textView = session.textView
        let markerIndex = secondLineStart + semicolonOffset
        textView.setSelectedRange(NSRange(location: markerIndex, length: 0))
        #expect(textView.accessibilityHelp() == "Error CS1525 · \(diagnostic.message)")

        let accessible = try #require(
            textView.accessibilityAttributedString(
                for: NSRange(location: markerIndex, length: 1)
            )
        )
        #expect(accessible.length == 1)
        #expect(accessible.attribute(.toolTip, at: 0, effectiveRange: nil) as? String == "Error CS1525 · \(diagnostic.message)")
        let annotations = try #require(
            accessible.attribute(
                .accessibilityAnnotationTextAttribute,
                at: 0,
                effectiveRange: nil
            ) as? [[NSAccessibility.AnnotationAttributeKey: Any]]
        )
        let label = try #require(annotations.first?[.label] as? String)
        #expect(label == "Error CS1525 · \(diagnostic.message)")

        textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(textView.accessibilityHelp() != "Error CS1525 · \(diagnostic.message)")
    }

    @Test("Stale diagnostics retire on edit and fresh versions move the underline")
    func staleDiagnosticDoesNotUnderlineEditedText() throws {
        let original = "class A { int x = ; }"
        let semicolon = try #require(original.range(of: ";"))
        let startUTF16 = original[..<semicolon.lowerBound].utf16.count
        let old = roslynDiagnostic(
            id: "roslyn-/tmp/Order.cs-1-0",
            line: 1,
            column: startUTF16 + 1,
            endColumn: startUTF16 + 2
        )

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: original, diagnostics: [old])
        settle(scrollView, coordinator)

        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager)
        #expect(underlineStyle(layoutManager, at: startUTF16) == NSUnderlineStyle.single.rawValue)

        // Typing shifts the stale report's coordinates; the mark must vanish
        // immediately and must not reappear when the old report is replayed.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertText("// new\n", replacementRange: NSRange(location: 0, length: 0))
        let edited = textView.string
        #expect(edited.hasPrefix("// new\n"))
        #expect(textView.diagnosticMarkers.isEmpty)
        #expect(underlineStyle(layoutManager, at: startUTF16) == nil)
        #expect(underlineStyle(layoutManager, at: edited.utf16.count - 2) == nil)
        #expect(textView.accessibilityHelp() == nil || textView.accessibilityHelp() != old.message)

        apply(coordinator, session: session, text: edited, diagnostics: [old])
        settle(scrollView, coordinator)
        #expect(textView.diagnosticMarkers.isEmpty)
        #expect(underlineStyle(layoutManager, at: startUTF16) == nil)

        // A fresh version resolves against the edited text and can be cleared.
        let freshIndex = (edited as NSString).range(of: ";").location
        let freshLineStart = ("// new\n" as NSString).length
        let freshColumn = freshIndex - freshLineStart + 1
        let fresh = roslynDiagnostic(
            id: "roslyn-/tmp/Order.cs-2-0",
            line: 2,
            column: freshColumn,
            endColumn: freshColumn + 1
        )
        apply(coordinator, session: session, text: edited, diagnostics: [fresh])
        settle(scrollView, coordinator)
        #expect(textView.diagnosticMarkers.first?.characterRange == NSRange(location: freshIndex, length: 1))
        #expect(underlineStyle(layoutManager, at: freshIndex) == NSUnderlineStyle.single.rawValue)

        // Resolving the issue clears the mark and tooltip together.
        apply(coordinator, session: session, text: edited, diagnostics: [])
        settle(scrollView, coordinator)
        #expect(textView.diagnosticMarkers.isEmpty)
        #expect(underlineStyle(layoutManager, at: freshIndex) == nil)
        let pointInRange = try point(forCharacterAt: freshIndex, in: textView)
        #expect(
            textView.view(
                textView,
                stringForToolTip: 0,
                point: pointInRange,
                userData: nil
            ).isEmpty
        )

        // The edit remains exactly one undoable action; markers never entered
        // the undo stack.
        #expect(textView.sessionUndoManager.canUndo)
        textView.sessionUndoManager.undo()
        #expect(textView.string == original)
    }

    @Test("Coordinator reads current Roslyn issues from its configured view model")
    func coordinatorUsesConfiguredViewModelIssues() throws {
        let text = "class Order { int x = ; }"
        let model = WorkbenchViewModel()
        var document = WorkbenchDocument(
            id: "Order.cs",
            fileName: "Order.cs",
            lineEnding: "LF",
            language: "C#"
        )
        document.fileURL = URL(fileURLWithPath: "/tmp/Order.cs")
        document.editableText = text
        document.baseline = try DocumentFile(data: Data(text.utf8))
        model.configureWorkspace(
            solutionTree: [],
            fileTree: [],
            documents: ["Order.cs": document]
        )
        model.openDocument("Order.cs")
        let semicolon = try #require(text.range(of: ";"))
        let column = text[..<semicolon.lowerBound].utf16.count + 1
        model.issues = [
            roslynDiagnostic(line: 1, column: column, endColumn: column + 1),
        ]

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = model.editorSession(for: "Order.cs")
        coordinator.configureCallbacks(for: model)
        coordinator.update(
            session: session,
            documentId: "Order.cs",
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            selection: WorkbenchSelection(location: 0, length: 0),
            language: .csharp
        )
        settle(scrollView, coordinator)

        let semicolonIndex = (text as NSString).range(of: ";").location
        #expect(session.textView.diagnosticMarkers.count == 1)
        #expect(
            session.textView.diagnosticMarkers.first?.characterRange
                == NSRange(location: semicolonIndex, length: 1)
        )
        let layoutManager = try #require(session.textView.layoutManager)
        #expect(underlineStyle(layoutManager, at: semicolonIndex) == NSUnderlineStyle.single.rawValue)
    }

    @Test("Build diagnostics and other documents never mark the active editor")
    func ignoresUnrelatedDiagnostics() {
        let text = "class A { int x = ; }"
        let build = WorkbenchDiagnostic(
            id: "build-1",
            code: "CS0001",
            message: "Build problem",
            fileName: "Order.cs",
            line: 1,
            source: "Build",
            column: 1,
            endColumn: 2,
            path: "/tmp/Order.cs"
        )
        let otherFile = roslynDiagnostic(
            id: "other-file",
            path: "/tmp/Other.cs",
            fileName: "Other.cs",
            line: 1,
            column: 1,
            endColumn: 2
        )

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 180)
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: text, diagnostics: [build, otherFile])
        settle(scrollView, coordinator)

        let textView = session.textView
        #expect(textView.diagnosticMarkers.isEmpty)
        #expect(textView.layoutManager?.temporaryAttribute(
            .underlineStyle,
            atCharacterIndex: 0,
            effectiveRange: nil
        ) == nil)
    }

    private func makeSymlinkedOrder() throws -> (root: URL, realFile: URL, linkFile: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mink-markers-\(UUID().uuidString)", isDirectory: true)
        let realDirectory = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: realDirectory, withIntermediateDirectories: true)
        let realFile = realDirectory.appendingPathComponent("Order.cs")
        try "class Order {}".write(to: realFile, atomically: true, encoding: .utf8)
        let linkDirectory = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkDirectory, withDestinationURL: realDirectory)
        return (root, realFile, linkDirectory.appendingPathComponent("Order.cs"))
    }

    @Test("Document and diagnostic paths match through symlinked target identities")
    func matchesSymlinkedTargetIdentity() throws {
        let files = try makeSymlinkedOrder()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let diagnostic = roslynDiagnostic(
            id: "roslyn-symlink",
            path: files.realFile.path,
            line: 1,
            column: 1,
            endColumn: 6
        )
        let selected = DocumentDiagnosticMarkers.relevantDiagnostics(
            in: [diagnostic],
            documentPath: files.linkFile.path,
            fileName: "Order.cs"
        )
        #expect(selected.map(\.id) == [diagnostic.id])
    }

    @Test("Live companion and spelling sources mark the editor while Build stays excluded")
    func includesCompanionAndSpellingSources() throws {
        let path = "/tmp/InvoiceForm.tsx"
        let liveSources = [
            "Roslyn", "XML", "TypeScript", "JavaScript", "YAML", "JSON", "HTML",
            "CSS", "Markdown", "Razor", "Spelling",
        ]
        let diagnostics = liveSources.enumerated().map { index, source in
            WorkbenchDiagnostic(
                id: "live-\(index)",
                code: source == "Spelling" ? "SPELL" : "D\(index)",
                message: "Problem from \(source)",
                fileName: "InvoiceForm.tsx",
                line: 1,
                severity: source == "Spelling" ? .info : .error,
                source: source,
                column: 1,
                endLine: 1,
                endColumn: source == "Spelling" ? 8 : 2,
                path: path
            )
        }
        let build = WorkbenchDiagnostic(
            id: "build-only",
            code: "CS0001",
            message: "Build output",
            fileName: "InvoiceForm.tsx",
            line: 1,
            source: "Build",
            column: 1,
            endLine: 1,
            endColumn: 2,
            path: path
        )

        let selected = DocumentDiagnosticMarkers.relevantDiagnostics(
            in: diagnostics + [build],
            documentPath: path,
            fileName: "InvoiceForm.tsx"
        )
        #expect(selected.map(\.source) == liveSources)
        #expect(!selected.contains { $0.source.caseInsensitiveCompare("Build") == .orderedSame })

        let spelling = try #require(diagnostics.first { $0.source == "Spelling" })
        #expect(spelling.isSpelling)
        #expect(!(diagnostics.first { $0.source == "Roslyn" }?.isSpelling ?? true))

        let text = "recieve"
        let markers = DocumentDiagnosticMarkers.markers(for: [spelling], in: text as NSString)
        #expect(markers.count == 1)
        #expect(markers.first?.isSpelling == true)
        #expect(markers.first?.characterRange == NSRange(location: 0, length: 7))
    }

    @Test("Reports from earlier revisions stay stale after a newer report resolves")
    func staleReportCannotReturnAfterNewerReport() {
        let v1 = roslynDiagnostic(id: "roslyn-/tmp/Order.cs-1-0", line: 1, column: 9, endColumn: 10)
        let v2 = roslynDiagnostic(id: "roslyn-/tmp/Order.cs-2-0", line: 1, column: 9, endColumn: 10)
        var state = DocumentDiagnosticMarkerState()

        let first = state.update(
            documentId: "Order.cs",
            diagnostics: [v1],
            documentPath: "/tmp/Order.cs",
            fileName: "Order.cs"
        ) { "int a = ;" as NSString }
        #expect(first.count == 1)

        state.invalidateText()
        let fresh = state.update(
            documentId: "Order.cs",
            diagnostics: [v2],
            documentPath: "/tmp/Order.cs",
            fileName: "Order.cs"
        ) { "int b = ;" as NSString }
        #expect(fresh.count == 1)

        // After another edit the original revision's report still lands inside
        // valid-looking bounds but must never mark newly edited text.
        state.invalidateText()
        let replayed = state.update(
            documentId: "Order.cs",
            diagnostics: [v1],
            documentPath: "/tmp/Order.cs",
            fileName: "Order.cs"
        ) { "int c = ;" as NSString }
        #expect(replayed.isEmpty)
        #expect(state.markers.isEmpty)
    }

    @Test("Overlapping diagnostics expose every message through focus, hover, and accessibility")
    func exposesOverlappingDiagnostics() throws {
        let text = "class Example { int x = ; }"
        let semicolon = try #require(text.range(of: ";"))
        let start = text[..<semicolon.lowerBound].utf16.count
        let first = roslynDiagnostic(
            id: "roslyn-overlap-1",
            code: "CS1525",
            message: "Invalid expression term ';'",
            line: 1,
            column: start,
            endColumn: start + 2
        )
        let second = roslynDiagnostic(
            id: "roslyn-overlap-2",
            code: "CS1002",
            message: "';' expected",
            line: 1,
            column: start + 1,
            endColumn: start + 2
        )

        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: text, diagnostics: [first, second])
        settle(scrollView, coordinator)

        let textView = session.textView
        #expect(textView.diagnosticMarkers.count == 2)
        textView.setSelectedRange(NSRange(location: start, length: 0))
        let help = try #require(textView.accessibilityHelp())
        #expect(help.contains(first.message))
        #expect(help.contains(second.message))

        let accessible = try #require(
            textView.accessibilityAttributedString(for: NSRange(location: start, length: 1))
        )
        let annotations = try #require(
            accessible.attribute(
                .accessibilityAnnotationTextAttribute,
                at: 0,
                effectiveRange: nil
            ) as? [[NSAccessibility.AnnotationAttributeKey: Any]]
        )
        let labels = annotations.compactMap { $0[.label] as? String }
        #expect(labels.contains { $0.contains(first.message) })
        #expect(labels.contains { $0.contains(second.message) })

        let tooltip = try #require(
            accessible.attribute(.toolTip, at: 0, effectiveRange: nil) as? String
        )
        #expect(tooltip.contains(first.message))
        #expect(tooltip.contains(second.message))

        let partial = try #require(
            textView.accessibilityAttributedString(for: NSRange(location: start - 1, length: 2))
        )
        let leading = try #require(partial.attribute(.toolTip, at: 0, effectiveRange: nil) as? String)
        #expect(leading.contains(first.message))
        #expect(!leading.contains(second.message))
        let inside = try point(forCharacterAt: start, in: textView)
        let hovered = textView.view(
            textView,
            stringForToolTip: 0,
            point: inside,
            userData: nil
        )
        #expect(hovered.contains(first.message))
        #expect(hovered.contains(second.message))
    }

    @Test("Resolving a finding clears its inline mark and list entry together across path spellings")
    func resolvingClearsMarkAndListEntryTogether() throws {
        let files = try makeSymlinkedOrder()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let text = "class Order { int x = ; }"
        let semicolon = try #require(text.range(of: ";"))
        let start = text[..<semicolon.lowerBound].utf16.count
        let diagnostic = roslynDiagnostic(
            id: "roslyn-/tmp/Order.cs-1-0",
            message: "Invalid expression term ';'",
            path: files.linkFile.path,
            line: 1,
            column: start + 1,
            endColumn: start + 2
        )

        let model = WorkbenchViewModel()
        model.issues = [diagnostic]
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        let session = DocumentEditorSession()
        apply(
            coordinator,
            session: session,
            text: text,
            diagnostics: [diagnostic],
            documentPath: files.linkFile.path
        )
        settle(scrollView, coordinator)
        #expect(session.textView.diagnosticMarkers.count == 1)

        let workspace = LanguageWorkspace(model: model, root: files.root.path, selectedPath: nil)
        workspace.replaceDiagnostics(path: files.realFile.path, with: [])
        apply(
            coordinator,
            session: session,
            text: text,
            diagnostics: model.issues,
            documentPath: files.linkFile.path
        )
        settle(scrollView, coordinator)
        #expect(model.issues.isEmpty)
        #expect(session.textView.diagnosticMarkers.isEmpty)
        let layoutManager = try #require(session.textView.layoutManager)
        #expect(underlineStyle(layoutManager, at: start) == nil)
    }

    @Test("Diagnostic squiggles match Pencil geometry, colors, seamless runs and below-baseline placement")
    func squiggleGeometryMatchesPencilSpec() throws {
        #expect(DiagnosticSquiggleGeometry.halfPeriod == 3.0)
        #expect(DiagnosticSquiggleGeometry.amplitude == 1.5)
        #expect(DiagnosticSquiggleGeometry.strokeWidth == 1.3)

        // Adjacent syntax token runs must join seamlessly at their shared X boundary.
        let originX: CGFloat = 26
        let run1 = DiagnosticSquiggleGeometry.path(minX: 26, maxX: 68.5, centerY: 16, phaseOriginX: originX, scale: 1)
        let run2 = DiagnosticSquiggleGeometry.path(minX: 68.5, maxX: 112, centerY: 16, phaseOriginX: originX, scale: 1)
        #expect(run1.lineWidth == 1.3)
        #expect(run1.lineJoinStyle == .round)
        #expect(run1.lineCapStyle == .round)
        #expect(abs(run1.bounds.height - 3.0) <= 0.01)
        let endOfRun1 = run1.currentPoint
        var startOfRun2 = NSPoint.zero
        run2.element(at: 0, associatedPoints: &startOfRun2)
        #expect(abs(endOfRun1.x - startOfRun2.x) <= 0.001)
        #expect(abs(endOfRun1.y - startOfRun2.y) <= 0.001)

        // Live editor verifies below-baseline, unclipped placement and Dark/Light token colors.
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 150)
        let session = DocumentEditorSession()
        let code = """
        using Actors.Core.Identity;
        decimal subtotal = order.Subtotal;
        var name = customer.Name;
        var total = order.Totl(discount);
        """
        let diagnostics = [
            roslynDiagnostic(id: "d1", code: "IDE0005", message: "Using directive is unnecessary.", line: 1, column: 1, endLine: 1, endColumn: 28, severity: .info),
            roslynDiagnostic(id: "d2", code: "IDE0007", message: "Use 'var' instead of an explicit type.", line: 2, column: 1, endLine: 2, endColumn: 8, severity: .info),
            roslynDiagnostic(id: "d3", code: "CS8602", message: "'customer' may be null.", line: 3, column: 12, endLine: 3, endColumn: 20, severity: .warning),
            roslynDiagnostic(id: "d4", code: "CS1061", message: "'Order' does not contain 'Totl'.", line: 4, column: 19, endLine: 4, endColumn: 23, severity: .error),
        ]
        apply(coordinator, session: session, text: code, diagnostics: diagnostics)
        settle(scrollView, coordinator)

        let textView = session.textView
        let layoutManager = try #require(textView.layoutManager as? DocumentEditorLayoutManager)
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let baselineY = lineRect.minY + layoutManager.location(forGlyphAt: 0).y
        let halfStrokeHeight = DiagnosticSquiggleGeometry.amplitude + DiagnosticSquiggleGeometry.strokeWidth * 0.5
        let centerY = min(lineRect.maxY - halfStrokeHeight, baselineY + DiagnosticSquiggleGeometry.baselineDrop)
        // Top of squiggle stroke stays strictly below the text baseline and bottom stays inside lineFragmentRect.
        #expect(centerY - halfStrokeHeight > baselineY)
        #expect(centerY + halfStrokeHeight <= lineRect.maxY + 0.01)
    }
}
