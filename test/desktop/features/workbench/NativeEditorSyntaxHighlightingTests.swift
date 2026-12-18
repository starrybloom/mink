import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import Testing

@Suite("Native editor syntax highlighting (#48)")
@MainActor
struct NativeEditorSyntaxHighlightingTests {
    private func apply(
        _ coordinator: DocumentEditorCoordinator,
        session: DocumentEditorSession,
        documentId: String = "doc",
        text: String,
        language: DocumentLanguage = .csharp,
        cursorLine: Int = 1,
        cursorColumn: Int = 1
    ) {
        coordinator.update(
            session: session,
            documentId: documentId,
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: cursorLine,
            cursorColumn: cursorColumn,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            language: language
        )
    }

    private func color(
        at index: Int,
        in textView: NSTextView
    ) throws -> NSColor {
        let storage = try #require(textView.textStorage)
        return try #require(
            storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
        )
    }

    private func resolvedHex(_ color: NSColor, appearance: NSAppearance.Name) -> String {
        color.resolvedHex(for: appearance)
    }

    @Test("Keywords, strings and comments are distinguishable in light and dark appearances")
    func tokenColorsAdaptToAppearance() throws {
        let text = "public string value = \"Mink\"; // greet"
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: text, language: .csharp)

        let textView = session.textView
        #expect(textView.string == text)
        let keywordIndex = 0
        let stringIndex = try #require(text.range(of: "\"Mink\"")?.lowerBound.utf16Offset(in: text))
        let commentIndex = try #require(text.range(of: "// greet")?.lowerBound.utf16Offset(in: text))
        let plainIndex = try #require(text.range(of: "value")?.lowerBound.utf16Offset(in: text))

        let keyword = try color(at: keywordIndex, in: textView)
        let string = try color(at: stringIndex, in: textView)
        let comment = try color(at: commentIndex, in: textView)
        let plain = try color(at: plainIndex, in: textView)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            #expect(resolvedHex(keyword, appearance: appearance) == MinkPalette.keyword.hex(for: appearance))
            #expect(resolvedHex(string, appearance: appearance) == MinkPalette.string.hex(for: appearance))
            #expect(resolvedHex(comment, appearance: appearance) == MinkPalette.comment.hex(for: appearance))
            #expect(resolvedHex(plain, appearance: appearance) == MinkPalette.code.hex(for: appearance))
            let hexes = Set([
                resolvedHex(keyword, appearance: appearance),
                resolvedHex(string, appearance: appearance),
                resolvedHex(comment, appearance: appearance),
                resolvedHex(plain, appearance: appearance),
            ])
            #expect(hexes.count == 4)
        }
    }

    @Test("Editing a multiline comment boundary recolors affected lines only")
    func multilineCommentBoundaryRecolors() throws {
        let lines = [
            "var first = 1;",
            "var second = 2;",
            "var third = 3;",
            "/* existing",
            "var fourth = 4;",
            "*/",
            "var fifth = 5;",
            "var sixth = 6;",
        ]
        let text = lines.joined(separator: "\n")
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        let session = DocumentEditorSession()
        var emissions: [String] = []
        coordinator.onTextChange = { _, newText in emissions.append(newText) }
        apply(coordinator, session: session, text: text, language: .csharp)
        let textView = session.textView

        let secondLineStart = (text as NSString).range(of: "var second").location
        let sixthLineStart = (text as NSString).range(of: "var sixth").location
        #expect(resolvedHex(try color(at: sixthLineStart, in: textView), appearance: .aqua)
            == MinkPalette.keyword.hex(for: .aqua))

        textView.setSelectedRange(NSRange(location: secondLineStart, length: 0))
        textView.insertText("/* ", replacementRange: textView.selectedRange())

        let updated = textView.string
        #expect(emissions == [updated])
        // Caret stays right after the inserted opening delimiter.
        #expect(textView.selectedRange() == NSRange(location: secondLineStart + 3, length: 0))

        let secondAfter = (updated as NSString).range(of: "var second").location
        let thirdAfter = (updated as NSString).range(of: "var third").location
        let fifthAfter = (updated as NSString).range(of: "var fifth").location
        let sixthAfter = (updated as NSString).range(of: "var sixth").location
        let commentHex = MinkPalette.comment.hex(for: .aqua)
        let keywordHex = MinkPalette.keyword.hex(for: .aqua)
        #expect(resolvedHex(try color(at: secondAfter, in: textView), appearance: .aqua) == commentHex)
        #expect(resolvedHex(try color(at: thirdAfter, in: textView), appearance: .aqua) == commentHex)
        // The existing block comment already started before; propagation stops
        // and the later code lines keep their keyword coloring.
        #expect(resolvedHex(try color(at: fifthAfter, in: textView), appearance: .aqua) == keywordHex)
        #expect(resolvedHex(try color(at: sixthAfter, in: textView), appearance: .aqua) == keywordHex)
        #expect(session.syntaxHighlighter.lastChangedLineRange == 1..<4)

        // Closing the comment restores later lines to code colors.
        let fourthAfter = (updated as NSString).range(of: "var fourth").location
        let lineStart = (updated as NSString).lineRange(for: NSRange(location: fourthAfter, length: 0)).location
        textView.setSelectedRange(NSRange(location: lineStart, length: 0))
        textView.insertText("*/ ", replacementRange: textView.selectedRange())
        let closed = textView.string
        let fourthClosed = (closed as NSString).range(of: "var fourth").location
        let fifthClosed = (closed as NSString).range(of: "var fifth").location
        let sixthClosed = (closed as NSString).range(of: "var sixth").location
        #expect(resolvedHex(try color(at: fourthClosed, in: textView), appearance: .aqua) == keywordHex)
        #expect(resolvedHex(try color(at: fifthClosed, in: textView), appearance: .aqua) == keywordHex)
        #expect(resolvedHex(try color(at: sixthClosed, in: textView), appearance: .aqua) == keywordHex)
        #expect(textView.selectedRange() == NSRange(location: lineStart + 3, length: 0))
        #expect(emissions.count == 2)
    }

    @Test("Highlighting clean text does not dirty the document or move the caret")
    func highlightingKeepsCleanDocumentClean() throws {
        let text = "public class Clean {}\n// note"
        let model = WorkbenchViewModel()
        var document = WorkbenchDocument(
            id: "clean",
            fileName: "Clean.cs",
            iconKind: .csharp
        )
        document.baseline = try DocumentFile(data: Data(text.utf8))
        document.editableText = text
        model.presentDocument(document)

        let coordinator = DocumentEditorCoordinator()
        coordinator.configureCallbacks(for: model)
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        var emissions = 0
        let originalOnTextChange = coordinator.onTextChange
        coordinator.onTextChange = { documentId, newText in
            emissions += 1
            originalOnTextChange?(documentId, newText)
        }
        let session = DocumentEditorSession()
        apply(coordinator, session: session, documentId: "clean", text: text, language: .csharp)
        let selection = NSRange(location: 7, length: 5)
        session.textView.setSelectedRange(selection)

        #expect(model.documents["clean"]?.isDirty == false)
        #expect(emissions == 0)
        #expect(session.textView.selectedRange() == selection)
        #expect(session.textView.string == text)
        #expect(resolvedHex(try color(at: 0, in: session.textView), appearance: .aqua)
            == MinkPalette.keyword.hex(for: .aqua))
    }

    @Test("Zoom preserves syntax colors and CRLF edits stay highlighted")
    func zoomAndCRLFKeepColors() throws {
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        let session = DocumentEditorSession()
        let text = "var first = 1;\r\nvar second = 2;"
        coordinator.update(
            session: session,
            documentId: "doc",
            text: text,
            isEditable: true,
            lineEnding: "CRLF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: false,
            language: .csharp
        )
        let textView = session.textView
        let keywordHex = MinkPalette.keyword.hex(for: .aqua)
        #expect(resolvedHex(try color(at: 0, in: textView), appearance: .aqua) == keywordHex)

        coordinator.update(
            session: session,
            documentId: "doc",
            text: text,
            isEditable: true,
            lineEnding: "CRLF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 150,
            isFocused: false,
            language: .csharp
        )
        #expect(resolvedHex(try color(at: 0, in: textView), appearance: .aqua) == keywordHex)

        let secondStart = (text as NSString).range(of: "var second").location
        textView.setSelectedRange(NSRange(location: secondStart, length: 0))
        textView.insertText("/* ", replacementRange: textView.selectedRange())
        let updated = textView.string
        let secondAfter = (updated as NSString).range(of: "var second").location
        #expect(resolvedHex(try color(at: secondAfter, in: textView), appearance: .aqua)
            == MinkPalette.comment.hex(for: .aqua))
        #expect(updated.hasPrefix("var first = 1;\r\n"))
    }

    @Test("Tab-indented and Unicode lines map token colors to UTF-16 ranges")
    func tabsAndUnicodeMapping() throws {
        let text = "\t// comment\n\tvar value = \"é😀\";"
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: text, language: .csharp)
        let textView = session.textView

        // The comment begins after the single tab character (UTF-16 offset 1).
        #expect(resolvedHex(try color(at: 1, in: textView), appearance: .aqua)
            == MinkPalette.comment.hex(for: .aqua))
        let secondLineStart = (text as NSString).range(of: "\tvar value").location
        #expect(resolvedHex(try color(at: secondLineStart + 1, in: textView), appearance: .aqua)
            == MinkPalette.keyword.hex(for: .aqua))
        let stringStart = (text as NSString).range(of: "\"é😀\"").location
        let emojiIndex = (text as NSString).range(of: "😀").location
        #expect(resolvedHex(try color(at: stringStart + 1, in: textView), appearance: .aqua)
            == MinkPalette.string.hex(for: .aqua))
        #expect(resolvedHex(try color(at: emojiIndex, in: textView), appearance: .aqua)
            == MinkPalette.string.hex(for: .aqua))
    }

    @Test("Plain and unsupported languages stay plain and language changes retire old colors")
    func plainLanguageAndLanguageChanges() throws {
        let text = "public string Label = \"Mink\"; // greet"
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        defer { coordinator.dismantle(scrollView: scrollView) }
        let session = DocumentEditorSession()
        apply(coordinator, session: session, text: text, language: .csharp)
        let textView = session.textView
        let keywordHex = MinkPalette.keyword.hex(for: .aqua)
        #expect(resolvedHex(try color(at: 0, in: textView), appearance: .aqua) == keywordHex)

        apply(coordinator, session: session, documentId: "plain", text: text, language: .plainText)
        let codeHex = MinkPalette.code.hex(for: .aqua)
        let storage = try #require(textView.textStorage)
        for index in 0..<storage.length {
            #expect(resolvedHex(try color(at: index, in: textView), appearance: .aqua) == codeHex)
        }

        apply(
            coordinator,
            session: session,
            documentId: "plain",
            text: text,
            language: DocumentLanguage(fileName: "PROGRAM.CS")
        )
        #expect(resolvedHex(try color(at: 0, in: textView), appearance: .aqua) == keywordHex)
    }
}
