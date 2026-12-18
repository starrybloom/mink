import Foundation
@testable import MinkFeatures
import Testing

@Suite("Document line editing")
struct DocumentLineEditingTests {
    // MARK: - Helpers

    private func range(of needle: String, in text: String) -> NSRange {
        (text as NSString).range(of: needle)
    }

    private func length(_ text: String) -> Int {
        (text as NSString).length
    }

    // MARK: - #50 Toggle line comment

    @Test("Comment convention follows the active language")
    func commentConventions() {
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "C#") == "//")
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "csharp") == "//")
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "Swift") == "//")
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "Rust") == "//")
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "YAML") == "#")
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "Plain Text") == nil)
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "XML") == nil)
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "MSBuild") == nil)
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "JSON") == nil)
        #expect(DocumentLineEditing.lineCommentToken(forLanguage: "Markdown") == nil)
    }

    @Test("Toggle comments one line preserving indentation and toggling back")
    func toggleSingleLine() throws {
        let original = "    int x = 1;"
        let caret = NSRange(location: 6, length: 0)

        let commented = try #require(
            DocumentLineEditing.toggleLineComment(
                in: original,
                selection: caret,
                language: "C#"
            )
        )
        #expect(commented.text == "    // int x = 1;")
        // The caret keeps its offset relative to the line content.
        #expect(commented.selection == NSRange(location: 9, length: 0))

        let restored = try #require(
            DocumentLineEditing.toggleLineComment(
                in: commented.text,
                selection: commented.selection,
                language: "C#"
            )
        )
        #expect(restored.text == original)
        #expect(restored.selection == caret)
    }

    @Test("Toggle comments multiline selection preserving relative indentation and CRLF")
    func toggleMultiline() throws {
        let original = "if (x)\r\n    return;\r\nnext"
        let next = range(of: "next", in: original)
        let selection = NSRange(location: 0, length: next.location)

        let commented = try #require(
            DocumentLineEditing.toggleLineComment(
                in: original,
                selection: selection,
                language: "C#"
            )
        )
        #expect(commented.text == "// if (x)\r\n    // return;\r\nnext")
        #expect(commented.selection == NSRange(
            location: 0,
            length: length("// if (x)\r\n    // return;\r\n")
        ))

        let restored = try #require(
            DocumentLineEditing.toggleLineComment(
                in: commented.text,
                selection: commented.selection,
                language: "C#"
            )
        )
        #expect(restored.text == original)
        #expect(restored.selection == selection)
    }

    @Test("Selection ending at the start of another line excludes that line")
    func selectionEndingAtLineStartExcludesLine() throws {
        let original = "alpha\nbeta\ngamma"
        let selection = NSRange(location: 0, length: length("alpha\n"))

        let edit = try #require(
            DocumentLineEditing.toggleLineComment(
                in: original,
                selection: selection,
                language: "C#"
            )
        )
        #expect(edit.text == "// alpha\nbeta\ngamma")

        let restored = try #require(
            DocumentLineEditing.toggleLineComment(
                in: edit.text,
                selection: edit.selection,
                language: "C#"
            )
        )
        #expect(restored.text == original)
    }

    @Test("Partial selections touch exactly the complete lines they cover")
    func partialSelectionTouchesWholeLines() throws {
        let original = "    alpha\n  beta\ngamma"
        let start = range(of: "pha", in: original)
        let end = range(of: "et", in: original)
        let selection = NSRange(
            location: start.location,
            length: NSMaxRange(end) - start.location
        )

        let commented = try #require(
            DocumentLineEditing.toggleLineComment(
                in: original,
                selection: selection,
                language: "C#"
            )
        )
        #expect(commented.text == "    // alpha\n  // beta\ngamma")

        let restored = try #require(
            DocumentLineEditing.toggleLineComment(
                in: commented.text,
                selection: commented.selection,
                language: "C#"
            )
        )
        #expect(restored.text == original)
    }

    @Test("Already commented lines are uncommented without adding a second prefix")
    func uncommentExistingAndMixedSelection() throws {
        let commented = "    // one\n  // two"
        let off = try #require(
            DocumentLineEditing.toggleLineComment(
                in: commented,
                selection: NSRange(location: 0, length: length(commented)),
                language: "C#"
            )
        )
        #expect(off.text == "    one\n  two")

        // Toggling again comments once and restores the commented form.
        let on = try #require(
            DocumentLineEditing.toggleLineComment(
                in: off.text,
                selection: off.selection,
                language: "C#"
            )
        )
        #expect(on.text == commented)

        // A mixed selection never doubles the prefix on already commented lines.
        let mixed = "// a\nb"
        let mixedEdit = try #require(
            DocumentLineEditing.toggleLineComment(
                in: mixed,
                selection: NSRange(location: 0, length: length(mixed)),
                language: "C#"
            )
        )
        #expect(mixedEdit.text == "// a\n// b")
    }

    @Test("Commenting blank lines preserves emptiness and round-trips")
    func blankLineHandling() throws {
        let mixed = "// a\n\n// b"
        let off = try #require(
            DocumentLineEditing.toggleLineComment(
                in: mixed,
                selection: NSRange(location: 0, length: length(mixed)),
                language: "C#"
            )
        )
        #expect(off.text == "a\n\nb")

        let original = "a\n\nb"
        let on = try #require(
            DocumentLineEditing.toggleLineComment(
                in: original,
                selection: NSRange(location: 0, length: length(original)),
                language: "C#"
            )
        )
        #expect(on.text == "// a\n//\n// b")

        let restored = try #require(
            DocumentLineEditing.toggleLineComment(
                in: on.text,
                selection: on.selection,
                language: "C#"
            )
        )
        #expect(restored.text == original)

        // Caret on an empty line at the end of a document without a trailing break.
        let emptyLine = "a\n\nb"
        let caret = NSRange(location: 2, length: 0)
        let edit = try #require(
            DocumentLineEditing.toggleLineComment(
                in: emptyLine,
                selection: caret,
                language: "C#"
            )
        )
        #expect(edit.text == "a\n//\nb")
    }

    @Test("No trailing newline is preserved by toggling")
    func toggleWithoutTrailingNewline() throws {
        let original = "one\ntwo"
        let on = try #require(
            DocumentLineEditing.toggleLineComment(
                in: original,
                selection: NSRange(location: 0, length: length(original)),
                language: "C#"
            )
        )
        #expect(on.text == "// one\n// two")
        #expect(!on.text.hasSuffix("\n"))

        let off = try #require(
            DocumentLineEditing.toggleLineComment(
                in: on.text,
                selection: on.selection,
                language: "C#"
            )
        )
        #expect(off.text == original)
    }

    @Test("Unsupported languages leave the text and selection intact")
    func unsupportedLanguageNoOp() {
        let text = "plain text\nsecond"
        let selection = NSRange(location: 2, length: 4)
        for language in ["Plain Text", "XML", "JSON", "Markdown", "Unknown"] {
            #expect(
                DocumentLineEditing.toggleLineComment(
                    in: text,
                    selection: selection,
                    language: language
                ) == nil
            )
        }
    }

    // MARK: - #51 Move selected lines

    @Test("Moving a single line down swaps it with the following line")
    func moveSingleLineDown() throws {
        let original = "a\nb\nc"
        let caret = NSRange(location: 2, length: 0) // start of "b"

        let down = try #require(
            DocumentLineEditing.moveLines(
                in: original,
                selection: caret,
                direction: .down
            )
        )
        #expect(down.text == "a\nc\nb")
        #expect(down.selection == NSRange(location: 4, length: 0))
        #expect(!down.text.hasSuffix("\n"))

        let up = try #require(
            DocumentLineEditing.moveLines(
                in: down.text,
                selection: down.selection,
                direction: .up
            )
        )
        #expect(up.text == original)
        #expect(up.selection == caret)
    }

    @Test("Moving a multiline block retains internal order and its selection")
    func moveMultilineBlock() throws {
        let original = "a\nb\nc\nd\ne"
        // Select the complete lines "b\nc\n" including their trailing break;
        // this ends at the start of "d", which must stay excluded.
        let selection = NSRange(location: 2, length: 4)

        let down = try #require(
            DocumentLineEditing.moveLines(
                in: original,
                selection: selection,
                direction: .down
            )
        )
        #expect(down.text == "a\nd\nb\nc\ne")
        #expect(down.selection == NSRange(location: 4, length: 4))

        let up = try #require(
            DocumentLineEditing.moveLines(
                in: down.text,
                selection: down.selection,
                direction: .up
            )
        )
        #expect(up.text == original)
        #expect(up.selection == selection)
    }

    @Test("Moving a block up exchanges it with the preceding line")
    func moveBlockUp() throws {
        let original = "a\nb\nc\nd"
        let selection = NSRange(location: 2, length: 4) // complete lines b and c
        let edit = try #require(
            DocumentLineEditing.moveLines(
                in: original,
                selection: selection,
                direction: .up
            )
        )
        #expect(edit.text == "b\nc\na\nd")
        #expect(edit.selection == NSRange(location: 0, length: 4))
    }

    @Test("Moving beyond the first or last line is a no-op")
    func moveBoundariesNoOp() {
        let original = "a\nb\nc"
        #expect(
            DocumentLineEditing.moveLines(
                in: original,
                selection: NSRange(location: 0, length: 0),
                direction: .up
            ) == nil
        )
        #expect(
            DocumentLineEditing.moveLines(
                in: original,
                selection: NSRange(location: 4, length: 0),
                direction: .down
            ) == nil
        )
        // The last line without a trailing newline has no neighbor below.
        #expect(
            DocumentLineEditing.moveLines(
                in: "a\nb",
                selection: NSRange(location: 2, length: 0),
                direction: .down
            ) == nil
        )
        // A block that includes the boundary line cannot cross it.
        #expect(
            DocumentLineEditing.moveLines(
                in: original,
                selection: NSRange(location: 0, length: length(original)),
                direction: .up
            ) == nil
        )
        #expect(
            DocumentLineEditing.moveLines(
                in: original,
                selection: NSRange(location: 0, length: length(original)),
                direction: .down
            ) == nil
        )
    }

    @Test("Moving the last line without a trailing newline never adds one")
    func moveLastLineNoTrailingNewline() throws {
        let original = "one\ntwo\nthree"
        let caret = NSRange(location: 4, length: 0) // start of "two"

        let moved = try #require(
            DocumentLineEditing.moveLines(
                in: original,
                selection: caret,
                direction: .down
            )
        )
        #expect(moved.text == "one\nthree\ntwo")
        #expect(!moved.text.hasSuffix("\n"))
        #expect(moved.selection == NSRange(location: 10, length: 0))

        // Moving the last line up keeps the missing trailing newline as well.
        let lastLineUp = try #require(
            DocumentLineEditing.moveLines(
                in: moved.text,
                selection: moved.selection,
                direction: .up
            )
        )
        #expect(lastLineUp.text == original)
        #expect(!lastLineUp.text.hasSuffix("\n"))
    }

    @Test("Move preserves CRLF endings and line internal whitespace")
    func movePreservesEndingsAndWhitespace() throws {
        let original = "one\r\n\t  Two  Words\r\nthree"
        let caret = NSRange(location: length("one\r\n"), length: 0)

        let moved = try #require(
            DocumentLineEditing.moveLines(
                in: original,
                selection: caret,
                direction: .down
            )
        )
        #expect(moved.text == "one\r\nthree\r\n\t  Two  Words")
        #expect(moved.selection == NSRange(
            location: length("one\r\nthree\r\n"),
            length: 0
        ))
    }

    @Test("Move tracks caret columns within lines")
    func moveTracksPartialSelectionAndCaretColumn() throws {
        let original = "a\n  bcd"
        let caret = NSRange(location: 5, length: 0) // after "  b" on the second line
        let moved = try #require(
            DocumentLineEditing.moveLines(
                in: original,
                selection: caret,
                direction: .up
            )
        )
        #expect(moved.text == "  bcd\na")
        #expect(moved.selection == NSRange(location: 3, length: 0))
    }

    @Test("Move preserves a trailing newline when the file has one")
    func moveWithTrailingNewline() throws {
        let original = "a\nb\n"
        let moved = try #require(
            DocumentLineEditing.moveLines(
                in: original,
                selection: NSRange(location: 2, length: 0),
                direction: .up
            )
        )
        #expect(moved.text == "b\na\n")
        #expect(moved.selection == NSRange(location: 0, length: 0))
    }

    // MARK: - #52 Duplicate line or block

    @Test("With no selection the current line is copied below, including the last line")
    func duplicateCurrentLine() throws {
        let original = "a\nb"
        let onLast = try #require(
            DocumentLineEditing.duplicateLines(
                in: original,
                selection: NSRange(location: 2, length: 0)
            )
        )
        #expect(onLast.text == "a\nb\nb")
        #expect(!onLast.text.hasSuffix("\n"))
        #expect(onLast.selection == NSRange(location: 4, length: 0))

        let onFirst = try #require(
            DocumentLineEditing.duplicateLines(
                in: original,
                selection: NSRange(location: 0, length: 0)
            )
        )
        #expect(onFirst.text == "a\na\nb")
        #expect(onFirst.selection == NSRange(location: 2, length: 0))
    }

    @Test("Duplicate preserves indentation and caret column")
    func duplicatePreservesIndentation() throws {
        let original = "  if x\n  y"
        let caret = NSRange(location: 3, length: 0) // after "  i"
        let edit = try #require(
            DocumentLineEditing.duplicateLines(in: original, selection: caret)
        )
        #expect(edit.text == "  if x\n  if x\n  y")
        #expect(edit.selection == NSRange(location: 10, length: 0))
    }

    @Test("Duplicate uses the document line-ending style when inserting at the end")
    func duplicateLineEndings() throws {
        let crlfLast = try #require(
            DocumentLineEditing.duplicateLines(
                in: "a\r\nb",
                selection: NSRange(location: 3, length: 0)
            )
        )
        #expect(crlfLast.text == "a\r\nb\r\nb")

        let crlfMiddle = try #require(
            DocumentLineEditing.duplicateLines(
                in: "a\r\nb\r\nc",
                selection: NSRange(location: 3, length: 0)
            )
        )
        #expect(crlfMiddle.text == "a\r\nb\r\nb\r\nc")

        let singleLine = try #require(
            DocumentLineEditing.duplicateLines(
                in: "foo",
                selection: NSRange(location: 0, length: 0),
                lineEnding: "\r\n"
            )
        )
        #expect(singleLine.text == "foo\r\nfoo")
    }

    @Test("Duplicate block preserves indentation, line endings and moves selection")
    func duplicateBlock() throws {
        let original = "  one\r\n    two\r\ntail"
        let tailLocation = range(of: "tail", in: original).location
        let blockSelection = NSRange(location: 0, length: tailLocation)

        let edit = try #require(
            DocumentLineEditing.duplicateLines(
                in: original,
                selection: blockSelection,
                lineEnding: "\r\n"
            )
        )
        #expect(edit.text == "  one\r\n    two\r\n  one\r\n    two\r\ntail")
        #expect(edit.selection == NSRange(
            location: tailLocation,
            length: tailLocation
        ))
    }

    @Test("Duplicate handles a trailing newline and empty last line")
    func duplicateWithTrailingNewline() throws {
        let lastContentLine = try #require(
            DocumentLineEditing.duplicateLines(
                in: "a\nb\n",
                selection: NSRange(location: 2, length: 0)
            )
        )
        #expect(lastContentLine.text == "a\nb\nb\n")
        #expect(lastContentLine.selection == NSRange(location: 4, length: 0))

        let emptyLastLine = try #require(
            DocumentLineEditing.duplicateLines(
                in: "a\n",
                selection: NSRange(location: 2, length: 0),
                lineEnding: "\n"
            )
        )
        #expect(emptyLastLine.text == "a\n\n")
    }

    @Test("Duplicate of a partial selection copies the complete lines")
    func duplicatePartialSelection() throws {
        let original = "abc"
        let edit = try #require(
            DocumentLineEditing.duplicateLines(
                in: original,
                selection: NSRange(location: 1, length: 1)
            )
        )
        #expect(edit.text == "abc\nabc")
        #expect(edit.selection == NSRange(location: 5, length: 1))
    }
}
