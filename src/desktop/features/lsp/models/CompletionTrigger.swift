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

/// Parses completion triggers immediately before the caret using
/// language-aware identifier and trigger rules. The receiver stays separate
/// from the typed prefix so narrowing never swaps the object being completed.
public enum CompletionTriggerParser {
    private enum LanguageFamily {
        case csharp
        case markup
        case stylesheet
        case script
        case sql
    }

    private static func family(for languageId: String) -> LanguageFamily {
        switch languageId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "html", "htm", "xhtml":
            return .markup
        case "css", "scss", "less":
            return .stylesheet
        case "typescript", "ts", "tsx", "typescriptreact",
             "javascript", "js", "mjs", "cjs", "jsx", "javascriptreact":
            return .script
        case "sql", "pgsql", "psql":
            return .sql
        default:
            return .csharp
        }
    }

    private static func isJsxLike(_ languageId: String) -> Bool {
        switch languageId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tsx", "typescriptreact", "jsx", "javascriptreact":
            return true
        default:
            return false
        }
    }

    public static func trigger(
        in text: String,
        caretUTF16Location: Int,
        explicit: Bool = false,
        languageId: String = "csharp"
    ) -> CompletionTrigger? {
        let ns = text as NSString
        let length = ns.length
        let caret = min(max(0, caretUTF16Location), length)
        let family = family(for: languageId)

        switch family {
        case .markup:
            return markupTrigger(in: ns, caret: caret, explicit: explicit, languageId: languageId)
        case .stylesheet:
            return stylesheetTrigger(in: ns, caret: caret, explicit: explicit, languageId: languageId)
        case .csharp, .script, .sql:
            return codeTrigger(in: ns, caret: caret, explicit: explicit, family: family, languageId: languageId)
        }
    }

    private static func codeTrigger(
        in ns: NSString,
        caret: Int,
        explicit: Bool,
        family: LanguageFamily,
        languageId: String
    ) -> CompletionTrigger? {
        let length = ns.length
        var prefixStart = caret
        while prefixStart > 0, isIdentifierUnit(ns.character(at: prefixStart - 1), languageId: languageId) {
            prefixStart -= 1
        }
        let separator = prefixStart - 1

        if family == .script, isJsxLike(languageId) {
            if let tagTrigger = jsxTagTrigger(in: ns, prefixStart: prefixStart, caret: caret) {
                return tagTrigger
            }
        }

        guard separator >= 0, ns.character(at: separator) == 0x2E else {
            if prefixStart == caret {
                let contextual: Bool
                switch family {
                case .csharp:
                    let before = ns.substring(with: NSRange(location: max(0, caret - 12), length: min(caret, 12)))
                    contextual = ["new ", "using ", "override ", "await ", "return ", "= "].contains { token in
                        hasBoundarySuffix(before, token: token)
                    }
                case .script:
                    let before = ns.substring(with: NSRange(location: max(0, caret - 16), length: min(caret, 16)))
                    contextual = ["new ", "import ", "from ", "extends ", "implements ", "await ", "return ", "typeof ", "= ", ": "].contains { token in
                        hasBoundarySuffix(before, token: token)
                    }
                case .sql:
                    let before = ns.substring(with: NSRange(location: max(0, caret - 16), length: min(caret, 16))).lowercased()
                    contextual = ["select ", "from ", "join ", "where ", "on ", "and ", "or ", "set ", "into ", "update ", "table ", ", "].contains { token in
                        hasBoundarySuffix(before, token: token)
                    }
                case .markup, .stylesheet:
                    contextual = false
                }
                guard explicit || contextual else { return nil }
                let range = UTF16Range(location: caret, length: 0)
                return CompletionTrigger(receiver: "", receiverRange: range, separatorLocation: separator,
                                         prefix: "", prefixRange: range)
            }
            guard prefixStart < caret, isIdentifierStartUnit(ns.character(at: prefixStart), languageId: languageId),
                  caret == length || !isIdentifierUnit(ns.character(at: caret), languageId: languageId) else { return nil }
            let range = UTF16Range(location: prefixStart, length: caret - prefixStart)
            if prefixStart >= 4,
               ns.substring(with: NSRange(location: prefixStart - 4, length: 4)) == "new ",
               prefixStart == 4 || !isIdentifierUnit(ns.character(at: prefixStart - 5), languageId: languageId) {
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
        while receiverStart > 0, isIdentifierUnit(ns.character(at: receiverStart - 1), languageId: languageId) {
            receiverStart -= 1
        }
        guard receiverStart < receiverEnd else { return nil }
        guard isIdentifierStartUnit(ns.character(at: receiverStart), languageId: languageId) || ns.character(at: receiverStart) == 40 else { return nil }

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

    private static func jsxTagTrigger(
        in ns: NSString,
        prefixStart: Int,
        caret: Int
    ) -> CompletionTrigger? {
        if prefixStart >= 2,
           ns.character(at: prefixStart - 1) == 0x2F,
           ns.character(at: prefixStart - 2) == 0x3C {
            let slashStart = prefixStart - 1
            let range = UTF16Range(location: slashStart, length: caret - slashStart)
            return CompletionTrigger(
                receiver: "<",
                receiverRange: UTF16Range(location: slashStart - 1, length: 1),
                separatorLocation: slashStart - 1,
                prefix: ns.substring(with: range.nsRange),
                prefixRange: range
            )
        }
        if prefixStart >= 1, ns.character(at: prefixStart - 1) == 0x3C {
            let lt = prefixStart - 1
            // Avoid triggering on comparison expressions like `a < b` when preceded by space.
            if lt > 0, isHorizontalWhitespace(ns.character(at: lt - 1)), caret == prefixStart {
                var back = lt - 1
                while back > 0, isHorizontalWhitespace(ns.character(at: back - 1)) {
                    back -= 1
                }
                if back > 0 {
                    let prev = ns.character(at: back - 1)
                    if isIdentifierUnit(prev) || prev == 0x29 || prev == 0x5D {
                        return nil
                    }
                }
            }
            let range = UTF16Range(location: prefixStart, length: caret - prefixStart)
            return CompletionTrigger(
                receiver: "<",
                receiverRange: UTF16Range(location: lt, length: 1),
                separatorLocation: lt,
                prefix: ns.substring(with: range.nsRange),
                prefixRange: range
            )
        }
        return nil
    }

    private static func markupTrigger(
        in ns: NSString,
        caret: Int,
        explicit: Bool,
        languageId: String
    ) -> CompletionTrigger? {
        var prefixStart = caret
        while prefixStart > 0, isIdentifierUnit(ns.character(at: prefixStart - 1), languageId: languageId) {
            prefixStart -= 1
        }
        let prefixRange = UTF16Range(location: prefixStart, length: caret - prefixStart)
        let prefix = ns.substring(with: prefixRange.nsRange)

        // Closing tag `</` or `</di`.
        if prefixStart >= 2,
           ns.character(at: prefixStart - 1) == 0x2F,
           ns.character(at: prefixStart - 2) == 0x3C {
            let slashStart = prefixStart - 1
            let range = UTF16Range(location: slashStart, length: caret - slashStart)
            return CompletionTrigger(
                receiver: "<",
                receiverRange: UTF16Range(location: slashStart - 1, length: 1),
                separatorLocation: slashStart - 1,
                prefix: ns.substring(with: range.nsRange),
                prefixRange: range
            )
        }
        // Opening tag `<` or `<di`.
        if prefixStart >= 1, ns.character(at: prefixStart - 1) == 0x3C {
            let lt = prefixStart - 1
            return CompletionTrigger(
                receiver: "<",
                receiverRange: UTF16Range(location: lt, length: 1),
                separatorLocation: lt,
                prefix: prefix,
                prefixRange: prefixRange
            )
        }
        // Inside an unclosed open HTML tag (`<div `, `<div aria-`, `<input type="`).
        if let openTag = enclosingOpenHtmlTag(in: ns, before: prefixStart) {
            if prefixStart >= 1 {
                let prev = ns.character(at: prefixStart - 1)
                if prev == 0x3D {
                    return CompletionTrigger(
                        receiver: "<\(openTag.name)",
                        receiverRange: openTag.range,
                        separatorLocation: prefixStart - 1,
                        prefix: prefix,
                        prefixRange: prefixRange
                    )
                }
                if prev == 0x22 || prev == 0x27 {
                    var scan = prefixStart - 1
                    while scan > openTag.range.end, isHorizontalWhitespace(ns.character(at: scan - 1)) {
                        scan -= 1
                    }
                    if scan > openTag.range.end, ns.character(at: scan - 1) == 0x3D {
                        return CompletionTrigger(
                            receiver: "<\(openTag.name)",
                            receiverRange: openTag.range,
                            separatorLocation: prefixStart - 1,
                            prefix: prefix,
                            prefixRange: prefixRange
                        )
                    }
                }
                if isAnyWhitespace(prev) {
                    return CompletionTrigger(
                        receiver: "<\(openTag.name)",
                        receiverRange: openTag.range,
                        separatorLocation: prefixStart - 1,
                        prefix: prefix,
                        prefixRange: prefixRange
                    )
                }
            }
        }
        if explicit {
            return CompletionTrigger(
                receiver: "",
                receiverRange: UTF16Range(location: prefixStart, length: 0),
                separatorLocation: prefixStart - 1,
                prefix: prefix,
                prefixRange: prefixRange
            )
        }
        return nil
    }

    private static func enclosingOpenHtmlTag(
        in ns: NSString,
        before limit: Int
    ) -> (name: String, range: UTF16Range)? {
        let scanStart = max(0, limit - 2048)
        var inQuote: unichar?
        var openStart: Int?
        var index = scanStart
        while index < limit {
            let unit = ns.character(at: index)
            if let quote = inQuote {
                if unit == quote {
                    inQuote = nil
                }
            } else if unit == 0x22 || unit == 0x27 {
                if openStart != nil {
                    inQuote = unit
                }
            } else if unit == 0x3C {
                if index + 1 < limit {
                    let next = ns.character(at: index + 1)
                    if next == 0x2F || next == 0x21 || next == 0x3F {
                        openStart = nil
                    } else {
                        openStart = index
                    }
                } else {
                    openStart = index
                }
            } else if unit == 0x3E {
                openStart = nil
            }
            index += 1
        }
        guard let start = openStart else { return nil }
        let nameStart = start + 1
        var nameEnd = nameStart
        while nameEnd < limit {
            let unit = ns.character(at: nameEnd)
            if isIdentifierUnit(unit, languageId: "html") || unit == 0x3A {
                nameEnd += 1
            } else {
                break
            }
        }
        guard nameEnd > nameStart else { return nil }
        let range = UTF16Range(location: start, length: nameEnd - start)
        return (ns.substring(with: NSRange(location: nameStart, length: nameEnd - nameStart)), range)
    }

    private static func stylesheetTrigger(
        in ns: NSString,
        caret: Int,
        explicit: Bool,
        languageId: String
    ) -> CompletionTrigger? {
        let length = ns.length
        var prefixStart = caret
        while prefixStart > 0, isIdentifierUnit(ns.character(at: prefixStart - 1), languageId: languageId) {
            prefixStart -= 1
        }
        let prefixRange = UTF16Range(location: prefixStart, length: caret - prefixStart)
        let prefix = ns.substring(with: prefixRange.nsRange)

        // At-rule `@` or `@me`.
        if prefixStart >= 1, ns.character(at: prefixStart - 1) == 0x40 {
            let atStart = prefixStart - 1
            let range = UTF16Range(location: atStart, length: caret - atStart)
            return CompletionTrigger(
                receiver: "@",
                receiverRange: UTF16Range(location: atStart, length: 1),
                separatorLocation: atStart,
                prefix: ns.substring(with: range.nsRange),
                prefixRange: range
            )
        }
        // Custom property inside `var(`.
        var parenScan = prefixStart
        while parenScan > 0, isHorizontalWhitespace(ns.character(at: parenScan - 1)) {
            parenScan -= 1
        }
        if parenScan >= 4, ns.character(at: parenScan - 1) == 0x28 {
            let openParen = parenScan - 1
            var wordEnd = openParen
            while wordEnd > 0, isHorizontalWhitespace(ns.character(at: wordEnd - 1)) {
                wordEnd -= 1
            }
            if wordEnd >= 3 {
                let candidate = ns.substring(with: NSRange(location: wordEnd - 3, length: 3)).lowercased()
                let boundaryOK = wordEnd == 3 || !isIdentifierUnit(ns.character(at: wordEnd - 4), languageId: languageId)
                if candidate == "var", boundaryOK {
                    return CompletionTrigger(
                        receiver: "var(",
                        receiverRange: UTF16Range(location: wordEnd - 3, length: openParen - (wordEnd - 3) + 1),
                        separatorLocation: openParen,
                        prefix: prefix,
                        prefixRange: prefixRange
                    )
                }
            }
        }
        // Pseudo-class `:` or pseudo-element `::`.
        if prefixStart >= 1, ns.character(at: prefixStart - 1) == 0x3A {
            let isDouble = prefixStart >= 2 && ns.character(at: prefixStart - 2) == 0x3A
            let colonStart = isDouble ? prefixStart - 2 : prefixStart - 1
            return CompletionTrigger(
                receiver: isDouble ? "::" : ":",
                receiverRange: UTF16Range(location: colonStart, length: isDouble ? 2 : 1),
                separatorLocation: prefixStart - 1,
                prefix: prefix,
                prefixRange: prefixRange
            )
        }
        // Property value after `: ` or `:\t`.
        if prefixStart == caret, caret >= 2 {
            let last = ns.character(at: caret - 1)
            let prev = ns.character(at: caret - 2)
            if isHorizontalWhitespace(last), prev == 0x3A {
                return CompletionTrigger(
                    receiver: ":",
                    receiverRange: UTF16Range(location: caret - 2, length: 1),
                    separatorLocation: caret - 2,
                    prefix: "",
                    prefixRange: UTF16Range(location: caret, length: 0)
                )
            }
        }
        // Word prefix (skipping `.class` selectors unless explicit).
        if prefixStart < caret {
            if prefixStart >= 1, ns.character(at: prefixStart - 1) == 0x2E, !explicit {
                return nil
            }
            guard isIdentifierStartUnit(ns.character(at: prefixStart), languageId: languageId),
                  caret == length || !isIdentifierUnit(ns.character(at: caret), languageId: languageId) else {
                return nil
            }
            return CompletionTrigger(
                receiver: "",
                receiverRange: UTF16Range(location: prefixStart, length: 0),
                separatorLocation: prefixStart - 1,
                prefix: prefix,
                prefixRange: prefixRange
            )
        }
        if explicit {
            return CompletionTrigger(
                receiver: "",
                receiverRange: UTF16Range(location: caret, length: 0),
                separatorLocation: caret - 1,
                prefix: "",
                prefixRange: UTF16Range(location: caret, length: 0)
            )
        }
        return nil
    }

    private static func hasBoundarySuffix(_ before: String, token: String) -> Bool {
        guard before.hasSuffix(token) else { return false }
        guard let prior = before.dropLast(token.count).last else { return true }
        guard let first = token.first, first.isLetter else { return true }
        return !prior.isLetter && !prior.isNumber && prior != "_"
    }

    private static func isHorizontalWhitespace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09
    }

    private static func isAnyWhitespace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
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

    public static func isValidPrefix(_ prefix: String, languageId: String = "csharp") -> Bool {
        if prefix.isEmpty { return true }
        let fam = family(for: languageId)
        var units = prefix.utf16[...]
        if fam == .markup, units.first == 0x2F {
            units = units.dropFirst()
        } else if fam == .stylesheet, units.first == 0x40 {
            units = units.dropFirst()
        }
        return units.allSatisfy { isIdentifierUnit($0, languageId: languageId) }
    }

    public static func isIdentifierUnit(_ unit: unichar, languageId: String = "csharp") -> Bool {
        if unit == 0x5F { return true }
        if unit >= 0x30, unit <= 0x39 { return true }
        if unit >= 0x41, unit <= 0x5A { return true }
        if unit >= 0x61, unit <= 0x7A { return true }
        if unit >= 0x80 { return true }
        let fam = family(for: languageId)
        if unit == 0x2D, fam == .markup || fam == .stylesheet { return true }
        if unit == 0x24, fam == .script { return true }
        return false
    }

    public static func isIdentifierStartUnit(_ unit: unichar, languageId: String = "csharp") -> Bool {
        if unit == 0x5F { return true }
        if unit >= 0x41, unit <= 0x5A { return true }
        if unit >= 0x61, unit <= 0x7A { return true }
        if unit >= 0x80 { return true }
        let fam = family(for: languageId)
        if unit == 0x2D, fam == .stylesheet { return true }
        if unit == 0x24, fam == .script { return true }
        return false
    }
}
