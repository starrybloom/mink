import Foundation

/// A member-completion request derived from the caret position: the receiver
/// before the separator, the typed prefix after it, and their UTF-16 ranges.
public struct CompletionTrigger: Sendable, Equatable {
    public let receiver: String
    public let receiverRange: UTF16Range
    public let separatorLocation: Int
    public let prefix: String
    public let prefixRange: UTF16Range

    public init(
        receiver: String,
        receiverRange: UTF16Range,
        separatorLocation: Int,
        prefix: String,
        prefixRange: UTF16Range
    ) {
        self.receiver = receiver
        self.receiverRange = receiverRange
        self.separatorLocation = separatorLocation
        self.prefix = prefix
        self.prefixRange = prefixRange
    }
}

/// Parses `Receiver.Prefix` immediately before the caret. The receiver stays
/// separate from the typed prefix so narrowing never swaps the object being
/// completed.
public enum CompletionTriggerParser {
    public static func trigger(
        in text: String,
        caretUTF16Location: Int,
        explicit: Bool = false
    ) -> CompletionTrigger? {
        let ns = text as NSString
        let length = ns.length
        let caret = min(max(0, caretUTF16Location), length)

        var prefixStart = caret
        while prefixStart > 0, isIdentifierUnit(ns.character(at: prefixStart - 1)) {
            prefixStart -= 1
        }
        let separator = prefixStart - 1
        guard separator >= 0, ns.character(at: separator) == 0x2E else {
            if prefixStart == caret {
                let before = ns.substring(with: NSRange(location: max(0, caret - 12), length: min(caret, 12)))
                let contextual = ["new ", "using ", "override ", "await ", "return ", "= "].contains { token in
                    guard before.hasSuffix(token) else { return false }
                    guard let prior = before.dropLast(token.count).last else { return true }
                    return !prior.isLetter && !prior.isNumber && prior != "_"
                }
                guard explicit || contextual else { return nil }
                let range = UTF16Range(location: caret, length: 0)
                return CompletionTrigger(receiver: "", receiverRange: range, separatorLocation: separator,
                                         prefix: "", prefixRange: range)
            }
            guard prefixStart < caret, isIdentifierStartUnit(ns.character(at: prefixStart)),
                  caret == length || !isIdentifierUnit(ns.character(at: caret)) else { return nil }
            let range = UTF16Range(location: prefixStart, length: caret - prefixStart)
            if prefixStart >= 4,
               ns.substring(with: NSRange(location: prefixStart - 4, length: 4)) == "new ",
               prefixStart == 4 || !isIdentifierUnit(ns.character(at: prefixStart - 5)) {
                return CompletionTrigger(receiver: "new", receiverRange: UTF16Range(location: prefixStart - 4, length: 3),
                                         separatorLocation: separator, prefix: ns.substring(with: range.nsRange), prefixRange: range)
            }
            return CompletionTrigger(
                receiver: "", receiverRange: UTF16Range(location: prefixStart, length: 0),
                separatorLocation: separator, prefix: ns.substring(with: range.nsRange), prefixRange: range
            )
        }

        var receiverEnd = separator
        if receiverEnd > 0, ns.character(at: receiverEnd - 1) == 0x3F {
            receiverEnd -= 1
        }
        // A fluent call can put the member separator on the next indented line.
        while receiverEnd > 0, [9, 10, 13, 32].contains(ns.character(at: receiverEnd - 1)) {
            receiverEnd -= 1
        }
        var receiverStart = receiverEnd
        while receiverStart > 0, [41, 93].contains(ns.character(at: receiverStart - 1)),
              let match = DocumentBracketMatcher.match(in: ns, caretUTF16Location: receiverStart) {
            receiverStart = match.openingOffset
        }
        while receiverStart > 0, isIdentifierUnit(ns.character(at: receiverStart - 1)) {
            receiverStart -= 1
        }
        guard receiverStart < receiverEnd else { return nil }
        guard isIdentifierStartUnit(ns.character(at: receiverStart)) || ns.character(at: receiverStart) == 40 else { return nil }

        let receiver = ns.substring(
            with: NSRange(location: receiverStart, length: receiverEnd - receiverStart)
        )
        let prefix = ns.substring(
            with: NSRange(location: prefixStart, length: caret - prefixStart)
        )
        return CompletionTrigger(
            receiver: receiver,
            receiverRange: UTF16Range(
                location: receiverStart,
                length: receiverEnd - receiverStart
            ),
            separatorLocation: separator,
            prefix: prefix,
            prefixRange: UTF16Range(location: prefixStart, length: caret - prefixStart)
        )
    }

    /// True when `text` in `range` still contains the same receiver and the
    /// same `?`/`.` separator as the parsed trigger.
    public static func stillMatches(
        _ trigger: CompletionTrigger,
        receiverRange: UTF16Range,
        separatorLocation: Int,
        in text: String
    ) -> Bool {
        let ns = text as NSString
        guard receiverRange.end <= ns.length,
              separatorLocation >= 0,
              separatorLocation < ns.length,
              ns.character(at: separatorLocation) == 0x2E
        else {
            return false
        }
        let currentReceiver = ns.substring(with: receiverRange.nsRange)
        return currentReceiver == trigger.receiver
    }

    public static func isIdentifierUnit(_ unit: unichar) -> Bool {
        if unit == 0x5F { return true }
        if unit >= 0x30, unit <= 0x39 { return true }
        if unit >= 0x41, unit <= 0x5A { return true }
        if unit >= 0x61, unit <= 0x7A { return true }
        return unit >= 0x80
    }

    public static func isIdentifierStartUnit(_ unit: unichar) -> Bool {
        if unit == 0x5F { return true }
        if unit >= 0x41, unit <= 0x5A { return true }
        if unit >= 0x61, unit <= 0x7A { return true }
        return unit >= 0x80
    }
}
