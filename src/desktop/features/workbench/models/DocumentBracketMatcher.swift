import Foundation

/// A matched pair of bracket offsets in UTF-16 units (matching AppKit text
/// ranges). Both ranges always cover a single character.
struct DocumentBracketMatch: Equatable, Sendable {
    let openingOffset: Int
    let closingOffset: Int

    var openingRange: NSRange { NSRange(location: openingOffset, length: 1) }
    var closingRange: NSRange { NSRange(location: closingOffset, length: 1) }
}

/// Pure bracket matcher for `#49`.
///
/// Given a caret UTF-16 location, inspects only the character immediately
/// before the caret (preferred) or at the caret and scans outward from that
/// bracket with a nesting stack. Work is skipped entirely when the caret is
/// not adjacent to a delimiter, so ordinary caret movement stays cheap.
enum DocumentBracketMatcher {
    private static let openParen: unichar = 0x0028     // (
    private static let closeParen: unichar = 0x0029    // )
    private static let openBracket: unichar = 0x005B   // [
    private static let closeBracket: unichar = 0x005D  // ]
    private static let openBrace: unichar = 0x007B     // {
    private static let closeBrace: unichar = 0x007D    // }

    static func match(in text: String, caretUTF16Location: Int) -> DocumentBracketMatch? {
        match(in: text as NSString, caretUTF16Location: caretUTF16Location)
    }

    static func match(in text: NSString, caretUTF16Location: Int) -> DocumentBracketMatch? {
        let length = text.length
        guard length > 0 else { return nil }
        let caret = min(max(0, caretUTF16Location), length)

        let index: Int
        if caret > 0, isBracket(text.character(at: caret - 1)) {
            index = caret - 1
        } else if caret < length, isBracket(text.character(at: caret)) {
            index = caret
        } else {
            return nil
        }

        let unit = text.character(at: index)
        if let expectedCloser = closer(forOpener: unit) {
            return matchForward(in: text, openerIndex: index, expectedCloser: expectedCloser)
        }
        if let expectedOpener = opener(forCloser: unit) {
            return matchBackward(in: text, closerIndex: index, expectedOpener: expectedOpener)
        }
        return nil
    }

    private static func matchForward(
        in text: NSString,
        openerIndex: Int,
        expectedCloser: unichar
    ) -> DocumentBracketMatch? {
        let length = text.length
        var stack: [unichar] = [expectedCloser]
        var index = openerIndex + 1
        while index < length {
            let unit = text.character(at: index)
            if let closing = closer(forOpener: unit) {
                stack.append(closing)
            } else if opener(forCloser: unit) != nil {
                guard stack.last == unit else { return nil }
                stack.removeLast()
                if stack.isEmpty {
                    return DocumentBracketMatch(
                        openingOffset: openerIndex,
                        closingOffset: index
                    )
                }
            }
            index += 1
        }
        return nil
    }

    private static func matchBackward(
        in text: NSString,
        closerIndex: Int,
        expectedOpener: unichar
    ) -> DocumentBracketMatch? {
        var stack: [unichar] = [expectedOpener]
        var index = closerIndex - 1
        while index >= 0 {
            let unit = text.character(at: index)
            if let opening = opener(forCloser: unit) {
                stack.append(opening)
            } else if closer(forOpener: unit) != nil {
                guard stack.last == unit else { return nil }
                stack.removeLast()
                if stack.isEmpty {
                    return DocumentBracketMatch(
                        openingOffset: index,
                        closingOffset: closerIndex
                    )
                }
            }
            index -= 1
        }
        return nil
    }

    private static func isBracket(_ unit: unichar) -> Bool {
        closer(forOpener: unit) != nil || opener(forCloser: unit) != nil
    }

    private static func closer(forOpener unit: unichar) -> unichar? {
        switch unit {
        case openParen: return closeParen
        case openBracket: return closeBracket
        case openBrace: return closeBrace
        default: return nil
        }
    }

    private static func opener(forCloser unit: unichar) -> unichar? {
        switch unit {
        case closeParen: return openParen
        case closeBracket: return openBracket
        case closeBrace: return openBrace
        default: return nil
        }
    }
}
