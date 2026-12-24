import Foundation

/// A symbol entry in a document's source-order outline (`#54`).
public struct DocumentOutlineEntry: Identifiable, Equatable, Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case namespace
        case module
        case type
        case interface
        case enumType
        case method
        case constructor
        case property
        case field
        case event
        case heading

        /// Kind iconography mirrors the editor symbol-path breadcrumbs.
        public var breadcrumbIcon: BreadcrumbSegment.Icon {
            switch self {
            case .namespace, .module:
                return .folder
            case .type, .interface, .enumType, .property, .field, .event, .heading:
                return .symbol
            case .method, .constructor:
                return .method
            }
        }

        /// Containers render with the navigator's bold row weight.
        public var isContainer: Bool {
            switch self {
            case .namespace, .module, .type, .interface, .enumType:
                return true
            case .method, .constructor, .property, .field, .event, .heading:
                return false
            }
        }
    }

    struct Signature: Hashable, Sendable {
        struct Parameter: Hashable, Sendable {
            let type: String
            let name: String
            let line: Int
            let column: Int
        }

        var type: String?
        var parameters: [Parameter]?
        var isPrivate = false
        var isRecord = false
    }

    var signature = Signature()
    var breadcrumbTitle: String {
        guard let parameters = signature.parameters else { return name }
        return name + "(" + parameters.map(\.type).joined(separator: ", ") + ")"
    }

    public let id: String
    public let name: String
    public let kind: Kind
    /// 1-based source line of the declaration name.
    public let line: Int
    /// 1-based source column of the declaration name.
    public let column: Int
    /// Identity of the enclosing entry, when nested.
    public let parentID: String?
    public let children: [DocumentOutlineEntry]
    /// Markdown heading depth (1...6), or `nil` for non-heading entries.
    public let headingLevel: Int?

    public init(
        id: String,
        name: String,
        kind: Kind,
        line: Int,
        column: Int,
        parentID: String? = nil,
        children: [DocumentOutlineEntry] = [],
        headingLevel: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.line = line
        self.column = column
        self.parentID = parentID
        self.children = children
        self.headingLevel = headingLevel
    }

    public var hasChildren: Bool { !children.isEmpty }
}

/// A flattened, render-ready outline row.
public struct DocumentOutlineRow: Identifiable, Equatable, Sendable {
    public let entry: DocumentOutlineEntry
    public let depth: Int
    public let hasChildren: Bool
    public let isExpanded: Bool
    var endsBranch = false

    public var id: String { entry.id }

    public init(entry: DocumentOutlineEntry, depth: Int, hasChildren: Bool, isExpanded: Bool) {
        self.entry = entry
        self.depth = depth
        self.hasChildren = hasChildren
        self.isExpanded = isExpanded
    }
}

/// The hierarchical symbol outline derived from plain source text.
public struct DocumentOutline: Equatable, Sendable {
    /// Top-level entries in source order.
    public let entries: [DocumentOutlineEntry]

    public init(entries: [DocumentOutlineEntry] = []) {
        self.entries = entries
    }

    public static let empty = DocumentOutline()

    public var isEmpty: Bool { entries.isEmpty }

    /// Number of Markdown headings in the outline.
    public var markdownHeadingCount: Int {
        var count = 0
        func visit(_ entries: [DocumentOutlineEntry]) {
            for entry in entries {
                if entry.kind == .heading { count += 1 }
                visit(entry.children)
            }
        }
        visit(entries)
        return count
    }

    /// Compact Markdown heading-level range label, e.g. `"H1–H3"`, `"H2"`, or
    /// `nil` when the outline has no Markdown headings.
    public var markdownLevelRangeLabel: String? {
        var minimum: Int?
        var maximum: Int?
        func visit(_ entries: [DocumentOutlineEntry]) {
            for entry in entries {
                if entry.kind == .heading, let level = entry.headingLevel {
                    minimum = min(minimum ?? level, level)
                    maximum = max(maximum ?? level, level)
                }
                visit(entry.children)
            }
        }
        visit(entries)
        guard let minimum, let maximum else { return nil }
        if minimum == maximum { return "H\(minimum)" }
        return "H\(minimum)–H\(maximum)"
    }

    /// Languages that have a source outline. No language service is required.
    public static func supports(_ language: DocumentLanguage) -> Bool {
        switch language {
        case .csharp, .swift, .rust, .markdown:
            return true
        default:
            return false
        }
    }

    /// Parses `text` in one pass over its UTF-8 bytes, deriving the declaration
    /// hierarchy in source order. Unsupported languages return `.empty`.
    public static func parse(_ text: String, language: DocumentLanguage) -> DocumentOutline {
        switch language {
        case .csharp:
            return CSharpOutlineParser.parse(text)
        case .swift:
            return SimpleOutlineParser.parse(text, language: .swift)
        case .rust:
            return SimpleOutlineParser.parse(text, language: .rust)
        case .markdown:
            return MarkdownOutlineParser.parse(text)
        default:
            return .empty
        }
    }

    /// Derives the outline from the document's current source, including any
    /// unsaved editable text. Display-only documents reconstruct text from
    /// their `codeLines` using the same fallback as the native editor.
    ///
    /// `language` lets the workbench pass the plugin-effective language so a
    /// disabled plugin removes its outline contribution without changing the
    /// document's identity.
    public static func derive(
        from document: WorkbenchDocument,
        language: DocumentLanguage? = nil
    ) -> DocumentOutline {
        let (text, _) = DocumentEditorText.resolvedText(for: document)
        return parse(text, language: language ?? document.documentLanguage)
    }

    /// Flattens the tree into pre-order rows, hiding descendants of collapsed
    /// entries. Entries are expanded by default.
    public func visibleRows(
        collapsedIDs: Set<String> = [],
        query: String = "",
        hiddenKinds: Set<DocumentOutlineEntry.Kind> = []
    ) -> [DocumentOutlineRow] {
        let filtering = !query.isEmpty || !hiddenKinds.isEmpty
        var rows: [DocumentOutlineRow] = []
        rows.reserveCapacity(entries.count)
        func visit(_ entries: [DocumentOutlineEntry], depth: Int) {
            var lastSibling: Int?
            for entry in entries {
                let start = rows.count
                let hasChildren = !entry.children.isEmpty
                let isExpanded = hasChildren && !collapsedIDs.contains(entry.id)
                rows.append(
                    DocumentOutlineRow(
                        entry: entry,
                        depth: depth,
                        hasChildren: hasChildren,
                        isExpanded: isExpanded
                    )
                )
                if isExpanded || filtering {
                    visit(entry.children, depth: depth + 1)
                }
                if filtering {
                    let matchedChildren = rows.count > start + 1
                    if !matchedChildren && (hiddenKinds.contains(entry.kind)
                        || (!query.isEmpty && !entry.name.localizedCaseInsensitiveContains(query))) {
                        rows.removeLast()
                    } else if matchedChildren && !isExpanded {
                        rows.removeSubrange((start + 1)...)
                    }
                }
                if rows.count > start { lastSibling = start }
            }
            if let lastSibling { rows[lastSibling].endsBranch = true }
        }
        visit(entries, depth: 0)
        return rows
    }

    func path(at line: Int, column: Int) -> [DocumentOutlineEntry] {
        var path: [DocumentOutlineEntry] = []
        var siblings = entries
        while !siblings.isEmpty {
            var match: DocumentOutlineEntry?
            for entry in siblings {
                if entry.line > line { break }
                // Leading indentation belongs to the first declaration on that line.
                if entry.line == line && entry.column > column {
                    if match?.line != line && path.last?.line != line { match = entry }
                    break
                }
                match = entry
            }
            guard let entry = match else { break }
            path.append(entry)
            siblings = entry.children
        }
        return path
    }

    /// Finds the deepest entry declared on a 1-based source line.
    public func entry(onLine line: Int) -> DocumentOutlineEntry? {
        var match: DocumentOutlineEntry?
        func search(_ entries: [DocumentOutlineEntry]) {
            for entry in entries {
                if entry.line == line { match = entry }
                search(entry.children)
            }
        }
        search(entries)
        return match
    }

    /// Finds an entry by its stable identity.
    public func entry(withID id: String) -> DocumentOutlineEntry? {
        func search(_ entries: [DocumentOutlineEntry]) -> DocumentOutlineEntry? {
            for entry in entries {
                if entry.id == id { return entry }
                if let match = search(entry.children) { return match }
            }
            return nil
        }
        return search(entries)
    }
}

// MARK: - Shared construction

private struct OutlineFlatEntry {
    let signature: DocumentOutlineEntry.Signature
    let path: String
    let name: String
    let kind: DocumentOutlineEntry.Kind
    let line: Int
    let column: Int
    let parentIndex: Int?
    let headingLevel: Int?
}

/// Accumulates source-order declarations and builds the nested outline once.
/// Entry identities combine the parent path with the source position so
/// repeated member names under different parents or at different positions
/// remain distinct.
private struct OutlineBuilder {
    private var flat: [OutlineFlatEntry] = []

    mutating func add(
        name: String,
        kind: DocumentOutlineEntry.Kind,
        line: Int,
        column: Int,
        parentIndex: Int?,
        signature: DocumentOutlineEntry.Signature = .init(),
        headingLevel: Int? = nil
    ) -> Int {
        let parentPath = parentIndex.flatMap { index -> String? in
            flat.indices.contains(index) ? flat[index].path : nil
        } ?? ""
        let segment = "\(kind.rawValue):\(name)@\(line):\(column)"
        let path = parentPath.isEmpty ? segment : "\(parentPath)/\(segment)"
        flat.append(
            OutlineFlatEntry(
                signature: signature,
                path: path,
                name: name,
                kind: kind,
                line: line,
                column: column,
                parentIndex: parentIndex,
                headingLevel: headingLevel
            )
        )
        return flat.count - 1
    }

    func build() -> DocumentOutline {
        guard !flat.isEmpty else { return .empty }
        var children = [[Int]](repeating: [], count: flat.count)
        var roots: [Int] = []
        roots.reserveCapacity(flat.count)
        for index in flat.indices {
            if let parent = flat[index].parentIndex,
               parent >= 0,
               parent < flat.count {
                children[parent].append(index)
            } else {
                roots.append(index)
            }
        }

        func makeEntry(_ index: Int) -> DocumentOutlineEntry {
            let item = flat[index]
            let parentID = item.parentIndex.flatMap { parent -> String? in
                flat.indices.contains(parent) ? flat[parent].path : nil
            }
            let nested = children[index].map(makeEntry)
            var entry = DocumentOutlineEntry(
                id: item.path,
                name: item.name,
                kind: item.kind,
                line: item.line,
                column: item.column,
                parentID: parentID,
                children: nested,
                headingLevel: item.headingLevel
            )
            entry.signature = item.signature
            return entry
        }

        return DocumentOutline(entries: roots.map(makeEntry))
    }
}

private func outlineScalarColumn(
    _ bytes: UnsafeBufferPointer<UInt8>,
    lineStart: Int,
    offset: Int
) -> Int {
    var column = 1
    var index = lineStart
    while index < offset && index < bytes.count {
        if bytes[index] & 0xC0 != 0x80 {
            column += 1
        }
        index += 1
    }
    return column
}

private func outlineTokenEquals(
    _ bytes: UnsafeBufferPointer<UInt8>,
    start: Int,
    length: Int,
    _ literal: StaticString
) -> Bool {
    let expected = literal.utf8CodeUnitCount
    guard length == expected else { return false }
    if bytes[start] == 0x40 { return false }
    return literal.withUTF8Buffer { buffer in
        for offset in 0..<expected where bytes[start + offset] != buffer[offset] {
            return false
        }
        return true
    }
}

private func outlineIsIdentifierStart(_ byte: UInt8) -> Bool {
    (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
        || byte == 0x5F
        || byte >= 0x80
}

private func outlineIsIdentifierContinue(_ byte: UInt8) -> Bool {
    outlineIsIdentifierStart(byte) || (byte >= 0x30 && byte <= 0x39)
}

private func outlineDecode(
    _ bytes: UnsafeBufferPointer<UInt8>,
    start: Int,
    length: Int
) -> String {
    var adjustedStart = start
    var adjustedLength = length
    if adjustedLength > 0 && bytes[adjustedStart] == 0x40 {
        adjustedStart += 1
        adjustedLength -= 1
    }
    guard adjustedLength > 0 else { return "" }
    let slice = bytes[adjustedStart..<(adjustedStart + adjustedLength)]
    return String(decoding: slice, as: UTF8.self)
}

// MARK: - C# parser

private struct CSharpOutlineParser {
    private struct Token {
        let start: Int
        let length: Int
        let line: Int
        let column: Int
        let isIdentifier: Bool
    }

    private enum ScopeKind {
        case namespace
        case type
        case enumType
    }

    private struct Scope {
        let entryIndex: Int
        let bodyDepth: Int
        let kind: ScopeKind
        let typeName: String?
    }

    private enum ContextKind {
        case root
        case namespace
        case type
        case enumType
    }

    private struct Context {
        let kind: ContextKind
        let parentIndex: Int?
        let enclosingTypeName: String?
    }

    private enum Terminator {
        case semicolon
        case openBrace
        case arrow
        case equals
    }

    private struct Declaration {
        let name: String
        let kind: DocumentOutlineEntry.Kind
        let line: Int
        let column: Int
        let opensScope: ScopeKind?
        let typeName: String?
    }

    private enum ParseState {
        case idle
        case header
        case skip
    }

    static func parse(_ text: String) -> DocumentOutline {
        if let result = text.utf8.withContiguousStorageIfAvailable({ parseBytes($0) }) {
            return result
        }
        let buffer = Array(text.utf8)
        return buffer.withUnsafeBufferPointer { parseBytes($0) }
    }

    private static func parseBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> DocumentOutline {
        var state = ParserState(bytes: bytes)
        state.run()
        return state.builder.build()
    }

    private struct ParserState {
        let bytes: UnsafeBufferPointer<UInt8>
        var index = 0
        var line = 1
        var column = 1
        var atLineStart = true
        var inBlockComment = false

        var builder = OutlineBuilder()
        var scopeStack: [Scope] = []
        var fileScopedNamespaceEntry: Int?
        var braceDepth = 0

        var state: ParseState = .idle
        var tokens: [Token] = []
        var parameters: [DocumentOutlineEntry.Signature.Parameter] = []
        var parameterStart: Token?
        var parameterName: Token?
        var genericDepth = 0
        var inDefaultValue = false
        var pendingCall: Declaration?
        var emitted = false
        var frozen = false
        var parenDepth = 0
        var bracketDepth = 0
        var skipBaselineBraceDepth = 0

        init(bytes: UnsafeBufferPointer<UInt8>) {
            self.bytes = bytes
            tokens.reserveCapacity(24)
        }

        var count: Int { bytes.count }

        @inline(__always)
        mutating func peek(_ offset: Int) -> UInt8? {
            let target = index + offset
            return target < count ? bytes[target] : nil
        }

        @inline(__always)
        mutating func advance() {
            guard index < count else { return }
            let byte = bytes[index]
            if byte == 0x0A {
                index += 1
                line += 1
                column = 1
                atLineStart = true
                return
            }
            if byte == 0x0D {
                index += 1
                if index < count && bytes[index] == 0x0A {
                    index += 1
                }
                line += 1
                column = 1
                atLineStart = true
                return
            }
            index += 1
            if byte & 0xC0 != 0x80 {
                column += 1
            }
            if byte != 0x20 && byte != 0x09 {
                atLineStart = false
            }
        }

        mutating func consumeQuotedString(verbatim: Bool) {
            // `index` is at the opening quote.
            advance()
            while index < count {
                let byte = bytes[index]
                if byte == 0x0A || byte == 0x0D {
                    advance()
                    if !verbatim { return }
                    continue
                }
                if verbatim {
                    if byte == 0x22 {
                        if peek(1) == 0x22 {
                            advance()
                            advance()
                        } else {
                            advance()
                            return
                        }
                    } else {
                        advance()
                    }
                } else {
                    if byte == 0x5C {
                        advance()
                        if index < count {
                            let escaped = bytes[index]
                            if escaped != 0x0A && escaped != 0x0D {
                                advance()
                            }
                        }
                    } else if byte == 0x22 {
                        advance()
                        return
                    } else {
                        advance()
                    }
                }
            }
        }

        mutating func consumeCharLiteral() {
            advance()
            while index < count {
                let byte = bytes[index]
                if byte == 0x0A || byte == 0x0D {
                    advance()
                    return
                }
                if byte == 0x5C {
                    advance()
                    if index < count {
                        let escaped = bytes[index]
                        if escaped != 0x0A && escaped != 0x0D {
                            advance()
                        }
                    }
                } else if byte == 0x27 {
                    advance()
                    return
                } else {
                    advance()
                }
            }
        }

        mutating func consumeRawString() {
            var quoteCount = 0
            while index < count && bytes[index] == 0x22 {
                quoteCount += 1
                advance()
            }
            guard quoteCount >= 3 else { return }
            while index < count {
                if bytes[index] == 0x22 {
                    var candidate = 0
                    while candidate < quoteCount,
                          index + candidate < count,
                          bytes[index + candidate] == 0x22 {
                        candidate += 1
                    }
                    if candidate == quoteCount {
                        for _ in 0..<quoteCount { advance() }
                        return
                    }
                }
                advance()
            }
        }

        /// Returns true when an interpolated string literal starting at `index`
        /// was consumed.
        mutating func consumeInterpolatedStringIfPresent() -> Bool {
            var cursor = index
            var dollars = 0
            while cursor < count && bytes[cursor] == 0x24 {
                dollars += 1
                cursor += 1
            }
            guard dollars > 0, cursor < count else { return false }

            // $@"..." / @$"..." forms are handled by the verbatim prefix path.
            if bytes[cursor] == 0x40 {
                guard cursor + 1 < count, bytes[cursor + 1] == 0x22 else { return false }
                for _ in 0..<dollars { advance() }
                advance() // @
                consumeQuotedString(verbatim: true)
                return true
            }
            guard bytes[cursor] == 0x22 else { return false }
            let isRaw = cursor + 2 < count
                && bytes[cursor + 1] == 0x22
                && bytes[cursor + 2] == 0x22
            for _ in 0..<dollars { advance() }
            if isRaw {
                consumeRawString()
            } else {
                consumeQuotedString(verbatim: false)
            }
            return true
        }

        // MARK: Context

        mutating func popScopesIfNeeded() {
            while let top = scopeStack.last, top.bodyDepth > braceDepth {
                scopeStack.removeLast()
            }
        }

        mutating func currentContext() -> Context? {
            if let top = scopeStack.last {
                guard top.bodyDepth == braceDepth else { return nil }
                switch top.kind {
                case .namespace:
                    return Context(
                        kind: .namespace,
                        parentIndex: top.entryIndex,
                        enclosingTypeName: nil
                    )
                case .enumType:
                    return nil
                case .type:
                    return Context(
                        kind: .type,
                        parentIndex: top.entryIndex,
                        enclosingTypeName: top.typeName
                    )
                }
            }
            guard braceDepth == 0 else { return nil }
            if let namespace = fileScopedNamespaceEntry {
                return Context(
                    kind: .namespace,
                    parentIndex: namespace,
                    enclosingTypeName: nil
                )
            }
            return Context(kind: .root, parentIndex: nil, enclosingTypeName: nil)
        }

        mutating func resetHeader() {
            state = .idle
            parameters.removeAll(keepingCapacity: true)
            pendingCall = nil
            resetParameter()
            tokens.removeAll(keepingCapacity: true)
            emitted = false
            frozen = false
            parenDepth = 0
            bracketDepth = 0
        }

        mutating func closeBrace() {
            resetHeader()
            if braceDepth > 0 {
                braceDepth -= 1
            }
            popScopesIfNeeded()
        }

        mutating func beginSkip() {
            resetHeader()
            skipBaselineBraceDepth = braceDepth
            state = .skip
        }

        // MARK: Main loop

        mutating func run() {
            while index < count {
                let byte = bytes[index]

                if inBlockComment {
                    if byte == 0x2A && peek(1) == 0x2F {
                        advance()
                        advance()
                        inBlockComment = false
                    } else {
                        advance()
                    }
                    continue
                }

                if byte == 0x2F {
                    let next = peek(1)
                    if next == 0x2F {
                        advance()
                        advance()
                        while index < count && bytes[index] != 0x0A && bytes[index] != 0x0D {
                            advance()
                        }
                        continue
                    }
                    if next == 0x2A {
                        advance()
                        advance()
                        inBlockComment = true
                        continue
                    }
                }

                if byte == 0x22 {
                    if peek(1) == 0x22 && peek(2) == 0x22 {
                        consumeRawString()
                    } else {
                        consumeQuotedString(verbatim: false)
                    }
                    continue
                }
                if byte == 0x40 && peek(1) == 0x22 {
                    advance()
                    consumeQuotedString(verbatim: true)
                    continue
                }
                if byte == 0x40 && peek(1) == 0x24 && peek(2) == 0x22 {
                    advance()
                    advance()
                    consumeQuotedString(verbatim: true)
                    continue
                }
                if byte == 0x24 {
                    if consumeInterpolatedStringIfPresent() {
                        continue
                    }
                }
                if byte == 0x27 {
                    consumeCharLiteral()
                    continue
                }

                if byte == 0x0A || byte == 0x0D || byte == 0x20 || byte == 0x09
                    || byte == 0x0B || byte == 0x0C {
                    advance()
                    continue
                }

                if byte == 0x23 && atLineStart {
                    while index < count && bytes[index] != 0x0A && bytes[index] != 0x0D {
                        advance()
                    }
                    continue
                }

                if state == .skip {
                    handleSkipByte(byte)
                    continue
                }

                guard let context = currentContext() else {
                    if state != .idle {
                        resetHeader()
                    }
                    if byte == 0x7B {
                        braceDepth += 1
                        advance()
                    } else if byte == 0x7D {
                        closeBrace()
                        advance()
                    } else {
                        advance()
                    }
                    continue
                }

                if state == .idle {
                    if byte == 0x7B {
                        braceDepth += 1
                        advance()
                        continue
                    }
                    if byte == 0x7D {
                        closeBrace()
                        advance()
                        continue
                    }
                    if byte == 0x3B {
                        advance()
                        continue
                    }
                    if byte == 0x3D {
                        if peek(1) == 0x3E {
                            advance()
                            advance()
                            continue
                        }
                        if peek(1) == 0x3D {
                            advance()
                            advance()
                            continue
                        }
                        beginSkip()
                        advance()
                        continue
                    }
                    if outlineIsIdentifierStart(byte)
                        || byte == 0x5B
                        || (byte == 0x40 && peek(1).map(outlineIsIdentifierStart) == true) {
                        state = .header
                        tokens.removeAll(keepingCapacity: true)
                        emitted = false
                        frozen = false
                        parenDepth = 0
                        bracketDepth = 0
                    } else {
                        advance()
                        continue
                    }
                }

                handleHeaderByte(byte, context: context)
            }
        }

        mutating func handleSkipByte(_ byte: UInt8) {
            switch byte {
            case 0x7B: // {
                braceDepth += 1
                advance()
            case 0x7D: // }
                if braceDepth > 0 { braceDepth -= 1 }
                popScopesIfNeeded()
                advance()
            case 0x28: // (
                parenDepth += 1
                advance()
            case 0x29: // )
                if parenDepth > 0 { parenDepth -= 1 }
                advance()
            case 0x5B: // [
                bracketDepth += 1
                advance()
            case 0x5D: // ]
                if bracketDepth > 0 { bracketDepth -= 1 }
                advance()
            case 0x3B: // ;
                if parenDepth == 0 && bracketDepth == 0 && braceDepth == skipBaselineBraceDepth {
                    resetHeader()
                }
                advance()
            default:
                advance()
            }
        }

        mutating func resetParameter() {
            parameterStart = nil
            parameterName = nil
            genericDepth = 0
            inDefaultValue = false
        }

        func typeText(from start: Token, to name: Token) -> String {
            String(decoding: bytes[start.start..<name.start], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        mutating func handleHeaderByte(_ byte: UInt8, context: Context) {
            if frozen && parenDepth == 1 && bracketDepth == 0 {
                switch byte {
                case 0x3C where !inDefaultValue: genericDepth += 1
                case 0x3E where genericDepth > 0: genericDepth -= 1
                case 0x3D: inDefaultValue = true
                case 0x2C where genericDepth == 0, 0x29:
                    if let start = parameterStart, let name = parameterName, name.start > start.start {
                        parameters.append(.init(
                            type: typeText(from: start, to: name),
                            name: outlineDecode(bytes, start: name.start, length: name.length),
                            line: name.line, column: name.column
                        ))
                    }
                    resetParameter()
                    if byte == 0x29, let pendingCall {
                        _ = emit(pendingCall, context: context)
                        self.pendingCall = nil
                        emitted = true
                    }
                default: break
                }
            }
            switch byte {
            case 0x7B: // {
                if parenDepth > 0 || bracketDepth > 0 {
                    braceDepth += 1
                    advance()
                    return
                }
                finishOpenBrace(context: context)
                advance()
            case 0x7D: // }
                closeBrace()
                advance()
            case 0x3B: // ;
                if parenDepth == 0 && bracketDepth == 0 {
                    finishSemicolon(context: context)
                }
                advance()
            case 0x28: // (
                if parenDepth == 0 && bracketDepth == 0 && !frozen {
                    openTopLevelParen(context: context)
                } else {
                    parenDepth += 1
                }
                advance()
            case 0x29: // )
                if parenDepth > 0 { parenDepth -= 1 }
                advance()
            case 0x5B: // [
                bracketDepth += 1
                advance()
            case 0x5D: // ]
                if bracketDepth > 0 { bracketDepth -= 1 }
                advance()
            case 0x3D: // =
                if parenDepth > 0 || bracketDepth > 0 {
                    advance()
                    return
                }
                if peek(1) == 0x3E {
                    finishArrow(context: context)
                    advance()
                    advance()
                    return
                }
                if peek(1) == 0x3D {
                    advance()
                    advance()
                    return
                }
                finishEquals(context: context)
                advance()
            case 0x40: // @ verbatim identifier
                if peek(1).map(outlineIsIdentifierStart) == true {
                    scanIdentifierToken()
                } else {
                    advance()
                }
            default:
                if outlineIsIdentifierStart(byte) {
                    scanIdentifierToken()
                } else if byte >= 0x30 && byte <= 0x39 {
                    while index < count && outlineIsIdentifierContinue(bytes[index]) {
                        advance()
                    }
                } else {
                    if !frozen {
                        tokens.append(Token(
                            start: index,
                            length: 1,
                            line: line,
                            column: column,
                            isIdentifier: false
                        ))
                    }
                    advance()
                }
            }
        }

        mutating func scanIdentifierToken() {
            let start = index
            let startLine = line
            let startColumn = column
            if bytes[index] == 0x40 {
                advance()
            }
            while index < count && outlineIsIdentifierContinue(bytes[index]) {
                advance()
            }
            let length = index - start
            if frozen && parenDepth == 1 && bracketDepth == 0 && !inDefaultValue {
                let token = Token(start: start, length: length, line: startLine, column: startColumn, isIdentifier: true)
                if parameterStart == nil { parameterStart = token }
                parameterName = token
            }
            if !frozen && bracketDepth == 0 && length > 0 {
                tokens.append(Token(
                    start: start,
                    length: length,
                    line: startLine,
                    column: startColumn,
                    isIdentifier: true
                ))
            }
        }

        // MARK: Terminators

        mutating func finishOpenBrace(context: Context) {
            var declaration: Declaration?
            if !emitted && !tokens.isEmpty {
                declaration = classify(tokens, terminator: .openBrace, context: context)
            }
            var entryIndex: Int?
            if let declaration {
                entryIndex = emit(declaration, context: context)
            }
            resetHeader()
            braceDepth += 1
            if let declaration, let entryIndex, let scopeKind = declaration.opensScope {
                scopeStack.append(
                    Scope(
                        entryIndex: entryIndex,
                        bodyDepth: braceDepth,
                        kind: scopeKind,
                        typeName: declaration.typeName
                    )
                )
            }
        }

        mutating func finishSemicolon(context: Context) {
            if !emitted && !tokens.isEmpty,
               let declaration = classify(tokens, terminator: .semicolon, context: context) {
                let entryIndex = emit(declaration, context: context)
                if declaration.kind == .namespace {
                    fileScopedNamespaceEntry = entryIndex
                }
            }
            resetHeader()
        }

        mutating func finishArrow(context: Context) {
            if !emitted && !tokens.isEmpty,
               let declaration = classify(tokens, terminator: .arrow, context: context) {
                _ = emit(declaration, context: context)
            }
            beginSkip()
        }

        mutating func finishEquals(context: Context) {
            if !emitted && !tokens.isEmpty,
               let declaration = classify(tokens, terminator: .equals, context: context) {
                _ = emit(declaration, context: context)
            }
            beginSkip()
        }

        mutating func openTopLevelParen(context: Context) {
            if hasTypeKeyword(tokens) {
                frozen = true
                parenDepth = 1
                return
            }
            if context.kind == .type,
               let declaration = callableDeclaration(in: tokens, context: context) {
                pendingCall = declaration
                frozen = true
                parenDepth = 1
                return
            }
            parenDepth = 1
        }

        mutating func emit(_ declaration: Declaration, context: Context) -> Int {
            var signature = DocumentOutlineEntry.Signature()
            signature.isPrivate = tokens.contains { tokenEquals($0, "private") }
            signature.isRecord = declaration.kind == .type && tokens.contains { tokenEquals($0, "record") }
            if declaration.kind == .method || declaration.kind == .constructor {
                signature.parameters = parameters
            }
            if !declaration.kind.isContainer, declaration.kind != .constructor,
               let name = tokens.first(where: { $0.line == declaration.line && $0.column == declaration.column }),
               let start = tokens.first(where: {
                   $0.isIdentifier && !isModifier($0) && !tokenEquals($0, "event")
               }), start.start < name.start {
                signature.type = typeText(from: start, to: name)
            }
            let entry = builder.add(
                name: declaration.name,
                kind: declaration.kind,
                line: declaration.line,
                column: declaration.column,
                parentIndex: context.parentIndex,
                signature: signature
            )
            if signature.isRecord {
                for parameter in parameters {
                    _ = builder.add(
                        name: parameter.name, kind: .property,
                        line: parameter.line, column: parameter.column,
                        parentIndex: entry, signature: .init(type: parameter.type)
                    )
                }
            }
            return entry
        }

        // MARK: Classification

        mutating func hasTypeKeyword(_ tokens: [Token]) -> Bool {
            tokens.contains { token in
                guard token.isIdentifier else { return false }
                return tokenEquals(token, "class")
                    || tokenEquals(token, "struct")
                    || tokenEquals(token, "interface")
                    || tokenEquals(token, "enum")
                    || tokenEquals(token, "record")
            }
        }

        func tokenEquals(_ token: Token, _ literal: StaticString) -> Bool {
            outlineTokenEquals(bytes, start: token.start, length: token.length, literal)
        }

        func tokenIsPunctuation(_ token: Token, _ ascii: UInt8) -> Bool {
            token.length == 1 && bytes[token.start] == ascii
        }

        func nextIdentifier(after index: Int, in tokens: [Token]) -> Token? {
            var cursor = index + 1
            while cursor < tokens.count {
                if tokens[cursor].isIdentifier {
                    return tokens[cursor]
                }
                cursor += 1
            }
            return nil
        }

        func isModifier(_ token: Token) -> Bool {
            guard token.isIdentifier else { return false }
            return tokenEquals(token, "public")
                || tokenEquals(token, "private")
                || tokenEquals(token, "protected")
                || tokenEquals(token, "internal")
                || tokenEquals(token, "file")
                || tokenEquals(token, "static")
                || tokenEquals(token, "readonly")
                || tokenEquals(token, "const")
                || tokenEquals(token, "volatile")
                || tokenEquals(token, "abstract")
                || tokenEquals(token, "virtual")
                || tokenEquals(token, "override")
                || tokenEquals(token, "sealed")
                || tokenEquals(token, "async")
                || tokenEquals(token, "extern")
                || tokenEquals(token, "unsafe")
                || tokenEquals(token, "new")
                || tokenEquals(token, "partial")
                || tokenEquals(token, "required")
                || tokenEquals(token, "ref")
                || tokenEquals(token, "scoped")
                || tokenEquals(token, "fixed")
        }

        func isReservedWord(_ token: Token) -> Bool {
            guard token.isIdentifier else { return false }
            if isModifier(token) { return true }
            return tokenEquals(token, "if")
                || tokenEquals(token, "else")
                || tokenEquals(token, "for")
                || tokenEquals(token, "foreach")
                || tokenEquals(token, "while")
                || tokenEquals(token, "do")
                || tokenEquals(token, "switch")
                || tokenEquals(token, "case")
                || tokenEquals(token, "catch")
                || tokenEquals(token, "finally")
                || tokenEquals(token, "using")
                || tokenEquals(token, "lock")
                || tokenEquals(token, "return")
                || tokenEquals(token, "throw")
                || tokenEquals(token, "new")
                || tokenEquals(token, "await")
                || tokenEquals(token, "typeof")
                || tokenEquals(token, "nameof")
                || tokenEquals(token, "sizeof")
                || tokenEquals(token, "checked")
                || tokenEquals(token, "unchecked")
                || tokenEquals(token, "event")
                || tokenEquals(token, "delegate")
                || tokenEquals(token, "namespace")
                || tokenEquals(token, "class")
                || tokenEquals(token, "struct")
                || tokenEquals(token, "interface")
                || tokenEquals(token, "enum")
                || tokenEquals(token, "record")
                || tokenEquals(token, "operator")
                || tokenEquals(token, "where")
                || tokenEquals(token, "this")
                || tokenEquals(token, "base")
                || tokenEquals(token, "get")
                || tokenEquals(token, "set")
                || tokenEquals(token, "init")
        }

        func callableDeclaration(in tokens: [Token], context: Context) -> Declaration? {
            guard !tokens.isEmpty else { return nil }
            guard let firstIdentifier = tokens.first(where: \.isIdentifier) else { return nil }
            if tokenEquals(firstIdentifier, "using") { return nil }
            if tokenEquals(firstIdentifier, "global"),
               let firstIndex = tokens.firstIndex(where: { $0.isIdentifier }),
               let second = nextIdentifier(after: firstIndex, in: tokens),
               tokenEquals(second, "using") {
                return nil
            }
            if tokens.contains(where: { tokenEquals($0, "delegate") || tokenEquals($0, "operator") }) {
                return nil
            }
            if isReservedWord(firstIdentifier) && !isModifier(firstIdentifier) {
                return nil
            }
            guard let nameToken = callableNameToken(in: tokens) else { return nil }
            if isModifier(nameToken) || isReservedWord(nameToken) { return nil }
            let name = outlineDecode(bytes, start: nameToken.start, length: nameToken.length)
            guard !name.isEmpty else { return nil }
            let isConstructor = context.enclosingTypeName != nil
                && name == context.enclosingTypeName
            if !isConstructor {
                guard let nameIndex = tokens.firstIndex(where: {
                    $0.start == nameToken.start && $0.line == nameToken.line
                        && $0.column == nameToken.column
                }) else { return nil }
                let hasReturnType = tokens[..<nameIndex].contains { token in
                    token.isIdentifier && !isModifier(token)
                }
                guard hasReturnType else { return nil }
            }
            return Declaration(
                name: name,
                kind: isConstructor ? .constructor : .method,
                line: nameToken.line,
                column: nameToken.column,
                opensScope: nil,
                typeName: nil
            )
        }

        func callableNameToken(in tokens: [Token]) -> Token? {
            guard let last = tokens.last else { return nil }
            if last.isIdentifier {
                return last
            }
            if tokenIsPunctuation(last, 0x3E) { // '>'
                var depth = 0
                var cursor = tokens.count - 1
                while cursor >= 0 {
                    let token = tokens[cursor]
                    if tokenIsPunctuation(token, 0x3E) {
                        depth += 1
                    } else if tokenIsPunctuation(token, 0x3C) { // '<'
                        depth -= 1
                        if depth == 0 {
                            var candidate = cursor - 1
                            while candidate >= 0 {
                                if tokens[candidate].isIdentifier {
                                    return tokens[candidate]
                                }
                                if tokenIsPunctuation(tokens[candidate], 0x3F) {
                                    candidate -= 1
                                    continue
                                }
                                break
                            }
                            return nil
                        }
                    }
                    cursor -= 1
                }
                return nil
            }
            return tokens.last(where: \.isIdentifier)
        }

        func detectType(in tokens: [Token]) -> (kind: DocumentOutlineEntry.Kind, scope: ScopeKind, nameToken: Token, name: String)? {
            var cursor = 0
            while cursor < tokens.count {
                let token = tokens[cursor]
                if token.isIdentifier {
                    if tokenEquals(token, "class")
                        || tokenEquals(token, "struct")
                        || tokenEquals(token, "interface")
                        || tokenEquals(token, "enum") {
                        guard let nameToken = nextIdentifier(after: cursor, in: tokens) else {
                            return nil
                        }
                        let name = outlineDecode(bytes, start: nameToken.start, length: nameToken.length)
                        guard !name.isEmpty else { return nil }
                        if tokenEquals(token, "interface") {
                            return (.interface, .type, nameToken, name)
                        }
                        if tokenEquals(token, "enum") {
                            return (.enumType, .enumType, nameToken, name)
                        }
                        return (.type, .type, nameToken, name)
                    }
                    if tokenEquals(token, "record") {
                        var nextIndex = cursor + 1
                        if nextIndex < tokens.count,
                           tokens[nextIndex].isIdentifier,
                           tokenEquals(tokens[nextIndex], "struct") || tokenEquals(tokens[nextIndex], "class") {
                            nextIndex += 1
                        }
                        if nextIndex < tokens.count,
                           tokens[nextIndex].isIdentifier,
                           !tokenEquals(tokens[nextIndex], "record") {
                            let nameToken = tokens[nextIndex]
                            let name = outlineDecode(bytes, start: nameToken.start, length: nameToken.length)
                            if !name.isEmpty {
                                return (.type, .type, nameToken, name)
                            }
                        }
                    }
                }
                cursor += 1
            }
            return nil
        }

        func memberNameToken(in tokens: [Token]) -> Token? {
            guard let last = tokens.last(where: \.isIdentifier) else { return nil }
            if isModifier(last) || (isReservedWord(last) && !tokenEquals(last, "this")) {
                return nil
            }
            guard let lastIndex = tokens.lastIndex(where: {
                $0.start == last.start && $0.line == last.line && $0.column == last.column
            }) else { return nil }
            let hasTypeBefore = tokens[..<lastIndex].contains { token in
                token.isIdentifier && !isModifier(token)
            }
            guard hasTypeBefore else { return nil }
            return last
        }

        mutating func classify(
            _ tokens: [Token],
            terminator: Terminator,
            context: Context
        ) -> Declaration? {
            guard let firstIdentifier = tokens.first(where: \.isIdentifier) else { return nil }
            if tokenEquals(firstIdentifier, "using") { return nil }
            if tokenEquals(firstIdentifier, "global"),
               let usingIndex = tokens.firstIndex(where: { $0.isIdentifier }),
               let second = nextIdentifier(after: usingIndex, in: tokens),
               tokenEquals(second, "using") {
                return nil
            }
            if tokenEquals(firstIdentifier, "extern") { return nil }

            // Namespace declaration (braced or file-scoped).
            if let namespaceIndex = tokens.firstIndex(where: {
                $0.isIdentifier && tokenEquals($0, "namespace")
            }) {
                guard context.kind == .root || context.kind == .namespace else { return nil }
                guard let nameToken = nextIdentifier(after: namespaceIndex, in: tokens) else {
                    return nil
                }
                var name = outlineDecode(bytes, start: nameToken.start, length: nameToken.length)
                var cursor = namespaceIndex + 1
                while cursor < tokens.count {
                    let token = tokens[cursor]
                    if tokenEquals(token, "namespace") {
                        cursor += 1
                        continue
                    }
                    if token.isIdentifier,
                       tokenIsPunctuation(tokens[cursor - 1], 0x2E) {
                        let segment = outlineDecode(bytes, start: token.start, length: token.length)
                        name += "." + segment
                    }
                    cursor += 1
                }
                guard !name.isEmpty else { return nil }
                return Declaration(
                    name: name,
                    kind: .namespace,
                    line: nameToken.line,
                    column: nameToken.column,
                    opensScope: .namespace,
                    typeName: nil
                )
            }

            // Type declarations (class/struct/record/interface/enum).
            if let type = detectType(in: tokens) {
                guard context.kind == .root || context.kind == .namespace || context.kind == .type else {
                    return nil
                }
                return Declaration(
                    name: type.name,
                    kind: type.kind,
                    line: type.nameToken.line,
                    column: type.nameToken.column,
                    opensScope: type.scope,
                    typeName: type.scope == .namespace ? nil : type.name
                )
            }

            // Members are only valid directly inside a type body.
            guard context.kind == .type else { return nil }
            if tokens.contains(where: { tokenEquals($0, "delegate") || tokenEquals($0, "operator") }) {
                return nil
            }

            if tokens.contains(where: { $0.isIdentifier && tokenEquals($0, "event") }) {
                guard let nameToken = memberNameToken(in: tokens) else { return nil }
                let rawName = outlineDecode(bytes, start: nameToken.start, length: nameToken.length)
                let name = tokenEquals(nameToken, "this") ? "this[]" : rawName
                guard !name.isEmpty else { return nil }
                return Declaration(
                    name: name,
                    kind: .event,
                    line: nameToken.line,
                    column: nameToken.column,
                    opensScope: nil,
                    typeName: nil
                )
            }

            guard let nameToken = memberNameToken(in: tokens) else { return nil }
            let rawName = outlineDecode(bytes, start: nameToken.start, length: nameToken.length)
            let name = tokenEquals(nameToken, "this") ? "this[]" : rawName
            guard !name.isEmpty else { return nil }
            let kind: DocumentOutlineEntry.Kind
            switch terminator {
            case .openBrace, .arrow:
                kind = .property
            case .semicolon, .equals:
                kind = .field
            }
            return Declaration(
                name: name,
                kind: kind,
                line: nameToken.line,
                column: nameToken.column,
                opensScope: nil,
                typeName: nil
            )
        }
    }
}

// MARK: - Swift and Rust parser

private enum SimpleOutlineParser {
    private struct Scope {
        let entryIndex: Int
        let bodyDepth: Int
        let kind: ScopeKind
        let typeName: String?
    }

    private enum ScopeKind {
        case container
        case skipMembers
    }

    private struct PendingScope {
        let entryIndex: Int
        let kind: ScopeKind
        let typeName: String?
    }

    private struct Declaration {
        let name: String
        let kind: DocumentOutlineEntry.Kind
        let line: Int
        let column: Int
        let opensScope: ScopeKind?
        let typeName: String?
    }

    private struct Context {
        let parentIndex: Int?
        let enclosingTypeName: String?
    }

    static func parse(_ text: String, language: DocumentLanguage) -> DocumentOutline {
        if let result = text.utf8.withContiguousStorageIfAvailable({
            parseBytes($0, language: language)
        }) {
            return result
        }
        let buffer = Array(text.utf8)
        return buffer.withUnsafeBufferPointer { parseBytes($0, language: language) }
    }

    private static func parseBytes(
        _ bytes: UnsafeBufferPointer<UInt8>,
        language: DocumentLanguage
    ) -> DocumentOutline {
        var builder = OutlineBuilder()
        var scopeStack: [Scope] = []
        var pending: PendingScope?
        var braceDepth = 0
        var blockCommentDepth = 0
        var inTripleString = false

        let count = bytes.count
        var lineNumber = 1
        var lineStart = 0

        while lineStart <= count {
            var lineEnd = lineStart
            while lineEnd < count && bytes[lineEnd] != 0x0A && bytes[lineEnd] != 0x0D {
                lineEnd += 1
            }

            let context = declarationContext(
                scopeStack: scopeStack,
                braceDepth: braceDepth
            )

            if blockCommentDepth == 0 && !inTripleString, let context {
                let declaration: Declaration?
                switch language {
                case .swift:
                    declaration = detectSwiftDeclaration(
                        bytes: bytes,
                        lineStart: lineStart,
                        lineEnd: lineEnd,
                        lineNumber: lineNumber,
                        context: context
                    )
                case .rust:
                    declaration = detectRustDeclaration(
                        bytes: bytes,
                        lineStart: lineStart,
                        lineEnd: lineEnd,
                        lineNumber: lineNumber,
                        context: context
                    )
                default:
                    declaration = nil
                }
                if let declaration {
                    let entryIndex = builder.add(
                        name: declaration.name,
                        kind: declaration.kind,
                        line: declaration.line,
                        column: declaration.column,
                        parentIndex: context.parentIndex
                    )
                    if let scopeKind = declaration.opensScope {
                        pending = PendingScope(
                            entryIndex: entryIndex,
                            kind: scopeKind,
                            typeName: declaration.typeName
                        )
                    } else if pending != nil {
                        pending = nil
                    }
                }
            }

            // Update brace nesting, comments, strings, and pending container state.
            var cursor = lineStart
            while cursor < lineEnd {
                let byte = bytes[cursor]
                if blockCommentDepth > 0 {
                    if byte == 0x2A && cursor + 1 < lineEnd && bytes[cursor + 1] == 0x2F {
                        blockCommentDepth -= 1
                        cursor += 2
                    } else if byte == 0x2F && cursor + 1 < lineEnd && bytes[cursor + 1] == 0x2A {
                        blockCommentDepth += 1
                        cursor += 2
                    } else {
                        cursor += 1
                    }
                    continue
                }
                if inTripleString {
                    if byte == 0x22 && cursor + 2 < lineEnd
                        && bytes[cursor + 1] == 0x22
                        && bytes[cursor + 2] == 0x22 {
                        inTripleString = false
                        cursor += 3
                    } else {
                        cursor += 1
                    }
                    continue
                }
                if byte == 0x2F {
                    if cursor + 1 < lineEnd && bytes[cursor + 1] == 0x2F {
                        break
                    }
                    if cursor + 1 < lineEnd && bytes[cursor + 1] == 0x2A {
                        blockCommentDepth += 1
                        cursor += 2
                        continue
                    }
                }
                if byte == 0x22 {
                    if cursor + 2 < lineEnd
                        && bytes[cursor + 1] == 0x22
                        && bytes[cursor + 2] == 0x22 {
                        inTripleString = true
                        cursor += 3
                        continue
                    }
                    cursor = skipStringLiteral(bytes, index: cursor, lineEnd: lineEnd)
                    continue
                }
                if byte == 0x27 {
                    cursor = skipCharOrLifetime(bytes, index: cursor, lineEnd: lineEnd)
                    continue
                }
                if byte == 0x7B { // {
                    braceDepth += 1
                    if let pendingScope = pending {
                        scopeStack.append(
                            Scope(
                                entryIndex: pendingScope.entryIndex,
                                bodyDepth: braceDepth,
                                kind: pendingScope.kind,
                                typeName: pendingScope.typeName
                            )
                        )
                        pending = nil
                    }
                    cursor += 1
                    continue
                }
                if byte == 0x7D { // }
                    if braceDepth > 0 { braceDepth -= 1 }
                    while let top = scopeStack.last, top.bodyDepth > braceDepth {
                        scopeStack.removeLast()
                    }
                    cursor += 1
                    continue
                }
                if byte == 0x3B, pending != nil {
                    pending = nil
                }
                cursor += 1
            }

            if lineEnd >= count { break }
            if bytes[lineEnd] == 0x0D && lineEnd + 1 < count && bytes[lineEnd + 1] == 0x0A {
                lineStart = lineEnd + 2
            } else {
                lineStart = lineEnd + 1
            }
            lineNumber += 1
        }

        return builder.build()
    }

    private static func declarationContext(
        scopeStack: [Scope],
        braceDepth: Int
    ) -> Context? {
        if let top = scopeStack.last {
            guard top.bodyDepth == braceDepth else { return nil }
            guard top.kind == .container else { return nil }
            return Context(parentIndex: top.entryIndex, enclosingTypeName: top.typeName)
        }
        guard braceDepth == 0 else { return nil }
        return Context(parentIndex: nil, enclosingTypeName: nil)
    }

    private static func skipStringLiteral(
        _ bytes: UnsafeBufferPointer<UInt8>,
        index: Int,
        lineEnd: Int
    ) -> Int {
        var cursor = index + 1
        while cursor < lineEnd {
            let byte = bytes[cursor]
            if byte == 0x5C {
                cursor += 2
                continue
            }
            if byte == 0x22 {
                return cursor + 1
            }
            cursor += 1
        }
        return lineEnd
    }

    private static func skipCharOrLifetime(
        _ bytes: UnsafeBufferPointer<UInt8>,
        index: Int,
        lineEnd: Int
    ) -> Int {
        // Rust lifetimes (`'a`) have no closing quote near the character.
        if index + 2 < lineEnd, bytes[index + 1] != 0x5C, bytes[index + 2] == 0x27 {
            return index + 3
        }
        if index + 3 < lineEnd, bytes[index + 1] == 0x5C, bytes[index + 3] == 0x27 {
            return index + 4
        }
        if index + 1 < lineEnd, bytes[index + 1] >= 0x80 {
            var cursor = index + 1
            while cursor < lineEnd && cursor <= index + 5 {
                if bytes[cursor] == 0x27 {
                    return cursor + 1
                }
                cursor += 1
            }
        }
        return index + 1
    }

    private static func skipSpaces(_ bytes: UnsafeBufferPointer<UInt8>, _ index: inout Int, _ lineEnd: Int) {
        while index < lineEnd && (bytes[index] == 0x20 || bytes[index] == 0x09) {
            index += 1
        }
    }

    private static func scanWord(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ index: inout Int,
        _ lineEnd: Int
    ) -> (start: Int, end: Int)? {
        guard index < lineEnd, outlineIsIdentifierStart(bytes[index]) else { return nil }
        let start = index
        index += 1
        while index < lineEnd && outlineIsIdentifierContinue(bytes[index]) {
            index += 1
        }
        return (start, index)
    }

    private static func wordEquals(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ word: (start: Int, end: Int),
        _ literal: StaticString
    ) -> Bool {
        outlineTokenEquals(bytes, start: word.start, length: word.end - word.start, literal)
    }

    private static func nextIdentifier(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ index: inout Int,
        _ lineEnd: Int,
        allowQualified: Bool = false
    ) -> (start: Int, end: Int)? {
        skipSpaces(bytes, &index, lineEnd)
        guard let first = scanWord(bytes, &index, lineEnd) else { return nil }
        guard allowQualified else { return first }
        let start = first.start
        var end = first.end
        while index < lineEnd && bytes[index] == 0x2E {
            let dotIndex = index
            index += 1
            skipSpaces(bytes, &index, lineEnd)
            guard let next = scanWord(bytes, &index, lineEnd) else {
                index = dotIndex
                break
            }
            end = next.end
        }
        return (start, end)
    }

    private static func skipBalanced(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ index: inout Int,
        _ lineEnd: Int,
        open: UInt8,
        close: UInt8
    ) {
        guard index < lineEnd, bytes[index] == open else { return }
        var depth = 0
        while index < lineEnd {
            let byte = bytes[index]
            if byte == 0x22 {
                index = skipStringLiteral(bytes, index: index, lineEnd: lineEnd)
                continue
            }
            if byte == open { depth += 1 }
            if byte == close {
                depth -= 1
                index += 1
                if depth == 0 { return }
                continue
            }
            index += 1
        }
    }

    private static func isSwiftModifier(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ word: (start: Int, end: Int)
    ) -> Bool {
        let modifiers: [StaticString] = [
            "public", "private", "fileprivate", "internal", "open", "package",
            "static", "final", "override", "mutating", "nonmutating",
            "convenience", "required", "lazy", "weak", "unowned", "indirect",
            "dynamic", "optional", "prefix", "postfix", "infix", "isolated",
            "nonisolated", "consuming", "borrowing", "reasync", "distributed",
        ]
        return modifiers.contains { wordEquals(bytes, word, $0) }
    }

    private static func swiftClassIsModifier(
        _ bytes: UnsafeBufferPointer<UInt8>,
        after index: Int,
        lineEnd: Int
    ) -> Bool {
        var cursor = index
        skipSpaces(bytes, &cursor, lineEnd)
        guard let next = scanWord(bytes, &cursor, lineEnd) else { return false }
        let modifierFollowers: [StaticString] = [
            "func", "var", "let", "init", "subscript", "override", "final",
            "static", "class", "mutating", "nonmutating", "convenience",
            "required", "private", "public", "fileprivate", "internal", "open",
            "package", "dynamic", "lazy", "weak", "unowned", "indirect",
            "prefix", "postfix", "infix", "isolated", "nonisolated",
        ]
        return modifierFollowers.contains { wordEquals(bytes, next, $0) }
    }

    private static func detectSwiftDeclaration(
        bytes: UnsafeBufferPointer<UInt8>,
        lineStart: Int,
        lineEnd: Int,
        lineNumber: Int,
        context: Context
    ) -> Declaration? {
        var index = lineStart
        skipSpaces(bytes, &index, lineEnd)
        guard index < lineEnd else { return nil }
        if bytes[index] == 0x2F || bytes[index] == 0x23 { return nil }

        while index < lineEnd {
            skipSpaces(bytes, &index, lineEnd)
            guard index < lineEnd else { return nil }
            if bytes[index] == 0x40 { // @ attribute
                index += 1
                _ = scanWord(bytes, &index, lineEnd)
                skipSpaces(bytes, &index, lineEnd)
                if index < lineEnd && bytes[index] == 0x28 {
                    skipBalanced(bytes, &index, lineEnd, open: 0x28, close: 0x29)
                }
                continue
            }
            guard let word = scanWord(bytes, &index, lineEnd) else { return nil }

            if wordEquals(bytes, word, "class") {
                if swiftClassIsModifier(bytes, after: index, lineEnd: lineEnd) {
                    continue
                }
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .type,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "struct") || wordEquals(bytes, word, "actor") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .type,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "enum") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .enumType,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "protocol") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .interface,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "extension") {
                guard let name = nextIdentifier(bytes, &index, lineEnd, allowQualified: true) else {
                    return nil
                }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .type,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "func") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .method,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            if wordEquals(bytes, word, "init") {
                return Declaration(
                    name: "init",
                    kind: .constructor,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: word.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            if wordEquals(bytes, word, "deinit") {
                return Declaration(
                    name: "deinit",
                    kind: .method,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: word.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            if wordEquals(bytes, word, "var") || wordEquals(bytes, word, "let") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .property,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            if isSwiftModifier(bytes, word) {
                continue
            }
            return nil
        }
        return nil
    }

    private static func skipRustGenerics(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ index: inout Int,
        _ lineEnd: Int
    ) {
        skipSpaces(bytes, &index, lineEnd)
        guard index < lineEnd, bytes[index] == 0x3C else { return }
        var depth = 0
        while index < lineEnd {
            let byte = bytes[index]
            if byte == 0x3C { depth += 1 }
            if byte == 0x3E {
                depth -= 1
                index += 1
                if depth == 0 { return }
                continue
            }
            index += 1
        }
    }

    private static func rustImplName(
        _ bytes: UnsafeBufferPointer<UInt8>,
        _ index: inout Int,
        _ lineEnd: Int
    ) -> (start: Int, end: Int)? {
        skipSpaces(bytes, &index, lineEnd)
        skipRustGenerics(bytes, &index, lineEnd)
        var firstIdentifier: (start: Int, end: Int)?
        while index < lineEnd {
            skipSpaces(bytes, &index, lineEnd)
            guard index < lineEnd else { break }
            let byte = bytes[index]
            if byte == 0x7B { break }
            if byte == 0x3C {
                skipRustGenerics(bytes, &index, lineEnd)
                continue
            }
            guard let word = scanWord(bytes, &index, lineEnd) else {
                index += 1
                continue
            }
            if wordEquals(bytes, word, "for") {
                return nextIdentifier(bytes, &index, lineEnd)
            }
            if wordEquals(bytes, word, "where") { break }
            if firstIdentifier == nil {
                firstIdentifier = word
            }
        }
        return firstIdentifier
    }

    private static func isRustModifier(word: (start: Int, end: Int), bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        wordEquals(bytes, word, "unsafe")
            || wordEquals(bytes, word, "async")
            || wordEquals(bytes, word, "default")
            || wordEquals(bytes, word, "auto")
            || wordEquals(bytes, word, "extern")
    }

    private static func detectRustDeclaration(
        bytes: UnsafeBufferPointer<UInt8>,
        lineStart: Int,
        lineEnd: Int,
        lineNumber: Int,
        context: Context
    ) -> Declaration? {
        var index = lineStart
        skipSpaces(bytes, &index, lineEnd)
        guard index < lineEnd else { return nil }
        if bytes[index] == 0x2F { return nil }

        while index < lineEnd {
            skipSpaces(bytes, &index, lineEnd)
            guard index < lineEnd else { return nil }
            if bytes[index] == 0x23 { // #[...] attribute
                index += 1
                if index < lineEnd && bytes[index] == 0x21 { index += 1 }
                skipSpaces(bytes, &index, lineEnd)
                if index < lineEnd && bytes[index] == 0x5B {
                    skipBalanced(bytes, &index, lineEnd, open: 0x5B, close: 0x5D)
                }
                continue
            }
            guard let word = scanWord(bytes, &index, lineEnd) else { return nil }

            if wordEquals(bytes, word, "pub") {
                skipSpaces(bytes, &index, lineEnd)
                if index < lineEnd && bytes[index] == 0x28 {
                    skipBalanced(bytes, &index, lineEnd, open: 0x28, close: 0x29)
                }
                continue
            }
            if wordEquals(bytes, word, "extern") {
                skipSpaces(bytes, &index, lineEnd)
                if index < lineEnd && bytes[index] == 0x22 {
                    index = skipStringLiteral(bytes, index: index, lineEnd: lineEnd)
                }
                continue
            }
            if isRustModifier(word: word, bytes: bytes) {
                continue
            }
            if wordEquals(bytes, word, "const") {
                var lookahead = index
                skipSpaces(bytes, &lookahead, lineEnd)
                if let next = scanWord(bytes, &lookahead, lineEnd),
                   wordEquals(bytes, next, "fn")
                    || wordEquals(bytes, next, "unsafe")
                    || wordEquals(bytes, next, "extern")
                    || wordEquals(bytes, next, "async") {
                    continue
                }
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .property,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            if wordEquals(bytes, word, "static") {
                var lookahead = index
                skipSpaces(bytes, &lookahead, lineEnd)
                if let next = scanWord(bytes, &lookahead, lineEnd), wordEquals(bytes, next, "mut") {
                    index = lookahead
                }
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .property,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            if wordEquals(bytes, word, "mod") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .module,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "struct") || wordEquals(bytes, word, "union") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .type,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "enum") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .enumType,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .skipMembers,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "trait") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .interface,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "impl") {
                guard let name = rustImplName(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .type,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: .container,
                    typeName: nameText
                )
            }
            if wordEquals(bytes, word, "fn") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .method,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            if wordEquals(bytes, word, "type") {
                guard let name = nextIdentifier(bytes, &index, lineEnd) else { return nil }
                let nameText = outlineDecode(bytes, start: name.start, length: name.end - name.start)
                return Declaration(
                    name: nameText,
                    kind: .type,
                    line: lineNumber,
                    column: outlineScalarColumn(bytes, lineStart: lineStart, offset: name.start),
                    opensScope: nil,
                    typeName: nil
                )
            }
            return nil
        }
        return nil
    }
}

// MARK: - Markdown parser

private enum MarkdownOutlineParser {
    private struct ParagraphLine {
        let name: String
        let line: Int
        let column: Int
    }

    static func parse(_ text: String) -> DocumentOutline {
        if let result = text.utf8.withContiguousStorageIfAvailable({ parseBytes($0) }) {
            return result
        }
        let buffer = Array(text.utf8)
        return buffer.withUnsafeBufferPointer { parseBytes($0) }
    }

    private static func parseBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> DocumentOutline {
        var builder = OutlineBuilder()
        var headingStack: [(level: Int, entryIndex: Int)] = []
        var inFence = false
        var fenceChar: UInt8 = 0
        var fenceLength = 0
        var previousParagraph: ParagraphLine?

        func addHeading(name: String, level: Int, line: Int, column: Int) {
            while let top = headingStack.last, top.level >= level {
                headingStack.removeLast()
            }
            let parentIndex = headingStack.last?.entryIndex
            let entryIndex = builder.add(
                name: name,
                kind: .heading,
                line: line,
                column: column,
                parentIndex: parentIndex,
                headingLevel: level
            )
            headingStack.append((level, entryIndex))
        }

        let count = bytes.count
        var lineNumber = 1
        var lineStart = 0

        while lineStart <= count {
            var lineEnd = lineStart
            while lineEnd < count && bytes[lineEnd] != 0x0A && bytes[lineEnd] != 0x0D {
                lineEnd += 1
            }

            var index = lineStart
            var indentColumns = 0
            while index < lineEnd && (bytes[index] == 0x20 || bytes[index] == 0x09) {
                indentColumns += bytes[index] == 0x09 ? 4 : 1
                index += 1
            }

            // Blank lines end paragraph context and never open/close fences.
            if index == lineEnd {
                previousParagraph = nil
                lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
                if lineEnd >= count { break }
                lineNumber += 1
                continue
            }

            if inFence {
                if indentColumns <= 3,
                   bytes[index] == fenceChar {
                    var run = 0
                    var cursor = index
                    while cursor < lineEnd && bytes[cursor] == fenceChar {
                        run += 1
                        cursor += 1
                    }
                    var trailingWhitespaceOnly = true
                    while cursor < lineEnd {
                        if bytes[cursor] != 0x20 && bytes[cursor] != 0x09 {
                            trailingWhitespaceOnly = false
                            break
                        }
                        cursor += 1
                    }
                    if run >= fenceLength && trailingWhitespaceOnly {
                        inFence = false
                        fenceChar = 0
                        fenceLength = 0
                    }
                }
                previousParagraph = nil
                lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
                if lineEnd >= count { break }
                lineNumber += 1
                continue
            }

            // Four-space indented code blocks never contain Markdown headings.
            if indentColumns >= 4 {
                previousParagraph = nil
                lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
                if lineEnd >= count { break }
                lineNumber += 1
                continue
            }

            // Opening fence (backticks or tildes, length >= 3).
            if bytes[index] == 0x60 || bytes[index] == 0x7E {
                let character = bytes[index]
                var run = 0
                var cursor = index
                while cursor < lineEnd && bytes[cursor] == character {
                    run += 1
                    cursor += 1
                }
                if run >= 3 {
                    inFence = true
                    fenceChar = character
                    fenceLength = run
                    previousParagraph = nil
                    lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
                    if lineEnd >= count { break }
                    lineNumber += 1
                    continue
                }
            }

            // Setext underline directly under a non-empty paragraph line.
            if let paragraph = previousParagraph {
                if let level = setextLevel(bytes, index: index, lineEnd: lineEnd) {
                    addHeading(
                        name: paragraph.name,
                        level: level,
                        line: paragraph.line,
                        column: paragraph.column
                    )
                    previousParagraph = nil
                    lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
                    if lineEnd >= count { break }
                    lineNumber += 1
                    continue
                }
            }

            // Thematic break (`---`, `***`, `___`) is not paragraph text.
            if isThematicBreak(bytes, index: index, lineEnd: lineEnd) {
                previousParagraph = nil
                lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
                if lineEnd >= count { break }
                lineNumber += 1
                continue
            }

            // ATX heading (`#`...`######`).
            if bytes[index] == 0x23 {
                var level = 0
                var headingCursor = index
                while headingCursor < lineEnd && bytes[headingCursor] == 0x23 && level < 7 {
                    level += 1
                    headingCursor += 1
                }
                if level > 0 && level <= 6 {
                    let followedBySpace = headingCursor >= lineEnd
                        || bytes[headingCursor] == 0x20
                        || bytes[headingCursor] == 0x09
                    if followedBySpace {
                        while headingCursor < lineEnd
                            && (bytes[headingCursor] == 0x20 || bytes[headingCursor] == 0x09) {
                            headingCursor += 1
                        }
                        let titleStart = headingCursor
                        var titleEnd = lineEnd
                        while titleEnd > titleStart
                            && (bytes[titleEnd - 1] == 0x20
                                || bytes[titleEnd - 1] == 0x09
                                || bytes[titleEnd - 1] == 0x0D) {
                            titleEnd -= 1
                        }
                        var hashEnd = titleEnd
                        while hashEnd > titleStart && bytes[hashEnd - 1] == 0x23 {
                            hashEnd -= 1
                        }
                        if hashEnd < titleEnd {
                            if hashEnd == titleStart {
                                titleEnd = titleStart
                            } else if bytes[hashEnd - 1] == 0x20 || bytes[hashEnd - 1] == 0x09 {
                                titleEnd = hashEnd
                                while titleEnd > titleStart
                                    && (bytes[titleEnd - 1] == 0x20
                                        || bytes[titleEnd - 1] == 0x09) {
                                    titleEnd -= 1
                                }
                            }
                        }
                        if titleEnd > titleStart {
                            let name = String(
                                decoding: bytes[titleStart..<titleEnd],
                                as: UTF8.self
                            )
                            let column = outlineScalarColumn(
                                bytes,
                                lineStart: lineStart,
                                offset: titleStart
                            )
                            addHeading(
                                name: name,
                                level: level,
                                line: lineNumber,
                                column: column
                            )
                        }
                        previousParagraph = nil
                        lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
                        if lineEnd >= count { break }
                        lineNumber += 1
                        continue
                    }
                }
            }

            // Ordinary paragraph line: candidate title for a Setext underline.
            var titleEnd = lineEnd
            while titleEnd > index
                && (bytes[titleEnd - 1] == 0x20
                    || bytes[titleEnd - 1] == 0x09
                    || bytes[titleEnd - 1] == 0x0D) {
                titleEnd -= 1
            }
            previousParagraph = ParagraphLine(
                name: String(decoding: bytes[index..<titleEnd], as: UTF8.self),
                line: lineNumber,
                column: outlineScalarColumn(bytes, lineStart: lineStart, offset: index)
            )

            if lineEnd >= count { break }
            lineStart = nextLineStart(bytes, lineEnd: lineEnd, count: count)
            lineNumber += 1
        }

        return builder.build()
    }

    private static func nextLineStart(
        _ bytes: UnsafeBufferPointer<UInt8>,
        lineEnd: Int,
        count: Int
    ) -> Int {
        if lineEnd >= count { return count + 1 }
        if bytes[lineEnd] == 0x0D,
           lineEnd + 1 < count,
           bytes[lineEnd + 1] == 0x0A {
            return lineEnd + 2
        }
        return lineEnd + 1
    }

    /// Returns 1 for `===` and 2 for `---` when the line is a valid Setext
    /// underline, otherwise `nil`.
    private static func setextLevel(
        _ bytes: UnsafeBufferPointer<UInt8>,
        index: Int,
        lineEnd: Int
    ) -> Int? {
        guard index < lineEnd else { return nil }
        let marker = bytes[index]
        guard marker == 0x3D || marker == 0x2D else { return nil }
        var cursor = index
        while cursor < lineEnd && bytes[cursor] == marker {
            cursor += 1
        }
        while cursor < lineEnd {
            if bytes[cursor] != 0x20 && bytes[cursor] != 0x09 && bytes[cursor] != 0x0D {
                return nil
            }
            cursor += 1
        }
        return marker == 0x3D ? 1 : 2
    }

    private static func isThematicBreak(
        _ bytes: UnsafeBufferPointer<UInt8>,
        index: Int,
        lineEnd: Int
    ) -> Bool {
        guard index < lineEnd else { return false }
        let marker = bytes[index]
        guard marker == 0x2D || marker == 0x2A || marker == 0x5F else { return false }
        var count = 0
        var cursor = index
        while cursor < lineEnd {
            let byte = bytes[cursor]
            if byte == marker {
                count += 1
            } else if byte != 0x20 && byte != 0x09 && byte != 0x0D {
                return false
            }
            cursor += 1
        }
        return count >= 3
    }
}
