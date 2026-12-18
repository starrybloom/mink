import Foundation

/// Result of a pure line-oriented text transformation. All offsets are UTF-16
/// locations matching AppKit ranges. `replacementRange`/`replacementString`
/// let the native editor apply only the affected region instead of diffing the
/// entire document.
struct DocumentLineEdit: Equatable {
    let text: String
    let selection: NSRange
    let replacementRange: NSRange?
    let replacementString: String?
}

enum DocumentLineMoveDirection: Equatable, Sendable {
    case up
    case down
}

/// Pure line editing transformations for `#50`, `#51` and `#52`.
///
/// Each entry point parses only the lines touched by the selection (plus at
/// most one neighboring line for moves), preserves the document's existing
/// whitespace and line endings, and returns the complete new text together
/// with the updated selection.
enum DocumentLineEditing {
    // MARK: - #50 Toggle line comments

    /// Returns the line-comment prefix for a document's display language, or
    /// `nil` when the language has no line-comment convention.
    static func lineCommentToken(forLanguage language: String) -> String? {
        let normalized = language
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "c#", "csharp", "c-sharp", "f#", "fsharp", "swift", "rust",
             "java", "javascript", "js", "typescript", "ts", "kotlin",
             "go", "golang", "c", "c++", "cpp", "objective-c",
             "objective-c++", "scala", "dart", "zig", "groovy", "php":
            return "//"
        case "yaml", "yml", "python", "py", "ruby", "rb", "shell", "bash",
             "zsh", "sh", "powershell", "ps1", "perl", "r", "toml", "git",
             "gitignore", "editorconfig", "dockerfile", "makefile", "cmake",
             "solution":
            return "#"
        case "sql", "lua", "haskell", "elm":
            return "--"
        case "ini", "lisp", "clojure", "assembly", "asm":
            return ";"
        default:
            return nil
        }
    }

    static func toggleLineComment(
        in text: String,
        selection: NSRange,
        language: String
    ) -> DocumentLineEdit? {
        guard let prefix = lineCommentToken(forLanguage: language) else {
            return nil
        }
        let ns = text as NSString
        let length = ns.length
        let clamped = clampedRange(selection, length: length)
        let slices = touchedLineSlices(
            start: clamped.start,
            end: clamped.end,
            in: ns
        )
        guard let firstSlice = slices.first, let lastSlice = slices.last else {
            return nil
        }
        let prefixUnits = Array(prefix.utf16)

        struct LineInfo {
            let slice: LineSlice
            let indentLength: Int
            let isBlank: Bool
            let isCommented: Bool
        }

        let infos: [LineInfo] = slices.map { slice in
            let indentLength = indentationLength(of: slice, in: ns)
            let bodyLength = (slice.contentEnd - slice.start) - indentLength
            let bodyStart = slice.start + indentLength
            let isCommented = bodyLength >= prefixUnits.count
                && matchesPrefix(prefixUnits, in: ns, at: bodyStart, end: slice.contentEnd)
            return LineInfo(
                slice: slice,
                indentLength: indentLength,
                isBlank: bodyLength == 0,
                isCommented: isCommented
            )
        }

        let hasNonBlankLine = infos.contains { !$0.isBlank }
        let allCommented = hasNonBlankLine
            && infos.allSatisfy { $0.isBlank || $0.isCommented }

        let regionStart = firstSlice.start
        let regionEnd = lastSlice.breakEnd
        let regionLength = regionEnd - regionStart
        var replacement = ""
        replacement.reserveCapacity(regionLength)
        var edits: [TextEdit] = []

        for info in infos {
            let slice = info.slice
            let contentLength = slice.contentEnd - slice.start
            let bodyStart = slice.start + info.indentLength
            let bodyLength = contentLength - info.indentLength
            if allCommented {
                if info.isCommented {
                    var removalLength = prefixUnits.count
                    if bodyLength > prefixUnits.count,
                       ns.character(at: bodyStart + prefixUnits.count) == 0x0020 {
                        removalLength += 1
                    }
                    appendRange(
                        ns,
                        NSRange(location: slice.start, length: info.indentLength),
                        to: &replacement
                    )
                    appendRange(
                        ns,
                        NSRange(
                            location: bodyStart + removalLength,
                            length: bodyLength - removalLength
                        ),
                        to: &replacement
                    )
                    edits.append(TextEdit(
                        location: bodyStart,
                        oldLength: removalLength,
                        newLength: 0
                    ))
                } else {
                    appendRange(
                        ns,
                        NSRange(location: slice.start, length: contentLength),
                        to: &replacement
                    )
                }
            } else if info.isCommented {
                appendRange(
                    ns,
                    NSRange(location: slice.start, length: contentLength),
                    to: &replacement
                )
            } else {
                let token = info.isBlank ? prefix : prefix + " "
                appendRange(
                    ns,
                    NSRange(location: slice.start, length: info.indentLength),
                    to: &replacement
                )
                replacement += token
                appendRange(
                    ns,
                    NSRange(location: bodyStart, length: bodyLength),
                    to: &replacement
                )
                edits.append(TextEdit(
                    location: bodyStart,
                    oldLength: 0,
                    newLength: token.utf16.count
                ))
            }
            replacement += slice.lineBreak
        }

        let regionRange = NSRange(location: regionStart, length: regionLength)
        let newText = ns.replacingCharacters(in: regionRange, with: replacement)
        let newLength = length - regionLength + replacement.utf16.count
        let newSelection = mapRange(
            start: clamped.start,
            end: clamped.end,
            through: edits,
            newLength: newLength
        )
        let changed = replacement != ns.substring(with: regionRange)
        return DocumentLineEdit(
            text: newText,
            selection: newSelection,
            replacementRange: changed ? regionRange : nil,
            replacementString: changed ? replacement : nil
        )
    }

    // MARK: - #51 Move lines

    static func moveLines(
        in text: String,
        selection: NSRange,
        direction: DocumentLineMoveDirection
    ) -> DocumentLineEdit? {
        let ns = text as NSString
        let length = ns.length
        let clamped = clampedRange(selection, length: length)
        let blockSlices = touchedLineSlices(
            start: clamped.start,
            end: clamped.end,
            in: ns
        )
        guard let firstBlock = blockSlices.first,
              let lastBlock = blockSlices.last,
              !blockSlices.isEmpty else {
            return nil
        }

        let slices: [LineSlice]
        let newContents: [String]
        let newFirstIndex: Int
        let newLastIndex: Int

        switch direction {
        case .up:
            guard firstBlock.start > 0 else { return nil }
            let previousBounds = lineBounds(
                containing: firstBlock.start - 1,
                in: ns
            )
            let previousSlice = makeSlice(bounds: previousBounds, in: ns)
            slices = [previousSlice] + blockSlices
            let contents = slices.map(\.content)
            newContents = Array(contents.dropFirst()) + [contents[0]]
            newFirstIndex = 0
            newLastIndex = blockSlices.count - 1

        case .down:
            // A line has a neighbor below only when it has its own break.
            guard lastBlock.breakEnd > lastBlock.contentEnd else { return nil }
            let nextBounds = lineBounds(
                containing: min(lastBlock.breakEnd, length),
                in: ns
            )
            let nextSlice = makeSlice(bounds: nextBounds, in: ns)
            slices = blockSlices + [nextSlice]
            let contents = slices.map(\.content)
            var rotated = Array(contents.dropLast())
            rotated.insert(contents[contents.count - 1], at: 0)
            newContents = rotated
            newFirstIndex = 1
            newLastIndex = blockSlices.count
        }

        let regionStart = slices[0].start
        let regionEnd = slices[slices.count - 1].breakEnd
        let regionLength = regionEnd - regionStart
        var replacement = ""
        replacement.reserveCapacity(regionLength)
        for index in slices.indices {
            replacement += newContents[index]
            replacement += slices[index].lineBreak
        }

        var newLineStarts = [Int](repeating: 0, count: slices.count)
        var offset = regionStart
        for index in slices.indices {
            newLineStarts[index] = offset
            offset += newContents[index].utf16.count
                + slices[index].lineBreak.utf16.count
        }

        let startColumnOffset = clamped.start - firstBlock.start
        let endColumnOffset = clamped.end - lastBlock.start
        let rawStart = mapLineOffset(
            startColumnOffset,
            lineStart: newLineStarts[newFirstIndex],
            contentLength: newContents[newFirstIndex].utf16.count,
            breakLength: slices[newFirstIndex].lineBreak.utf16.count
        )
        let rawEnd = mapLineOffset(
            endColumnOffset,
            lineStart: newLineStarts[newLastIndex],
            contentLength: newContents[newLastIndex].utf16.count,
            breakLength: slices[newLastIndex].lineBreak.utf16.count
        )

        let regionRange = NSRange(location: regionStart, length: regionLength)
        let newText = ns.replacingCharacters(in: regionRange, with: replacement)
        let newLength = length - regionLength + replacement.utf16.count
        let finalStart = min(max(0, rawStart), newLength)
        let finalEnd = min(max(finalStart, rawEnd), newLength)
        let changed = replacement != ns.substring(with: regionRange)
        return DocumentLineEdit(
            text: newText,
            selection: NSRange(
                location: finalStart,
                length: finalEnd - finalStart
            ),
            replacementRange: changed ? regionRange : nil,
            replacementString: changed ? replacement : nil
        )
    }

    // MARK: - #52 Duplicate line or block

    static func duplicateLines(
        in text: String,
        selection: NSRange,
        lineEnding: String? = nil
    ) -> DocumentLineEdit? {
        let ns = text as NSString
        let length = ns.length
        let clamped = clampedRange(selection, length: length)
        let blockSlices = touchedLineSlices(
            start: clamped.start,
            end: clamped.end,
            in: ns
        )
        guard let firstBlock = blockSlices.first,
              let lastBlock = blockSlices.last,
              !blockSlices.isEmpty else {
            return nil
        }

        // Replace only the block's content (up to the last line's content end,
        // excluding its line break) with the block followed by its duplicate.
        let regionStart = firstBlock.start
        let regionEnd = lastBlock.contentEnd
        let regionLength = regionEnd - regionStart
        let regionRange = NSRange(location: regionStart, length: regionLength)
        let blockText = ns.substring(with: regionRange)

        let separator: String
        if !lastBlock.lineBreak.isEmpty {
            separator = lastBlock.lineBreak
        } else if let inferred = inferredLineEnding(before: lastBlock.start, in: ns) {
            separator = inferred
        } else if let lineEnding, !lineEnding.isEmpty {
            separator = lineEnding
        } else {
            separator = "\n"
        }

        let replacement = blockText + separator + blockText
        let separatorLength = separator.utf16.count
        let duplicateStart = regionStart + regionLength + separatorLength
        let newText = ns.replacingCharacters(in: regionRange, with: replacement)
        let newLength = length - regionLength + replacement.utf16.count

        let maxRelative = regionLength + lastBlock.breakLength
        let relativeStart = min(max(0, clamped.start - regionStart), maxRelative)
        let relativeEnd = min(
            max(relativeStart, clamped.end - regionStart),
            maxRelative
        )
        let finalStart = min(max(0, duplicateStart + relativeStart), newLength)
        let finalEnd = min(max(finalStart, duplicateStart + relativeEnd), newLength)
        return DocumentLineEdit(
            text: newText,
            selection: NSRange(
                location: finalStart,
                length: finalEnd - finalStart
            ),
            replacementRange: regionRange,
            replacementString: replacement
        )
    }

    // MARK: - Line scanning

    private struct LineBounds {
        let start: Int
        let contentEnd: Int
        let breakEnd: Int
    }

    private struct LineSlice {
        let start: Int
        let contentEnd: Int
        let breakEnd: Int
        let content: String
        let lineBreak: String

        var breakLength: Int { breakEnd - contentEnd }
    }

    private struct TextEdit {
        let location: Int
        let oldLength: Int
        let newLength: Int
    }

    private static func clampedRange(
        _ selection: NSRange,
        length: Int
    ) -> (start: Int, end: Int) {
        let rawStart = selection.location == NSNotFound ? length : selection.location
        let start = min(max(0, rawStart), length)
        let available = length - start
        let rangeLength = min(max(0, selection.length), available)
        return (start, start + rangeLength)
    }

    /// Locates the line containing `location`. A location between CR and LF
    /// still belongs to the line before the CRLF break; a location at the end
    /// of a document that ends with a break belongs to the final empty line.
    private static func lineBounds(
        containing rawLocation: Int,
        in ns: NSString
    ) -> LineBounds {
        let length = ns.length
        var location = min(max(0, rawLocation), length)
        if location > 0, location < length,
           ns.character(at: location - 1) == 0x000D,
           ns.character(at: location) == 0x000A {
            location -= 1
        }

        var start = location
        while start > 0 {
            let unit = ns.character(at: start - 1)
            if unit == 0x000A || unit == 0x000D { break }
            start -= 1
        }

        var contentEnd = start
        while contentEnd < length {
            let unit = ns.character(at: contentEnd)
            if unit == 0x000A || unit == 0x000D { break }
            contentEnd += 1
        }

        var breakEnd = contentEnd
        if contentEnd < length {
            if ns.character(at: contentEnd) == 0x000D {
                breakEnd = contentEnd + 1
                if breakEnd < length,
                   ns.character(at: breakEnd) == 0x000A {
                    breakEnd += 1
                }
            } else {
                breakEnd = contentEnd + 1
            }
        }
        return LineBounds(start: start, contentEnd: contentEnd, breakEnd: breakEnd)
    }

    private static func makeSlice(bounds: LineBounds, in ns: NSString) -> LineSlice {
        let contentRange = NSRange(
            location: bounds.start,
            length: bounds.contentEnd - bounds.start
        )
        let breakRange = NSRange(
            location: bounds.contentEnd,
            length: bounds.breakEnd - bounds.contentEnd
        )
        return LineSlice(
            start: bounds.start,
            contentEnd: bounds.contentEnd,
            breakEnd: bounds.breakEnd,
            content: contentRange.length > 0 ? ns.substring(with: contentRange) : "",
            lineBreak: breakRange.length > 0 ? ns.substring(with: breakRange) : ""
        )
    }

    /// Collects every complete logical line touched by a selection. A
    /// non-empty selection ending exactly at the start of a line excludes that
    /// next line.
    private static func touchedLineSlices(
        start: Int,
        end: Int,
        in ns: NSString
    ) -> [LineSlice] {
        let length = ns.length
        let firstBounds = lineBounds(containing: start, in: ns)
        let lastBounds: LineBounds
        if end > start {
            lastBounds = lineBounds(containing: end - 1, in: ns)
        } else {
            lastBounds = firstBounds
        }

        var slices: [LineSlice] = []
        var bounds = firstBounds
        while true {
            slices.append(makeSlice(bounds: bounds, in: ns))
            if bounds.start >= lastBounds.start { break }
            guard bounds.breakEnd > bounds.contentEnd else { break }
            let next = lineBounds(containing: min(bounds.breakEnd, length), in: ns)
            guard next.start > bounds.start else { break }
            bounds = next
        }
        return slices
    }

    private static func indentationLength(of slice: LineSlice, in ns: NSString) -> Int {
        let contentLength = slice.contentEnd - slice.start
        var length = 0
        while length < contentLength {
            let unit = ns.character(at: slice.start + length)
            if unit == 0x0020 || unit == 0x0009 {
                length += 1
            } else {
                break
            }
        }
        return length
    }

    private static func matchesPrefix(
        _ prefixUnits: [UInt16],
        in ns: NSString,
        at location: Int,
        end: Int
    ) -> Bool {
        guard location + prefixUnits.count <= end else { return false }
        for (offset, unit) in prefixUnits.enumerated() {
            if ns.character(at: location + offset) != unit {
                return false
            }
        }
        return true
    }

    private static func appendRange(
        _ ns: NSString,
        _ range: NSRange,
        to string: inout String
    ) {
        guard range.length > 0 else { return }
        string += ns.substring(with: range)
    }

    /// Infers the line-ending style immediately preceding the line at
    /// `location`. Used when duplicating a final line that has no terminator.
    private static func inferredLineEnding(
        before location: Int,
        in ns: NSString
    ) -> String? {
        guard location > 0, location <= ns.length else { return nil }
        let lastUnit = ns.character(at: location - 1)
        if lastUnit == 0x000A {
            if location >= 2, ns.character(at: location - 2) == 0x000D {
                return "\r\n"
            }
            return "\n"
        }
        if lastUnit == 0x000D {
            return "\r"
        }
        return nil
    }

    // MARK: - Selection mapping

    private static func mapLineOffset(
        _ offset: Int,
        lineStart: Int,
        contentLength: Int,
        breakLength: Int
    ) -> Int {
        if offset <= contentLength {
            return lineStart + offset
        }
        if breakLength == 0 {
            return lineStart + contentLength
        }
        return lineStart + contentLength + breakLength
    }

    private static func mapRange(
        start: Int,
        end: Int,
        through edits: [TextEdit],
        newLength: Int
    ) -> NSRange {
        var s = start
        var e = end
        for edit in edits.sorted(by: { $0.location > $1.location }) {
            let p = edit.location
            if edit.oldLength == 0 {
                let inserted = edit.newLength
                if p < s {
                    s += inserted
                    e += inserted
                } else if p == s {
                    if e > s {
                        e += inserted
                    }
                } else if p < e {
                    e += inserted
                }
            } else {
                let oldEnd = p + edit.oldLength
                let delta = edit.newLength - edit.oldLength
                if e <= p {
                    continue
                } else if s >= oldEnd {
                    s += delta
                    e += delta
                } else if s <= p && e >= oldEnd {
                    e += delta
                } else if s <= p {
                    e = p
                } else if s < oldEnd && e >= oldEnd {
                    s = p
                    e += delta
                } else if s >= p && e <= oldEnd {
                    s = p
                    e = p
                } else {
                    if s > p { s = max(p, s + delta) }
                    if e > p { e = max(p, e + delta) }
                }
            }
        }
        let clampedStart = min(max(0, s), newLength)
        let clampedEnd = min(max(clampedStart, e), newLength)
        return NSRange(
            location: clampedStart,
            length: clampedEnd - clampedStart
        )
    }
}
