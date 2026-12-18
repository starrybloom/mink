import Foundation
import MinkFeatures
@testable import MinkShell
import Testing

@Suite("Source syntax tokenizer increments (#48)")
struct SourceSyntaxTokenizerTests {
    private typealias Tokenizer = SourceSyntaxTokenizer

    @Test("Incremental edit in one line recomputes only that line")
    func singleLineEdit() {
        let oldText = (1...60).map { "var value\($0) = \($0);" }.joined(separator: "\n")
        let previous = Tokenizer.tokenizeDocument(text: oldText, language: .csharp)
        var lines = oldText.components(separatedBy: "\n")
        lines[31] = "var value32 = \"changed\";"
        let newText = lines.joined(separator: "\n")

        let result = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: newText,
            language: .csharp,
            editedLineRange: 31..<32
        )
        let expected = Tokenizer.tokenizeDocument(text: newText, language: .csharp)
        #expect(result.tokenization == expected)
        #expect(result.changedLines == 31..<32)
        #expect(result.tokenization.lines[31].tokens.contains {
            $0.kind == .string && $0.text == "\"changed\""
        })
        #expect(result.tokenization.lines.count == 60)
        #expect(result.tokenization.lines.last?.number == 60)
    }

    @Test("Opening a multiline comment recolors following lines until the close")
    func multilineCommentBoundary() {
        let oldLines = [
            "var first = 1;",
            "var second = 2;",
            "var third = 3;",
            "/* existing",
            "var fourth = 4;",
            "*/",
            "var fifth = 5;",
            "var sixth = 6;",
        ]
        let oldText = oldLines.joined(separator: "\n")
        let previous = Tokenizer.tokenizeDocument(text: oldText, language: .csharp)
        #expect(previous.lines[4].tokens.allSatisfy { $0.kind == .comment })
        #expect(previous.lines[6].tokens.contains { $0.kind == .keyword && $0.text == "var" })

        var newLines = oldLines
        newLines[1] = "/* var second = 2;"
        let newText = newLines.joined(separator: "\n")
        let result = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: newText,
            language: .csharp,
            editedLineRange: 1..<2
        )
        let expected = Tokenizer.tokenizeDocument(text: newText, language: .csharp)
        #expect(result.tokenization == expected)
        // Lines 1, 2 and 3 are retokenized; line 4 already entered as a
        // comment in both versions, so propagation stops there.
        #expect(result.changedLines == 1..<4)
        #expect(result.tokenization.lines[1].tokens.first?.kind == .comment)
        #expect(result.tokenization.lines[1].tokens.first?.text.hasPrefix("/*") == true)
        #expect(result.tokenization.lines[2].tokens.allSatisfy { $0.kind == .comment })
        #expect(result.tokenization.lines[3].tokens.allSatisfy { $0.kind == .comment })
        #expect(result.tokenization.lines[6].tokens.contains { $0.kind == .keyword && $0.text == "var" })
    }

    @Test("Closing a multiline comment restores following lines to code")
    func closingMultilineCommentRestoresCode() {
        let oldLines = [
            "var first = 1;",
            "/* var second = 2;",
            "var third = 3;",
            "var fourth = 4;",
        ]
        let oldText = oldLines.joined(separator: "\n")
        let previous = Tokenizer.tokenizeDocument(text: oldText, language: .csharp)
        #expect(previous.lines[2].tokens.allSatisfy { $0.kind == .comment })
        #expect(previous.lines[3].tokens.allSatisfy { $0.kind == .comment })

        var newLines = oldLines
        newLines[2] = "*/ var third = 3;"
        let newText = newLines.joined(separator: "\n")
        let result = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: newText,
            language: .csharp,
            editedLineRange: 2..<3
        )
        let expected = Tokenizer.tokenizeDocument(text: newText, language: .csharp)
        #expect(result.tokenization == expected)
        #expect(result.changedLines == 2..<4)
        #expect(result.tokenization.lines[2].tokens.contains {
            $0.kind == .keyword && $0.text == "var"
        })
        #expect(result.tokenization.lines[3].tokens.contains {
            $0.kind == .keyword && $0.text == "var"
        })
    }

    @Test("Inserting and deleting lines keeps numbering and tokenization aligned")
    func lineInsertionAndDeletion() {
        let oldLines = ["var a = 1;", "var b = 2;", "var c = 3;", "var d = 4;"]
        let oldText = oldLines.joined(separator: "\n")
        let previous = Tokenizer.tokenizeDocument(text: oldText, language: .csharp)

        let insertedLines = ["var a = 1;", "var b = 2;", "var inserted = 9;", "var c = 3;", "var d = 4;"]
        let insertedText = insertedLines.joined(separator: "\n")
        let inserted = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: insertedText,
            language: .csharp,
            editedLineRange: 2..<3
        )
        #expect(inserted.tokenization == Tokenizer.tokenizeDocument(text: insertedText, language: .csharp))
        #expect(inserted.changedLines == 2..<3)
        #expect(inserted.tokenization.lines.map(\.number) == Array(1...5))
        #expect(inserted.tokenization.lines[3].text == "var c = 3;")
        #expect(inserted.tokenization.lines[4].text == "var d = 4;")

        let deletedLines = ["var a = 1;", "var inserted = 9;", "var c = 3;", "var d = 4;"]
        let deletedText = deletedLines.joined(separator: "\n")
        let deleted = Tokenizer.tokenizeIncrementally(
            previous: inserted.tokenization,
            text: deletedText,
            language: .csharp,
            editedLineRange: 1..<2
        )
        #expect(deleted.tokenization == Tokenizer.tokenizeDocument(text: deletedText, language: .csharp))
        #expect(deleted.changedLines == 1..<2)
        #expect(deleted.tokenization.lines.map(\.number) == Array(1...4))
        #expect(deleted.tokenization.lines[2].text == "var c = 3;")
    }

    @Test("Markdown code fences propagate state across following lines")
    func markdownFencePropagation() {
        let oldLines = ["# Title", "text", "```", "code", "```", "after"]
        let oldText = oldLines.joined(separator: "\n")
        let previous = Tokenizer.tokenizeDocument(text: oldText, language: .markdown)

        var newLines = oldLines
        newLines[1] = "```"
        let newText = newLines.joined(separator: "\n")
        let result = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: newText,
            language: .markdown,
            editedLineRange: 1..<2
        )
        #expect(result.tokenization == Tokenizer.tokenizeDocument(text: newText, language: .markdown))
        #expect(result.tokenization.lines[1].tokens == [SyntaxToken("```", .comment)])
    }

    @Test("XML comments propagate state across lines")
    func xmlCommentPropagation() {
        let oldLines = ["<Project>", "<PropertyGroup>", "</PropertyGroup>", "</Project>"]
        let oldText = oldLines.joined(separator: "\n")
        let previous = Tokenizer.tokenizeDocument(text: oldText, language: .xml)

        var newLines = oldLines
        newLines[1] = "<!-- open"
        let newText = newLines.joined(separator: "\n")
        let result = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: newText,
            language: .xml,
            editedLineRange: 1..<2
        )
        #expect(result.tokenization == Tokenizer.tokenizeDocument(text: newText, language: .xml))
        #expect(result.tokenization.lines[2].tokens.allSatisfy { $0.kind == .comment })
        #expect(result.changedLines == 1..<4)
    }

    @Test("Full and incremental tokenization agree on trailing newlines and empty text")
    func edgeCases() {
        let empty = Tokenizer.tokenizeDocument(text: "", language: .csharp)
        #expect(empty.lines.isEmpty)
        #expect(empty.lineStates.count == 1)

        let appended = Tokenizer.tokenizeIncrementally(
            previous: empty,
            text: "var a = 1;\n",
            language: .csharp,
            editedLineRange: 0..<0
        )
        #expect(appended.tokenization == Tokenizer.tokenizeDocument(text: "var a = 1;\n", language: .csharp))
        #expect(appended.tokenization.lines.count == 1)

        let cleared = Tokenizer.tokenizeIncrementally(
            previous: appended.tokenization,
            text: "",
            language: .csharp,
            editedLineRange: 0..<1
        )
        #expect(cleared.tokenization == empty)
        #expect(cleared.tokenization.lines.isEmpty)
    }
}
