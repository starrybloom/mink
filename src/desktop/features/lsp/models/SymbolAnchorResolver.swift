import Foundation

/// Resolves the identifier a pointer or caret is addressing.
public enum SymbolAnchorResolver {
    /// Identifier covering the character at `offset` (pointer hover).
    public static func anchor(
        containingUTF16Offset offset: Int,
        in text: String
    ) -> SymbolAnchor? {
        let ns = text as NSString
        let length = ns.length
        guard offset >= 0, offset < length else { return nil }
        guard CompletionTriggerParser.isIdentifierUnit(ns.character(at: offset)) else {
            return nil
        }
        return expandedAnchor(around: offset, in: ns)
    }

    /// Identifier ending at or containing the caret position (keyboard Quick
    /// Info, including a caret immediately after the identifier).
    public static func anchor(
        forCaretUTF16Offset offset: Int,
        in text: String
    ) -> SymbolAnchor? {
        let ns = text as NSString
        let length = ns.length
        let clamped = min(max(0, offset), length)
        if clamped < length,
           CompletionTriggerParser.isIdentifierUnit(ns.character(at: clamped)) {
            return expandedAnchor(around: clamped, in: ns)
        }
        if clamped > 0,
           CompletionTriggerParser.isIdentifierUnit(ns.character(at: clamped - 1)) {
            return expandedAnchor(around: clamped - 1, in: ns)
        }
        return nil
    }

    private static func expandedAnchor(around offset: Int, in ns: NSString) -> SymbolAnchor {
        let length = ns.length
        var start = offset
        while start > 0,
              CompletionTriggerParser.isIdentifierUnit(ns.character(at: start - 1)) {
            start -= 1
        }
        var end = offset + 1
        while end < length,
              CompletionTriggerParser.isIdentifierUnit(ns.character(at: end)) {
            end += 1
        }
        let range = UTF16Range(location: start, length: end - start)
        let symbol = ns.substring(with: range.nsRange)
        return SymbolAnchor(symbol: symbol, range: range)
    }
}
