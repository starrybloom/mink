import Foundation
@testable import MinkFeatures
import Testing

/// Tests for #49 bracket matching. The matcher is pure and works in UTF-16
/// offsets shared by AppKit text ranges.
@Suite("Document bracket matcher")
struct DocumentBracketMatcherTests {
    @Test("Matches nested parentheses, brackets and braces at either end")
    func nestedPairs() throws {
        // 0      5      11   17 18 20 21
        // outer(inner[value]{x})
        let text = "outer(inner[value]{x})"

        // Caret immediately after the outer opener.
        let outerOpen = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 6)
        )
        #expect(outerOpen.openingOffset == 5)
        #expect(outerOpen.closingOffset == 21)
        #expect(outerOpen.openingRange == NSRange(location: 5, length: 1))
        #expect(outerOpen.closingRange == NSRange(location: 21, length: 1))

        // Caret immediately before a closer with no bracket to its left.
        let simple = "(a)"
        let beforeSimpleClose = try #require(
            DocumentBracketMatcher.match(in: simple, caretUTF16Location: 2)
        )
        #expect(beforeSimpleClose.openingOffset == 0)
        #expect(beforeSimpleClose.closingOffset == 2)

        // Caret after the inner square opener.
        let squareOpen = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 12)
        )
        #expect(squareOpen.openingOffset == 11)
        #expect(squareOpen.closingOffset == 17)

        // Caret before the inner square closer.
        let squareClose = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 17)
        )
        #expect(squareClose == squareOpen)

        // Caret after the inner brace opener.
        let braceOpen = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 19)
        )
        #expect(braceOpen.openingOffset == 18)
        #expect(braceOpen.closingOffset == 20)

        // Caret before the inner brace closer.
        let beforeBraceCloser = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 20)
        )
        #expect(beforeBraceCloser.openingOffset == 18)
        #expect(beforeBraceCloser.closingOffset == 20)

        // Caret after the inner brace closer, before the outer parenthesis.
        // The closer on the left must win so only the inner pair is highlighted.
        let afterBraceCloser = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 21)
        )
        #expect(afterBraceCloser.openingOffset == 18)
        #expect(afterBraceCloser.closingOffset == 20)

        // Caret after the outer closer.
        let afterOuterClose = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 22)
        )
        #expect(afterOuterClose.openingOffset == 5)
        #expect(afterOuterClose.closingOffset == 21)
    }

    @Test("At either end of same-type nesting only the corresponding pair matches")
    func sameTypeNesting() throws {
        let text = "((x))"
        // 0:( 1:( 2:x 3:) 4:) 5:end

        let afterOuterOpen = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 1)
        )
        #expect(afterOuterOpen.openingOffset == 0)
        #expect(afterOuterOpen.closingOffset == 4)

        let afterInnerOpen = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 2)
        )
        #expect(afterInnerOpen.openingOffset == 1)
        #expect(afterInnerOpen.closingOffset == 3)

        let beforeInnerClose = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 3)
        )
        #expect(beforeInnerClose.openingOffset == 1)
        #expect(beforeInnerClose.closingOffset == 3)

        // Caret between the two closers: the closer on the left is inner.
        let betweenClosers = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 4)
        )
        #expect(betweenClosers.openingOffset == 1)
        #expect(betweenClosers.closingOffset == 3)

        let afterOuterClose = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 5)
        )
        #expect(afterOuterClose.openingOffset == 0)
        #expect(afterOuterClose.closingOffset == 4)
    }

    @Test("Unmatched and mismatched delimiters return nil")
    func unmatchedDelimiters() {
        #expect(DocumentBracketMatcher.match(in: "(", caretUTF16Location: 1) == nil)
        #expect(DocumentBracketMatcher.match(in: ")", caretUTF16Location: 1) == nil)
        #expect(DocumentBracketMatcher.match(in: ")", caretUTF16Location: 0) == nil)
        #expect(DocumentBracketMatcher.match(in: "a(b", caretUTF16Location: 2) == nil)
        #expect(DocumentBracketMatcher.match(in: "a)b", caretUTF16Location: 2) == nil)
        #expect(DocumentBracketMatcher.match(in: "([)]", caretUTF16Location: 1) == nil)
        #expect(DocumentBracketMatcher.match(in: "([)]", caretUTF16Location: 4) == nil)
        #expect(DocumentBracketMatcher.match(in: "[{]", caretUTF16Location: 1) == nil)
        #expect(DocumentBracketMatcher.match(in: "abc", caretUTF16Location: 1) == nil)
        #expect(DocumentBracketMatcher.match(in: "", caretUTF16Location: 0) == nil)
    }

    @Test("Offsets stay aligned with UTF-16 positions around non-BMP text")
    func utf16Offsets() throws {
        // 😀 is a surrogate pair in UTF-16: 0..1, `(` at 2, x at 3, `)` at 4.
        let text = "😀(x)"
        let afterOpen = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 3)
        )
        #expect(afterOpen.openingOffset == 2)
        #expect(afterOpen.closingOffset == 4)

        let beforeClose = try #require(
            DocumentBracketMatcher.match(in: text, caretUTF16Location: 4)
        )
        #expect(beforeClose.openingOffset == 2)
        #expect(beforeClose.closingOffset == 4)
    }
}
