import Foundation

/// Lightweight pure-Swift syntax tokenizer that converts UTF-8 source text into
/// numbered `CodeLine` values for the Workbench editors (`#47`, `#48`).
///
/// The tokenizer is pure Swift and runs without any language service. Besides
/// whole-document tokenization it exposes an incremental API that re-tokenizes
/// only the edited line range and any following lines whose entry state
/// changed (for example when a multiline block comment is opened or closed).
public enum SourceSyntaxTokenizer {
    package static let maximumDocumentByteCount = 256 * 1024

    public enum Language: Sendable, Equatable, Hashable {
        case csharp
        case razor
        case swift
        case rust
        case json
        case yaml
        case markdown
        case typescript
        case xml
        case plain

        /// Resolves a lexer from a file extension using the shared
        /// `DocumentLanguage` resolver (`#47`).
        public init(fileExtension: String) {
            let normalized = fileExtension
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            self.init(fileName: "file.\(normalized)")
        }

        public init(fileName: String) {
            self.init(documentLanguage: DocumentLanguage(fileName: fileName))
        }

        public init(documentLanguage: DocumentLanguage) {
            switch documentLanguage {
            case .csharp:
                self = .csharp
            case .razor:
                self = .razor
            case .swift:
                self = .swift
            case .rust:
                self = .rust
            case .json:
                self = .json
            case .yaml:
                self = .yaml
            case .markdown:
                self = .markdown
            case .typescript:
                self = .typescript
            case .xml, .msbuild:
                self = .xml
            case .solution, .plainText, .git, .editorConfig, .fsharp, .visualBasic:
                self = .plain
            }
        }
    }

    /// Cross-line lexer state carried from one logical line to the next.
    public struct TokenizerState: Sendable, Equatable {
        public var blockCommentDepth: Int = 0
        public var inMarkdownFence: Bool = false
        public var inXMLComment: Bool = false
        public var inRazorComment: Bool = false

        public init() {}
    }

    /// A full tokenization result: the numbered lines plus the entry state of
    /// every line (`lineStates.count == lines.count + 1`; the final element is
    /// the state after the last line).
    public struct Tokenization: Sendable, Equatable {
        public let lines: [CodeLine]
        public let lineStates: [TokenizerState]

        public init(lines: [CodeLine], lineStates: [TokenizerState]) {
            self.lines = lines
            self.lineStates = lineStates
        }
    }

    /// Result of an incremental re-tokenization.
    public struct IncrementalTokenization: Sendable, Equatable {
        public let tokenization: Tokenization
        /// Zero-based range of lines in the new document whose tokens were
        /// recomputed (the edited lines plus any lines whose entry state
        /// changed). Lines after this range reuse the previous tokens.
        public let changedLines: Range<Int>

        public init(tokenization: Tokenization, changedLines: Range<Int>) {
            self.tokenization = tokenization
            self.changedLines = changedLines
        }

        public var lines: [CodeLine] { tokenization.lines }
    }

    // MARK: - Public whole-document API

    public static func tokenize(text: String, fileExtension: String) -> [CodeLine] {
        tokenizeDocument(text: text, language: Language(fileExtension: fileExtension)).lines
    }

    public static func tokenize(text: String, fileName: String) -> [CodeLine] {
        tokenizeDocument(text: text, language: Language(fileName: fileName)).lines
    }

    public static func tokenize(text: String, language: Language) -> [CodeLine] {
        tokenizeDocument(text: text, language: language).lines
    }

    public static func tokenize(text: String, documentLanguage: DocumentLanguage) -> [CodeLine] {
        tokenizeDocument(
            text: text,
            language: Language(documentLanguage: documentLanguage)
        ).lines
    }

    public static func tokenizeDocument(text: String, language: Language) -> Tokenization {
        tokenizeDocument(
            text: text,
            language: language,
            lineStarts: lineStarts(in: text)
        )
    }

    public static func tokenizeDocument(text: String, fileName: String) -> Tokenization {
        tokenizeDocument(text: text, language: Language(fileName: fileName))
    }

    public static func tokenizeDocument(text: String, documentLanguage: DocumentLanguage) -> Tokenization {
        tokenizeDocument(text: text, language: Language(documentLanguage: documentLanguage))
    }

    private static func tokenizeDocument(
        text: String,
        language: Language,
        lineStarts starts: [Int]
    ) -> Tokenization {
        guard !text.isEmpty else {
            return Tokenization(lines: [], lineStates: [TokenizerState()])
        }
        let ns = text as NSString
        let count = tokenLineCount(text: text, lineStarts: starts)
        var state = TokenizerState()
        var lines: [CodeLine] = []
        lines.reserveCapacity(count)
        var states: [TokenizerState] = []
        states.reserveCapacity(count + 1)
        states.append(state)

        for index in 0..<count {
            let expanded = expandedLine(at: index, in: ns, lineStarts: starts)
            let tokens = tokenizeLine(expanded, language: language, state: &state)
            lines.append(CodeLine(number: index + 1, tokens: tokens))
            states.append(state)
        }
        return Tokenization(lines: lines, lineStates: states)
    }

    // MARK: - Incremental API

    /// Re-tokenizes only the affected lines given the previous tokenization
    /// and the edited line range in the new document.
    ///
    /// Lines before `editedLineRange` are reused untouched. Lines from the
    /// edited range forward are re-tokenized until a line's source text and
    /// resulting lexer state both match the previous tokenization at the
    /// shifted position; the remaining tail is reused. This propagates
    /// multiline comment and code-fence boundaries without re-tokenizing the
    /// whole document.
    ///
    /// - Parameters:
    ///   - previous: The tokenization before the edit.
    ///   - text: The complete new document text.
    ///   - language: The lexer language (must match the previous language for
    ///     reuse to be valid; callers should use `tokenizeDocument` after a
    ///     language change).
    ///   - editedLineRange: Zero-based line range in the new document covering
    ///     the lines touched by the edit (clamped to the tokenized lines).
    ///   - lineStarts: Optional precomputed UTF-16 line starts for `text`,
    ///     allowing callers that maintain them incrementally to avoid a full
    ///     scan.
    public static func tokenizeIncrementally(
        previous: Tokenization,
        text: String,
        language: Language,
        editedLineRange: Range<Int>,
        lineStarts precomputedLineStarts: [Int]? = nil
    ) -> IncrementalTokenization {
        guard !text.isEmpty else {
            return IncrementalTokenization(
                tokenization: Tokenization(lines: [], lineStates: [TokenizerState()]),
                changedLines: 0..<0
            )
        }
        let ns = text as NSString
        let starts = precomputedLineStarts ?? lineStarts(in: text)
        let newLineCount = tokenLineCount(text: text, lineStarts: starts)
        let oldLineCount = previous.lines.count
        let delta = newLineCount - oldLineCount

        let start = max(0, min(editedLineRange.lowerBound, newLineCount))
        let end = max(start, min(editedLineRange.upperBound, newLineCount))

        var lines: [CodeLine] = []
        lines.reserveCapacity(newLineCount)
        var states: [TokenizerState] = []
        states.reserveCapacity(newLineCount + 1)

        let prefixEnd = min(start, oldLineCount)
        if prefixEnd > 0 {
            lines.append(contentsOf: previous.lines[0..<prefixEnd])
            states.append(contentsOf: previous.lineStates[0..<prefixEnd])
        }
        // If the caller's range starts past the previous token line count,
        // assume the extra lines were empty lines that produced no change;
        // any missing lines are tokenized below.
        if lines.count < start {
            for index in lines.count..<start {
                let expanded = expandedLine(at: index, in: ns, lineStarts: starts)
                lines.append(CodeLine(number: index + 1, tokens: expanded.isEmpty ? [] : [SyntaxToken(expanded, .plain)]))
                states.append(previous.lineStates.last ?? TokenizerState())
            }
        }
        let seedIndex = min(start, previous.lineStates.count - 1)
        var state = previous.lineStates.isEmpty
            ? TokenizerState()
            : previous.lineStates[seedIndex]
        states.append(state)

        var index = start
        var changedEnd = start
        while index < newLineCount {
            if index >= end {
                let oldIndex = index - delta
                if oldIndex >= 0, oldIndex < oldLineCount,
                   state == previous.lineStates[oldIndex],
                   lineMatches(
                       previousLine: previous.lines[oldIndex],
                       newLineIndex: index,
                       text: ns,
                       lineStarts: starts
                   ) {
                    // Converged: the old line and everything after it tokenize
                    // identically, so reuse their tokens and renumber them.
                    var renumber = index + 1
                    for oldLineIndex in oldIndex..<oldLineCount {
                        let oldLine = previous.lines[oldLineIndex]
                        lines.append(
                            CodeLine(
                                number: renumber,
                                tokens: oldLine.tokens,
                                isFoldable: oldLine.isFoldable
                            )
                        )
                        states.append(previous.lineStates[oldLineIndex + 1])
                        renumber += 1
                    }
                    index = newLineCount
                    break
                }
            }
            let expanded = expandedLine(at: index, in: ns, lineStarts: starts)
            let tokens = tokenizeLine(expanded, language: language, state: &state)
            lines.append(CodeLine(number: index + 1, tokens: tokens))
            states.append(state)
            index += 1
            changedEnd = index
        }

        return IncrementalTokenization(
            tokenization: Tokenization(lines: lines, lineStates: states),
            changedLines: start..<changedEnd
        )
    }

    private static func lineMatches(
        previousLine: CodeLine,
        newLineIndex: Int,
        text: NSString,
        lineStarts starts: [Int]
    ) -> Bool {
        let raw = rawLine(at: newLineIndex, in: text, lineStarts: starts)
        if raw.utf8.contains(0x09) { // tab
            let expanded = raw.replacingOccurrences(of: "\t", with: "    ")
            return previousLine.tokens.map(\.text).joined() == expanded
        }
        return previousLine.tokens.map(\.text).joined() == raw
    }

    // MARK: - Line splitting

    /// UTF-16 start offset of every logical line. CRLF counts as one break,
    /// standalone CR and LF each count as one break, and a trailing break
    /// yields a final empty line.
    public static func lineStarts(in text: String) -> [Int] {
        let ns = text as NSString
        let length = ns.length
        var starts = [0]
        var index = 0
        while index < length {
            let unit = ns.character(at: index)
            if unit == 0x000D {
                index += 1
                if index < length, ns.character(at: index) == 0x000A {
                    index += 1
                }
                starts.append(index)
            } else if unit == 0x000A {
                index += 1
                starts.append(index)
            } else {
                index += 1
            }
        }
        return starts
    }

    /// Number of logical lines produced by the tokenizer. Empty text has no
    /// lines; a trailing line break does not produce an extra tokenized line.
    private static func tokenLineCount(text: String, lineStarts starts: [Int]) -> Int {
        guard !text.isEmpty, !starts.isEmpty else { return 0 }
        let ns = text as NSString
        let last = ns.character(at: ns.length - 1)
        let endsWithBreak = last == 0x000A || last == 0x000D
        return max(0, starts.count - (endsWithBreak ? 1 : 0))
    }

    private static func rawLine(at index: Int, in ns: NSString, lineStarts starts: [Int]) -> String {
        guard index >= 0, index < starts.count else { return "" }
        let start = starts[index]
        var end = index + 1 < starts.count ? starts[index + 1] : ns.length
        if end - 2 >= start,
           ns.character(at: end - 2) == 0x000D,
           ns.character(at: end - 1) == 0x000A {
            end -= 2
        } else if end - 1 >= start {
            let last = ns.character(at: end - 1)
            if last == 0x000A || last == 0x000D {
                end -= 1
            }
        }
        let length = max(0, end - start)
        guard length > 0 else { return "" }
        return ns.substring(with: NSRange(location: start, length: length))
    }

    private static func expandedLine(at index: Int, in ns: NSString, lineStarts starts: [Int]) -> String {
        let raw = rawLine(at: index, in: ns, lineStarts: starts)
        guard !raw.isEmpty else { return "" }
        if raw.utf8.contains(0x09) {
            return raw.replacingOccurrences(of: "\t", with: "    ")
        }
        return raw
    }

    private static func tokenizeLine(
        _ expanded: String,
        language: Language,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        switch language {
        case .csharp:
            return tokenizeCLike(
                expanded,
                keywords: csharpKeywords,
                flowKeywords: csharpFlowKeywords,
                supportsNestedBlockComments: false,
                supportsCharLiterals: true,
                supportsAtAttributes: false,
                supportsVerbatimStrings: true,
                supportsMacros: false,
                blockCommentDepth: &state.blockCommentDepth
            )
        case .swift:
            return tokenizeCLike(
                expanded,
                keywords: swiftKeywords,
                flowKeywords: swiftFlowKeywords,
                supportsNestedBlockComments: true,
                supportsCharLiterals: false,
                supportsAtAttributes: true,
                supportsVerbatimStrings: false,
                supportsMacros: false,
                blockCommentDepth: &state.blockCommentDepth
            )
        case .rust:
            return tokenizeCLike(
                expanded,
                keywords: rustKeywords,
                flowKeywords: rustFlowKeywords,
                supportsNestedBlockComments: true,
                supportsCharLiterals: false,
                supportsAtAttributes: false,
                supportsVerbatimStrings: false,
                supportsMacros: true,
                blockCommentDepth: &state.blockCommentDepth
            )
        case .razor:
            return tokenizeRazor(expanded, state: &state)
        case .json:
            return tokenizeJSON(expanded)
        case .yaml:
            return tokenizeYAML(expanded)
        case .markdown:
            return tokenizeMarkdown(expanded, inFence: &state.inMarkdownFence)
        case .typescript:
            return tokenizeCLike(
                expanded,
                keywords: typescriptKeywords,
                flowKeywords: typescriptFlowKeywords,
                supportsNestedBlockComments: false,
                supportsCharLiterals: true,
                supportsAtAttributes: false,
                supportsVerbatimStrings: false,
                supportsMacros: false,
                blockCommentDepth: &state.blockCommentDepth
            )
        case .xml:
            return tokenizeXML(expanded, inComment: &state.inXMLComment)
        case .plain:
            return expanded.isEmpty ? [] : [SyntaxToken(expanded, .plain)]
        }
    }

    // MARK: - Token builder

    private struct TokenBuilder {
        private(set) var tokens: [SyntaxToken] = []

        mutating func append(_ text: String, _ kind: SyntaxToken.Kind) {
            guard !text.isEmpty else { return }
            if let last = tokens.last, last.kind == kind {
                tokens[tokens.count - 1] = SyntaxToken(last.text + text, kind)
            } else {
                tokens.append(SyntaxToken(text, kind))
            }
        }
    }

    // MARK: - C-family (C#, Swift, Rust)

    private static func tokenizeCLike(
        _ line: String,
        keywords: Set<String>,
        flowKeywords: Set<String>,
        supportsNestedBlockComments: Bool,
        supportsCharLiterals: Bool,
        supportsAtAttributes: Bool,
        supportsVerbatimStrings: Bool,
        supportsMacros: Bool,
        blockCommentDepth: inout Int
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if blockCommentDepth > 0 {
                let start = index
                while index < count && blockCommentDepth > 0 {
                    if supportsNestedBlockComments,
                       index + 1 < count,
                       chars[index] == "/",
                       chars[index + 1] == "*" {
                        blockCommentDepth += 1
                        index += 2
                    } else if index + 1 < count,
                              chars[index] == "*",
                              chars[index + 1] == "/" {
                        blockCommentDepth -= 1
                        index += 2
                    } else {
                        index += 1
                    }
                }
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            let ch = chars[index]

            // Line comment
            if ch == "/", index + 1 < count, chars[index + 1] == "/" {
                builder.append(String(chars[index..<count]), .comment)
                break
            }

            // Block comment start
            if ch == "/", index + 1 < count, chars[index + 1] == "*" {
                let start = index
                blockCommentDepth = 1
                index += 2
                while index < count && blockCommentDepth > 0 {
                    if supportsNestedBlockComments,
                       index + 1 < count,
                       chars[index] == "/",
                       chars[index + 1] == "*" {
                        blockCommentDepth += 1
                        index += 2
                    } else if index + 1 < count,
                              chars[index] == "*",
                              chars[index + 1] == "/" {
                        blockCommentDepth -= 1
                        index += 2
                    } else {
                        index += 1
                    }
                }
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            // C# verbatim / interpolated strings (@"...", $"...", $@"...", @$"...")
            if supportsVerbatimStrings,
               (ch == "@" || ch == "$") {
                var probe = index
                var isVerbatim = false
                while probe < count && (chars[probe] == "@" || chars[probe] == "$") {
                    if chars[probe] == "@" { isVerbatim = true }
                    probe += 1
                }
                if probe < count && chars[probe] == "\"" {
                    let start = index
                    index = probe + 1
                    while index < count {
                        if isVerbatim {
                            if chars[index] == "\"" {
                                if index + 1 < count && chars[index + 1] == "\"" {
                                    index += 2
                                    continue
                                }
                                index += 1
                                break
                            }
                            index += 1
                        } else {
                            if chars[index] == "\\", index + 1 < count {
                                index += 2
                                continue
                            }
                            if chars[index] == "\"" {
                                index += 1
                                break
                            }
                            index += 1
                        }
                    }
                    builder.append(String(chars[start..<index]), .string)
                    continue
                }
            }

            // Standard double-quoted string
            if ch == "\"" {
                let start = index
                index += 1
                while index < count {
                    if chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == "\"" {
                        index += 1
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
                continue
            }

            // Single-quoted char literal (C#)
            if supportsCharLiterals, ch == "'" {
                let start = index
                index += 1
                while index < count {
                    if chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == "'" {
                        index += 1
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
                continue
            }

            // Swift @Attribute
            if supportsAtAttributes,
               ch == "@",
               index + 1 < count,
               isIdentifierStart(chars[index + 1]) {
                let start = index
                index += 2
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .keyword)
                continue
            }

            // C# preprocessor directive at leading non-whitespace
            if supportsVerbatimStrings,
               ch == "#",
               chars[0..<index].allSatisfy({ $0 == " " || $0 == "\t" }) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .flow)
                continue
            }

            // Number literal
            if isDigit(ch) {
                let start = index
                index += 1
                if ch == "0", index < count,
                   chars[index] == "x" || chars[index] == "X"
                    || chars[index] == "b" || chars[index] == "B"
                    || chars[index] == "o" || chars[index] == "O" {
                    index += 1
                    while index < count && (isHexOrUnderscore(chars[index])) {
                        index += 1
                    }
                } else {
                    while index < count && (isDigit(chars[index]) || chars[index] == "_") {
                        index += 1
                    }
                    if index + 1 < count && chars[index] == "." && isDigit(chars[index + 1]) {
                        index += 1
                        while index < count && (isDigit(chars[index]) || chars[index] == "_") {
                            index += 1
                        }
                    }
                    // Optional numeric suffix (e.g., m, f, d, u32, f64, UL)
                    while index < count && isAsciiLetterOrDigit(chars[index]) {
                        index += 1
                    }
                }
                builder.append(String(chars[start..<index]), .number)
                continue
            }

            // Identifier / keyword / type / method
            if isIdentifierStart(ch) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                let word = String(chars[start..<index])
                let nextChar: Character? = index < count ? chars[index] : nil

                if flowKeywords.contains(word) {
                    builder.append(word, .flow)
                } else if keywords.contains(word) {
                    builder.append(word, .keyword)
                } else if supportsMacros && nextChar == "!" {
                    index += 1
                    builder.append(word + "!", .method)
                } else if nextChar == "(" {
                    builder.append(word, .method)
                } else if isInterfaceName(word, supportsInterfaceConvention: supportsVerbatimStrings) {
                    builder.append(word, .interface)
                } else if isPascalCaseType(word) {
                    builder.append(word, .type)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            builder.append(String(ch), .plain)
            index += 1
        }

        return builder.tokens
    }

    // MARK: - JSON

    private static func tokenizeJSON(_ line: String) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            let ch = chars[index]

            if ch == "\"" {
                let start = index
                index += 1
                while index < count {
                    if chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == "\"" {
                        index += 1
                        break
                    }
                    index += 1
                }
                var lookahead = index
                while lookahead < count && (chars[lookahead] == " " || chars[lookahead] == "\t") {
                    lookahead += 1
                }
                let isKey = lookahead < count && chars[lookahead] == ":"
                builder.append(String(chars[start..<index]), isKey ? .symbol : .string)
                continue
            }

            if isDigit(ch) || (ch == "-" && index + 1 < count && isDigit(chars[index + 1])) {
                let start = index
                index += 1
                while index < count && (isDigit(chars[index]) || chars[index] == "."
                    || chars[index] == "e" || chars[index] == "E"
                    || chars[index] == "+" || chars[index] == "-") {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .number)
                continue
            }

            if isIdentifierStart(ch) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                let word = String(chars[start..<index])
                if word == "true" || word == "false" || word == "null" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            builder.append(String(ch), .plain)
            index += 1
        }

        return builder.tokens
    }

    // MARK: - YAML

    private static func tokenizeYAML(_ line: String) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        // Leading whitespace
        while index < count && chars[index] == " " {
            builder.append(" ", .plain)
            index += 1
        }

        if index < count && chars[index] == "#" {
            builder.append(String(chars[index..<count]), .comment)
            return builder.tokens
        }

        // Optional list dash prefix ("- ")
        if index + 1 < count && chars[index] == "-" && chars[index + 1] == " " {
            builder.append("- ", .plain)
            index += 2
        }

        // Check for mapping key before ':'
        if index < count, chars[index] != "\"", chars[index] != "'" {
            var colonIndex: Int?
            var probe = index
            while probe < count {
                if chars[probe] == "#" && (probe == 0 || chars[probe - 1] == " ") {
                    break
                }
                if chars[probe] == ":" && (probe + 1 == count || chars[probe + 1] == " ") {
                    colonIndex = probe
                    break
                }
                probe += 1
            }
            if let colon = colonIndex, colon > index {
                builder.append(String(chars[index..<colon]), .symbol)
                builder.append(":", .plain)
                index = colon + 1
            }
        }

        // Tokenize remainder (values, strings, numbers, booleans, inline comments)
        while index < count {
            let ch = chars[index]

            if ch == "#" && (index == 0 || chars[index - 1] == " ") {
                builder.append(String(chars[index..<count]), .comment)
                break
            }

            if ch == "\"" || ch == "'" {
                let quote = ch
                let start = index
                index += 1
                while index < count {
                    if quote == "\"", chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == quote {
                        index += 1
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
                continue
            }

            if isDigit(ch) || (ch == "-" && index + 1 < count && isDigit(chars[index + 1])) {
                let start = index
                index += 1
                while index < count && (isDigit(chars[index]) || chars[index] == ".") {
                    index += 1
                }
                if index == count || chars[index] == " " || chars[index] == "," || chars[index] == "]" {
                    builder.append(String(chars[start..<index]), .number)
                } else {
                    builder.append(String(chars[start..<index]), .plain)
                }
                continue
            }

            if isIdentifierStart(ch) {
                let start = index
                index += 1
                while index < count && isIdentifierPart(chars[index]) {
                    index += 1
                }
                let word = String(chars[start..<index])
                let lower = word.lowercased()
                if lower == "true" || lower == "false" || lower == "null" || lower == "yes" || lower == "no" {
                    builder.append(word, .keyword)
                } else {
                    builder.append(word, .plain)
                }
                continue
            }

            builder.append(String(ch), .plain)
            index += 1
        }

        return builder.tokens
    }

    // MARK: - Markdown

    private static func tokenizeMarkdown(_ line: String, inFence: inout Bool) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let trimmed = line.drop(while: { $0 == " " })

        if trimmed.hasPrefix("```") {
            inFence.toggle()
            return [SyntaxToken(line, .comment)]
        }

        if inFence {
            return [SyntaxToken(line, .plain)]
        }

        if trimmed.hasPrefix("#") {
            return [SyntaxToken(line, .keyword)]
        }

        if trimmed.hasPrefix(">") {
            return [SyntaxToken(line, .comment)]
        }

        // Inline code spans (`...`)
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if chars[index] == "`" {
                let start = index
                index += 1
                while index < count && chars[index] != "`" {
                    index += 1
                }
                if index < count {
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
            } else {
                builder.append(String(chars[index]), .plain)
                index += 1
            }
        }

        return builder.tokens
    }

    // MARK: - Razor

    /// Lightweight mixed HTML + Razor lexer: tags, attributes, lazy `@* *@`
    /// comments, HTML comments and `@directive` / `@expression` transitions.
    /// It runs locally without a language server and keeps only comment state
    /// across lines so incremental edits converge on the same lines as XML.
    private static func tokenizeRazor(
        _ line: String,
        state: inout TokenizerState
    ) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if state.inRazorComment || state.inXMLComment {
                let start = index
                let end = state.inRazorComment ? Array("*@") : Array("-->")
                while index < count {
                    if chars[index...].starts(with: end) {
                        index += end.count
                        state.inRazorComment = false
                        state.inXMLComment = false
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            let ch = chars[index]

            // Razor comment `@* ... *@` (may span lines).
            if ch == "@", index + 1 < count, chars[index + 1] == "*" {
                let start = index
                state.inRazorComment = true
                index += 2
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            // HTML comment `<!-- ... -->`.
            if ch == "<",
               index + 3 < count,
               chars[index + 1] == "!",
               chars[index + 2] == "-",
               chars[index + 3] == "-" {
                let start = index
                state.inXMLComment = true
                index += 4
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            // `@directive` or `@Expression`.
            if ch == "@" {
                let start = index
                index += 1
                if index < count, isIdentifierStart(chars[index]) {
                    while index < count, isIdentifierPart(chars[index]) {
                        index += 1
                    }
                    builder.append(String(chars[start..<index]), .keyword)
                } else {
                    builder.append("@", .plain)
                }
                continue
            }

            // HTML tag.
            if ch == "<",
               index + 1 < count,
               chars[index + 1] == "/"
                   || chars[index + 1] == "!"
                   || isIdentifierStart(chars[index + 1]) {
                builder.append("<", .plain)
                index += 1
                if index < count, chars[index] == "/" {
                    builder.append("/", .plain)
                    index += 1
                }
                if index < count, isIdentifierStart(chars[index]) {
                    let start = index
                    while index < count, isXMLNamePart(chars[index]) {
                        index += 1
                    }
                    builder.append(String(chars[start..<index]), .keyword)
                }
                while index < count, chars[index] != ">" {
                    let c = chars[index]
                    if c == "\"" || c == "'" {
                        let quote = c
                        let start = index
                        index += 1
                        while index < count {
                            if chars[index] == quote {
                                index += 1
                                break
                            }
                            index += 1
                        }
                        builder.append(String(chars[start..<index]), .string)
                    } else if c == "@" {
                        let start = index
                        index += 1
                        if index < count, isIdentifierStart(chars[index]) {
                            while index < count, isIdentifierPart(chars[index]) {
                                index += 1
                            }
                        }
                        builder.append(String(chars[start..<index]), .keyword)
                    } else if isIdentifierStart(c) {
                        let start = index
                        while index < count, isXMLNamePart(chars[index]) {
                            index += 1
                        }
                        builder.append(String(chars[start..<index]), .symbol)
                    } else {
                        builder.append(String(c), .plain)
                        index += 1
                    }
                }
                if index < count {
                    builder.append(">", .plain)
                    index += 1
                }
                continue
            }

            // Quoted attribute/text string.
            if ch == "\"" || ch == "'" {
                let quote = ch
                let start = index
                index += 1
                while index < count {
                    if chars[index] == "\\", index + 1 < count {
                        index += 2
                        continue
                    }
                    if chars[index] == quote {
                        index += 1
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .string)
                continue
            }

            // Run of plain markup text until the next construct.
            let start = index
            index += 1
            while index < count {
                let next = chars[index]
                if next == "@" || next == "<" || next == "\"" || next == "'" {
                    break
                }
                index += 1
            }
            builder.append(String(chars[start..<index]), .plain)
        }

        return builder.tokens
    }

    // MARK: - XML (project and config files)

    private static func tokenizeXML(_ line: String, inComment: inout Bool) -> [SyntaxToken] {
        guard !line.isEmpty else { return [] }
        let chars = Array(line)
        let count = chars.count
        var index = 0
        var builder = TokenBuilder()

        while index < count {
            if inComment {
                let start = index
                while index < count {
                    if chars[index] == "-",
                       index + 2 < count,
                       chars[index + 1] == "-",
                       chars[index + 2] == ">" {
                        index += 3
                        inComment = false
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            // Comment start
            if chars[index] == "<",
               index + 3 < count,
               chars[index + 1] == "!",
               chars[index + 2] == "-",
               chars[index + 3] == "-" {
                let start = index
                index += 4
                inComment = true
                while index < count {
                    if chars[index] == "-",
                       index + 2 < count,
                       chars[index + 1] == "-",
                       chars[index + 2] == ">" {
                        index += 3
                        inComment = false
                        break
                    }
                    index += 1
                }
                builder.append(String(chars[start..<index]), .comment)
                continue
            }

            // Tag or declaration
            if chars[index] == "<" {
                builder.append("<", .plain)
                index += 1
                if index < count && chars[index] == "/" {
                    builder.append("/", .plain)
                    index += 1
                }
                if index < count && isIdentifierStart(chars[index]) {
                    let nameStart = index
                    while index < count && isXMLNamePart(chars[index]) {
                        index += 1
                    }
                    builder.append(String(chars[nameStart..<index]), .keyword)
                }
                while index < count && chars[index] != ">" {
                    let ch = chars[index]
                    if ch == "\"" || ch == "'" {
                        let quote = ch
                        let start = index
                        index += 1
                        while index < count {
                            if chars[index] == quote {
                                index += 1
                                break
                            }
                            index += 1
                        }
                        builder.append(String(chars[start..<index]), .string)
                    } else if isIdentifierStart(ch) {
                        let start = index
                        index += 1
                        while index < count && isXMLNamePart(chars[index]) {
                            index += 1
                        }
                        builder.append(String(chars[start..<index]), .symbol)
                    } else {
                        builder.append(String(ch), .plain)
                        index += 1
                    }
                }
                if index < count {
                    builder.append(">", .plain)
                    index += 1
                }
                continue
            }

            // Text content
            let start = index
            while index < count && chars[index] != "<" {
                index += 1
            }
            builder.append(String(chars[start..<index]), .plain)
        }

        return builder.tokens
    }

    // MARK: - Character & identifier helpers

    private static func isDigit(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return scalar.value >= 48 && scalar.value <= 57
    }

    private static func isAsciiLetterOrDigit(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
    }

    private static func isHexOrUnderscore(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102) || v == 95
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
    }

    private static func isIdentifierPart(_ ch: Character) -> Bool {
        isAsciiLetterOrDigit(ch)
    }

    private static func isXMLNamePart(_ ch: Character) -> Bool {
        isAsciiLetterOrDigit(ch) || ch == ":" || ch == "-" || ch == "."
    }

    private static func isPascalCaseType(_ word: String) -> Bool {
        guard let first = word.first,
              let firstScalar = first.unicodeScalars.first,
              first.unicodeScalars.count == 1,
              firstScalar.value >= 65 && firstScalar.value <= 90,
              word.count >= 2
        else {
            return false
        }
        return word.contains { ch in
            guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
            return scalar.value >= 97 && scalar.value <= 122
        }
    }

    private static func isInterfaceName(_ word: String, supportsInterfaceConvention: Bool) -> Bool {
        guard supportsInterfaceConvention, word.count >= 3, word.hasPrefix("I") else { return false }
        let chars = Array(word)
        guard let secondScalar = chars[1].unicodeScalars.first,
              chars[1].unicodeScalars.count == 1,
              secondScalar.value >= 65 && secondScalar.value <= 90
        else {
            return false
        }
        return isPascalCaseType(word)
    }

    // MARK: - Keyword tables

    private static let csharpFlowKeywords: Set<String> = [
        "await", "break", "case", "catch", "continue", "default", "do",
        "else", "finally", "for", "foreach", "goto", "if", "return",
        "switch", "throw", "try", "when", "while", "yield",
    ]

    private static let csharpKeywords: Set<String> = [
        "abstract", "as", "async", "base", "bool", "byte", "char", "checked",
        "class", "const", "decimal", "delegate", "double", "dynamic", "enum",
        "event", "explicit", "extern", "false", "file", "fixed", "float",
        "get", "implicit", "in", "init", "int", "interface", "internal", "is",
        "lock", "long", "nameof", "namespace", "new", "nint", "null", "nuint",
        "object", "operator", "out", "override", "params", "partial", "private",
        "protected", "public", "readonly", "record", "ref", "required", "sbyte",
        "scoped", "sealed", "set", "short", "sizeof", "static", "string",
        "struct", "this", "true", "typeof", "uint", "ulong", "unchecked",
        "unsafe", "ushort", "using", "var", "virtual", "void", "volatile",
        "where",
    ]

    private static let swiftFlowKeywords: Set<String> = [
        "async", "await", "break", "case", "catch", "continue", "default",
        "defer", "do", "else", "fallthrough", "for", "guard", "if", "repeat",
        "rethrows", "return", "switch", "throw", "throws", "try", "where",
        "while",
    ]

    private static let swiftKeywords: Set<String> = [
        "actor", "any", "as", "associatedtype", "borrowing", "class",
        "consuming", "convenience", "deinit", "didSet", "enum", "extension",
        "false", "fileprivate", "final", "func", "get", "import", "in",
        "indirect", "infix", "init", "inout", "internal", "is", "isolated",
        "lazy", "let", "mutating", "nil", "nonisolated", "nonmutating", "open",
        "operator", "override", "package", "postfix", "prefix", "private",
        "protocol", "public", "required", "Self", "self", "sending", "set",
        "some", "static", "struct", "subscript", "super", "true", "typealias",
        "unowned", "var", "weak", "willSet",
    ]

    private static let rustFlowKeywords: Set<String> = [
        "async", "await", "break", "continue", "else", "for", "if", "loop",
        "match", "return", "while", "yield",
    ]

    private static let rustKeywords: Set<String> = [
        "as", "bool", "char", "const", "crate", "dyn", "enum", "extern",
        "f32", "f64", "false", "fn", "i128", "i16", "i32", "i64", "i8", "impl",
        "in", "isize", "let", "mod", "move", "mut", "pub", "ref", "Self",
        "self", "static", "str", "struct", "super", "trait", "true", "type",
        "u128", "u16", "u32", "u64", "u8", "unsafe", "use", "usize", "where",
    ]

    private static let typescriptFlowKeywords: Set<String> = [
        "await", "break", "case", "catch", "continue", "default", "do",
        "else", "finally", "for", "if", "return", "switch", "throw", "try",
        "while", "yield",
    ]

    private static let typescriptKeywords: Set<String> = [
        "abstract", "any", "as", "bigint", "boolean", "class", "const",
        "constructor", "declare", "delete", "enum", "export", "extends",
        "false", "from", "function", "get", "implements", "import", "in",
        "infer", "instanceof", "interface", "is", "keyof", "let", "module",
        "namespace", "never", "new", "null", "number", "object", "of",
        "override", "private", "protected", "public", "readonly", "require",
        "satisfies", "set", "static", "string", "super", "symbol", "this",
        "true", "type", "typeof", "undefined", "unknown", "var", "void",
        "with",
    ]
}
