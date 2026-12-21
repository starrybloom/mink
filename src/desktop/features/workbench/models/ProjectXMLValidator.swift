import Foundation

/// One-based UTF-16 position in a document's text.
struct ProjectXMLPosition: Sendable, Equatable {
    let line: Int
    let column: Int
}

/// First well-formedness error found in project XML.
///
/// `start` is the first UTF-16 position of the offending construct and `end`
/// is the exclusive UTF-16 position immediately after it. Coordinates are
/// one-based UTF-16 line and column values, matching `WorkbenchDiagnostic`.
struct ProjectXMLFailure: Sendable, Equatable {
    let message: String
    let start: ProjectXMLPosition
    let end: ProjectXMLPosition
}

enum ProjectXMLValidation: Sendable, Equatable {
    case valid
    case invalid(ProjectXMLFailure)
    case cancelled
}

/// Offline, single-pass well-formedness checker for project XML (`#59`).
///
/// The checker inspects syntax only: it never resolves entities, reads DTDs or
/// touches the filesystem, and it makes no judgments about MSBuild properties,
/// items or project semantics. Unknown but well-formed elements and attributes
/// are valid. Coordinates count UTF-16 code units (LF, CRLF and CR line
/// endings are each a single line break), so diagnostics line up with editor
/// markers even after non-ASCII text.
enum ProjectXMLValidator {
    /// Files validated as project XML. Extension matching is case-insensitive.
    static let fileExtensions: Set<String> = [
        "csproj", "fsproj", "vbproj", "proj", "props", "targets", "xml", "config",
    ]

    /// Larger documents are skipped to bound memory and CPU on typing pauses.
    static let maximumUTF16Length = 2 * 1024 * 1024

    /// Maximum element nesting depth before reporting an error.
    static let maximumDepth = 512

    static let diagnosticCode = "XML001"

    static func handles(fileName: String) -> Bool {
        let base = (fileName as NSString).lastPathComponent
        let ext = (base as NSString).pathExtension.lowercased()
        return !ext.isEmpty && fileExtensions.contains(ext)
    }

    static func failure(in text: String) -> ProjectXMLFailure? {
        if case let .invalid(failure) = validate(text) {
            return failure
        }
        return nil
    }

    static func validate(
        _ text: String,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> ProjectXMLValidation {
        guard text.utf16.count <= maximumUTF16Length else { return .valid }
        var scanner = Scanner(units: Array(text.utf16), isCancelled: isCancelled)
        return scanner.run()
    }
}

private extension ProjectXMLValidator {
    struct OpenTag {
        let name: String
        let start: ProjectXMLPosition
        let end: ProjectXMLPosition
    }

    struct Scanner {
        let units: [UInt16]
        let count: Int
        let isCancelled: @Sendable () -> Bool

        var index = 0
        var line = 1
        var column = 1
        var stack: [OpenTag] = []
        var sawRoot = false
        var rootClosed = false
        var sawDoctype = false
        var documentStartIndex = 0
        var iteration = 0
        var cancelled = false

        init(units: [UInt16], isCancelled: @escaping @Sendable () -> Bool) {
            self.units = units
            self.count = units.count
            self.isCancelled = isCancelled
        }

        mutating func run() -> ProjectXMLValidation {
            if count > 0, units[0] == 0xFEFF {
                index = 1
            }
            documentStartIndex = index

            while index < count {
                iteration &+= 1
                if iteration & 0x3FF == 0, isCancelled() { return .cancelled }
                let unit = units[index]

                if stack.isEmpty {
                    if isSpace(unit) {
                        advance()
                        continue
                    }
                    if rootClosed {
                        if let failure = consumeTrailingMarkup(unit) {
                            return outcome(failure)
                        }
                        continue
                    }
                    if unit == 0x3C { // <
                        if let failure = consumeMarkupBeforeRoot() {
                            return outcome(failure)
                        }
                        continue
                    }
                    let start = position()
                    if let failure = consumeChar() {
                        return outcome(failure)
                    }
                    return outcome(
                        ProjectXMLFailure(
                            message: "Text is not allowed outside the root element.",
                            start: start,
                            end: position()
                        )
                    )
                } else {
                    if unit == 0x3C { // <
                        if let failure = consumeMarkupInsideRoot() {
                            return outcome(failure)
                        }
                    } else if unit == 0x26 { // &
                        if let failure = consumeEntityReference() {
                            return outcome(failure)
                        }
                    } else if unit == 0x5D, matchesASCII("]]>") {
                        let start = position()
                        advance()
                        advance()
                        advance()
                        return outcome(
                            ProjectXMLFailure(
                                message: "']]>' is not allowed in text.",
                                start: start,
                                end: position()
                            )
                        )
                    } else if let failure = consumeChar() {
                        return outcome(failure)
                    }
                }
            }

            if let open = stack.last {
                return outcome(
                    ProjectXMLFailure(
                        message: "Tag <\(open.name)> is not closed.",
                        start: open.start,
                        end: open.end
                    )
                )
            }
            if !sawRoot {
                let start = ProjectXMLPosition(line: 1, column: 1)
                return outcome(
                    ProjectXMLFailure(
                        message: "Expected a root element.",
                        start: start,
                        end: start
                    )
                )
            }
            return .valid
        }

        // MARK: - Markup dispatch

        mutating func consumeTrailingMarkup(_ unit: UInt16) -> ProjectXMLFailure? {
            if unit == 0x3C {
                if matchesASCII("<!--") { return consumeComment() }
                if matchesASCII("<?") { return consumeProcessingInstruction() }
                let start = position()
                if matchesASCII("<!DOCTYPE") {
                    advanceASCII(9)
                    return failure("Only one root element is allowed.", from: start)
                }
                if matchesASCII("</") {
                    advance()
                    advance()
                    return failure("Unexpected closing tag after the root element.", from: start)
                }
                if matchesASCII("<!") {
                    advance()
                    advance()
                    return failure("Invalid markup declaration.", from: start)
                }
                advance()
                return failure("Only one root element is allowed.", from: start)
            }
            let start = position()
            if let failure = consumeChar() { return failure }
            return failure("Text is not allowed outside the root element.", from: start)
        }

        mutating func consumeMarkupBeforeRoot() -> ProjectXMLFailure? {
            if matchesASCII("<!--") { return consumeComment() }
            if matchesASCII("<?") { return consumeProcessingInstruction() }
            if matchesASCII("<![CDATA[") { return consumeCDATA(outsideRoot: true) }
            if matchesASCII("<!DOCTYPE") { return consumeDoctype() }
            if matchesASCII("<!") {
                let start = position()
                advance()
                advance()
                return failure("Invalid markup declaration.", from: start)
            }
            if matchesASCII("</") {
                let start = position()
                advance()
                advance()
                if let failure = consumeChar() { return failure }
                return failure("Unexpected closing tag.", from: start)
            }
            guard index + 1 < count, isNameStartChar(at: index + 1) else {
                let start = position()
                advance()
                if index < count, let failure = consumeChar() { return failure }
                return failure("Invalid tag name.", from: start)
            }
            return consumeOpeningTag()
        }

        mutating func consumeMarkupInsideRoot() -> ProjectXMLFailure? {
            if matchesASCII("<!--") { return consumeComment() }
            if matchesASCII("<![CDATA[") { return consumeCDATA(outsideRoot: false) }
            if matchesASCII("<!DOCTYPE") {
                let start = position()
                advanceASCII(9)
                return failure("DOCTYPE declaration is only allowed before the root element.", from: start)
            }
            if matchesASCII("<!") {
                let start = position()
                advance()
                advance()
                return failure("Invalid markup declaration.", from: start)
            }
            if matchesASCII("<?") { return consumeProcessingInstruction() }
            if matchesASCII("</") { return consumeClosingTag() }
            guard index + 1 < count, isNameStartChar(at: index + 1) else {
                let start = position()
                advance()
                if index < count, let failure = consumeChar() { return failure }
                return failure("Invalid tag name.", from: start)
            }
            return consumeOpeningTag()
        }

        // MARK: - Tags

        mutating func consumeOpeningTag() -> ProjectXMLFailure? {
            let tagStart = position()
            advance() // '<'
            guard let name = parseName() else {
                let start = position()
                advance()
                return failure("Invalid tag name.", from: start)
            }

            var attributes = Set<String>()
            var tagIteration = 0
            while true {
                tagIteration &+= 1
                if tagIteration & 0xFF == 0, isCancelled() {
                    cancelled = true
                    return failure("Validation was cancelled.", from: tagStart)
                }
                let hadSpace = skipWhitespace()
                guard index < count else {
                    return ProjectXMLFailure(
                        message: "Start tag <\(name)> is not closed.",
                        start: tagStart,
                        end: position()
                    )
                }
                let unit = units[index]
                if unit == 0x3E { // >
                    advance()
                    let tagEnd = position()
                    if stack.isEmpty, rootClosed {
                        return ProjectXMLFailure(
                            message: "Only one root element is allowed.",
                            start: tagStart,
                            end: tagEnd
                        )
                    }
                    if stack.count >= ProjectXMLValidator.maximumDepth {
                        return ProjectXMLFailure(
                            message: "Elements are nested too deeply (limit \(ProjectXMLValidator.maximumDepth)).",
                            start: tagStart,
                            end: tagEnd
                        )
                    }
                    if stack.isEmpty { sawRoot = true }
                    stack.append(OpenTag(name: name, start: tagStart, end: tagEnd))
                    return nil
                }
                if unit == 0x2F { // /
                    let slashStart = position()
                    advance()
                    guard index < count, units[index] == 0x3E else {
                        if index < count, let failure = consumeChar() { return failure }
                        return ProjectXMLFailure(
                            message: "Expected '>' after '/' in tag <\(name)>.",
                            start: slashStart,
                            end: position()
                        )
                    }
                    advance()
                    let tagEnd = position()
                    if stack.isEmpty {
                        if rootClosed {
                            return ProjectXMLFailure(
                                message: "Only one root element is allowed.",
                                start: tagStart,
                                end: tagEnd
                            )
                        }
                        sawRoot = true
                        rootClosed = true
                    }
                    return nil
                }
                if !hadSpace {
                    let start = position()
                    if let failure = consumeChar() { return failure }
                    return failure("Expected whitespace before attribute in tag <\(name)>.", from: start)
                }

                let attrStart = position()
                guard let attrName = parseName() else {
                    if let failure = consumeChar() { return failure }
                    return failure("Invalid attribute name in tag <\(name)>.", from: attrStart)
                }
                if !attributes.insert(attrName).inserted {
                    return ProjectXMLFailure(
                        message: "Duplicate attribute '\(attrName)'.",
                        start: attrStart,
                        end: position()
                    )
                }
                _ = skipWhitespace()
                guard index < count else {
                    return ProjectXMLFailure(
                        message: "Attribute '\(attrName)' is missing a value.",
                        start: attrStart,
                        end: position()
                    )
                }
                guard units[index] == 0x3D else { // =
                    if let failure = consumeChar() { return failure }
                    return failure("Expected '=' after attribute '\(attrName)'.", from: attrStart)
                }
                advance()
                _ = skipWhitespace()
                guard index < count else {
                    return ProjectXMLFailure(
                        message: "Attribute '\(attrName)' is missing a value.",
                        start: attrStart,
                        end: position()
                    )
                }
                let quote = units[index]
                guard quote == 0x22 || quote == 0x27 else {
                    if let failure = consumeChar() { return failure }
                    return failure("Attribute '\(attrName)' value must be quoted.", from: attrStart)
                }
                advance()
                if let failure = consumeAttributeValue(
                    quote: quote,
                    name: attrName,
                    start: attrStart
                ) {
                    return failure
                }
            }
        }

        mutating func consumeAttributeValue(
            quote: UInt16,
            name: String,
            start: ProjectXMLPosition
        ) -> ProjectXMLFailure? {
            var localIteration = 0
            while true {
                localIteration &+= 1
                if localIteration & 0x3FF == 0, isCancelled() {
                    cancelled = true
                    return failureAtCurrent(start, message: "Validation was cancelled.")
                }
                guard index < count else {
                    return ProjectXMLFailure(
                        message: "Attribute '\(name)' value is not closed.",
                        start: start,
                        end: position()
                    )
                }
                let unit = units[index]
                if unit == quote {
                    advance()
                    return nil
                }
                if unit == 0x3C { // <
                    if let failure = consumeChar() { return failure }
                    return failure("Attribute '\(name)' value cannot contain '<'.", from: start)
                }
                if unit == 0x26 { // &
                    if let failure = consumeEntityReference() { return failure }
                    continue
                }
                if let failure = consumeChar() { return failure }
            }
        }

        mutating func consumeClosingTag() -> ProjectXMLFailure? {
            let tagStart = position()
            advance() // <
            advance() // /
            guard let name = parseName() else {
                if index < count, let failure = consumeChar() { return failure }
                return failure("Expected a tag name after '</'.", from: tagStart)
            }
            _ = skipWhitespace()
            guard index < count else {
                return ProjectXMLFailure(
                    message: "Closing tag </\(name)> is not closed.",
                    start: tagStart,
                    end: position()
                )
            }
            guard units[index] == 0x3E else {
                if let failure = consumeChar() { return failure }
                return failure("Expected '>' to close tag </\(name)>.", from: tagStart)
            }
            advance()
            let tagEnd = position()
            guard let open = stack.last else {
                return ProjectXMLFailure(
                    message: "Unexpected closing tag </\(name)>.",
                    start: tagStart,
                    end: tagEnd
                )
            }
            guard open.name == name else {
                return ProjectXMLFailure(
                    message: "Closing tag </\(name)> does not match <\(open.name)>.",
                    start: tagStart,
                    end: tagEnd
                )
            }
            stack.removeLast()
            if stack.isEmpty { rootClosed = true }
            return nil
        }

        // MARK: - Comments, CDATA, processing instructions and DOCTYPE

        mutating func consumeComment() -> ProjectXMLFailure? {
            let start = position()
            advanceASCII(4) // <!--
            var localIteration = 0
            while index < count {
                localIteration &+= 1
                if localIteration & 0x3FF == 0, isCancelled() {
                    cancelled = true
                    return failureAtCurrent(start, message: "Validation was cancelled.")
                }
                if matchesASCII("-->") {
                    advanceASCII(3)
                    return nil
                }
                if units[index] == 0x2D, index + 1 < count, units[index + 1] == 0x2D {
                    let badStart = position()
                    advance()
                    advance()
                    return failure("'--' is not allowed inside a comment.", from: badStart)
                }
                if let failure = consumeChar() { return failure }
            }
            return ProjectXMLFailure(
                message: "Comment is not closed.",
                start: start,
                end: position()
            )
        }

        mutating func consumeCDATA(outsideRoot: Bool) -> ProjectXMLFailure? {
            let start = position()
            advanceASCII(9) // <![CDATA[
            if outsideRoot {
                return failure("CDATA section is not allowed outside the root element.", from: start)
            }
            var localIteration = 0
            while index < count {
                localIteration &+= 1
                if localIteration & 0x3FF == 0, isCancelled() {
                    cancelled = true
                    return failureAtCurrent(start, message: "Validation was cancelled.")
                }
                if matchesASCII("]]>") {
                    advanceASCII(3)
                    return nil
                }
                if let failure = consumeChar() { return failure }
            }
            return ProjectXMLFailure(
                message: "CDATA section is not closed.",
                start: start,
                end: position()
            )
        }

        mutating func consumeProcessingInstruction() -> ProjectXMLFailure? {
            let start = position()
            let startIndex = index
            advanceASCII(2) // <?
            guard let target = parseName() else {
                return failure("Processing instruction is missing a target.", from: start)
            }
            let lower = target.lowercased()
            if lower == "xml" {
                guard startIndex == documentStartIndex, target == "xml" else {
                    return failure("XML declaration is only allowed at the start of the document.", from: start)
                }
            }
            if index < count, !isSpace(units[index]), !matchesASCII("?>") {
                return failure("Expected whitespace after processing instruction target.", from: start)
            }
            var localIteration = 0
            while index < count {
                localIteration &+= 1
                if localIteration & 0x3FF == 0, isCancelled() {
                    cancelled = true
                    return failureAtCurrent(start, message: "Validation was cancelled.")
                }
                if matchesASCII("?>") {
                    advanceASCII(2)
                    return nil
                }
                if let failure = consumeChar() { return failure }
            }
            return ProjectXMLFailure(
                message: "Processing instruction is not closed.",
                start: start,
                end: position()
            )
        }

        mutating func consumeDoctype() -> ProjectXMLFailure? {
            let start = position()
            if sawDoctype {
                advanceASCII(9)
                return failure("Duplicate DOCTYPE declaration.", from: start)
            }
            if stack.isEmpty && (sawRoot || rootClosed) {
                advanceASCII(9)
                return failure("DOCTYPE declaration is only allowed before the root element.", from: start)
            }
            advanceASCII(9) // <!DOCTYPE
            guard index < count, isSpace(units[index]) else {
                return failure("DOCTYPE declaration is malformed.", from: start)
            }
            var bracketDepth = 0
            var quote: UInt16?
            var localIteration = 0
            while index < count {
                localIteration &+= 1
                if localIteration & 0x3FF == 0, isCancelled() {
                    cancelled = true
                    return failureAtCurrent(start, message: "Validation was cancelled.")
                }
                if let activeQuote = quote {
                    if units[index] == activeQuote {
                        quote = nil
                        advance()
                    } else if let failure = consumeChar() {
                        return failure
                    }
                    continue
                }
                let unit = units[index]
                if matchesASCII("<!--") {
                    if let failure = consumeComment() { return failure }
                    continue
                }
                if unit == 0x22 || unit == 0x27 { // " or '
                    quote = unit
                    advance()
                    continue
                }
                if unit == 0x5B { // [
                    bracketDepth += 1
                    advance()
                    continue
                }
                if unit == 0x5D { // ]
                    if bracketDepth > 0 { bracketDepth -= 1 }
                    advance()
                    continue
                }
                if unit == 0x3E, bracketDepth == 0 {
                    advance()
                    sawDoctype = true
                    return nil
                }
                if let failure = consumeChar() { return failure }
            }
            return ProjectXMLFailure(
                message: "DOCTYPE declaration is not closed.",
                start: start,
                end: position()
            )
        }

        // MARK: - Entities and characters

        mutating func consumeEntityReference() -> ProjectXMLFailure? {
            let start = position()
            advance() // &
            guard index < count else {
                return failure("Malformed entity reference.", from: start)
            }
            if units[index] == 0x23 { // #
                advance()
                guard index < count else {
                    return failure("Malformed character reference.", from: start)
                }
                var value: UInt32 = 0
                var digits = 0
                if units[index] == 0x78 { // x
                    advance()
                    while index < count, let digit = hexValue(units[index]) {
                        if value <= 0x10FFFF {
                            value = value * 16 + UInt32(digit)
                        }
                        digits += 1
                        advance()
                    }
                } else {
                    while index < count, units[index] >= 0x30, units[index] <= 0x39 {
                        if value <= 0x10FFFF {
                            value = value * 10 + UInt32(units[index] - 0x30)
                        }
                        digits += 1
                        advance()
                    }
                }
                guard digits > 0 else {
                    return failure("Malformed character reference.", from: start)
                }
                guard index < count, units[index] == 0x3B else {
                    return failure("Malformed character reference.", from: start)
                }
                advance() // ;
                guard Self.isValidXMLScalar(value) else {
                    return failure("Invalid character reference.", from: start)
                }
                return nil
            }

            guard index < count, isNameStartChar(at: index) else {
                return failure("Malformed entity reference.", from: start)
            }
            consumeNameChar()
            while index < count, isNameChar(at: index) {
                consumeNameChar()
            }
            guard index < count, units[index] == 0x3B else {
                return failure("Malformed entity reference.", from: start)
            }
            advance() // ;
            return nil
        }

        mutating func consumeChar() -> ProjectXMLFailure? {
            let unit = units[index]
            if unit < 0x20 {
                if unit == 0x09 || unit == 0x0A || unit == 0x0D {
                    advance()
                    return nil
                }
                let start = position()
                advance()
                return failure("Invalid character in document.", from: start)
            }
            if unit == 0xFFFE || unit == 0xFFFF {
                let start = position()
                advance()
                return failure("Invalid character in document.", from: start)
            }
            if unit >= 0xD800, unit <= 0xDBFF {
                let start = position()
                if index + 1 < count {
                    let low = units[index + 1]
                    if low >= 0xDC00, low <= 0xDFFF {
                        advance()
                        advance()
                        return nil
                    }
                }
                advance()
                return failure("Invalid character in document.", from: start)
            }
            if unit >= 0xDC00, unit <= 0xDFFF {
                let start = position()
                advance()
                return failure("Invalid character in document.", from: start)
            }
            advance()
            return nil
        }

        static func isValidXMLScalar(_ value: UInt32) -> Bool {
            value == 0x09 || value == 0x0A || value == 0x0D
                || (value >= 0x20 && value <= 0xD7FF)
                || (value >= 0xE000 && value <= 0xFFFD)
                || (value >= 0x10000 && value <= 0x10FFFF)
        }

        // MARK: - Names

        mutating func parseName() -> String? {
            guard index < count, isNameStartChar(at: index) else { return nil }
            let start = index
            consumeNameChar()
            while index < count, isNameChar(at: index) {
                consumeNameChar()
            }
            return String(decoding: units[start..<index], as: UTF16.self)
        }

        mutating func consumeNameChar() {
            let unit = units[index]
            if unit >= 0xD800, unit <= 0xDBFF, index + 1 < count {
                advance()
                advance()
            } else {
                advance()
            }
        }

        func isNameStartChar(at position: Int) -> Bool {
            guard position < count else { return false }
            let unit = units[position]
            if unit < 0x80 {
                return (unit >= 0x41 && unit <= 0x5A)
                    || (unit >= 0x61 && unit <= 0x7A)
                    || unit == 0x3A || unit == 0x5F
            }
            if unit >= 0xD800, unit <= 0xDBFF {
                guard position + 1 < count else { return false }
                let low = units[position + 1]
                guard low >= 0xDC00, low <= 0xDFFF else { return false }
                let scalar = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                return scalar <= 0xEFFFF
            }
            return isBMPNameStart(unit)
        }

        func isNameChar(at position: Int) -> Bool {
            guard position < count else { return false }
            let unit = units[position]
            if unit < 0x80 {
                return (unit >= 0x41 && unit <= 0x5A)
                    || (unit >= 0x61 && unit <= 0x7A)
                    || (unit >= 0x30 && unit <= 0x39)
                    || unit == 0x3A || unit == 0x5F || unit == 0x2D || unit == 0x2E
            }
            if unit >= 0xD800, unit <= 0xDBFF {
                return isNameStartChar(at: position)
            }
            if unit >= 0xDC00, unit <= 0xDFFF { return false }
            return isBMPNameStart(unit) || isBMPNameExtra(unit)
        }

        func isBMPNameStart(_ unit: UInt16) -> Bool {
            switch unit {
            case 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x2FF,
                 0x370...0x37D, 0x37F...0x1FFF,
                 0x200C...0x200D, 0x2070...0x218F,
                 0x2C00...0x2FEF, 0x3001...0xD7FF,
                 0xF900...0xFDCF, 0xFDF0...0xFFFD:
                return true
            default:
                return false
            }
        }

        func isBMPNameExtra(_ unit: UInt16) -> Bool {
            switch unit {
            case 0xB7, 0x0300...0x036F, 0x203F...0x2040:
                return true
            default:
                return false
            }
        }

        // MARK: - Low-level scanning

        mutating func advance() {
            let unit = units[index]
            if unit == 0x0D {
                index += 1
                if index < count, units[index] == 0x0A { index += 1 }
                line += 1
                column = 1
            } else if unit == 0x0A {
                index += 1
                line += 1
                column = 1
            } else {
                index += 1
                column += 1
            }
        }

        mutating func advanceASCII(_ amount: Int) {
            for _ in 0..<amount where index < count {
                advance()
            }
        }

        mutating func skipWhitespace() -> Bool {
            var skipped = false
            while index < count, isSpace(units[index]) {
                advance()
                skipped = true
            }
            return skipped
        }

        func isSpace(_ unit: UInt16) -> Bool {
            unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
        }

        func hexValue(_ unit: UInt16) -> Int? {
            switch unit {
            case 0x30...0x39: return Int(unit - 0x30)
            case 0x41...0x46: return Int(unit - 0x41) + 10
            case 0x61...0x66: return Int(unit - 0x61) + 10
            default: return nil
            }
        }

        func matchesASCII(_ ascii: StaticString) -> Bool {
            let length = ascii.utf8CodeUnitCount
            guard index + length <= count else { return false }
            let bytes = ascii.utf8Start
            for offset in 0..<length where units[index + offset] != UInt16(bytes[offset]) {
                return false
            }
            return true
        }

        func position() -> ProjectXMLPosition {
            ProjectXMLPosition(line: line, column: column)
        }

        func failure(_ message: String, from start: ProjectXMLPosition) -> ProjectXMLFailure {
            ProjectXMLFailure(message: message, start: start, end: position())
        }

        func outcome(_ failure: ProjectXMLFailure) -> ProjectXMLValidation {
            cancelled ? .cancelled : .invalid(failure)
        }

        func failureAtCurrent(
            _ start: ProjectXMLPosition,
            message: String
        ) -> ProjectXMLFailure {
            ProjectXMLFailure(message: message, start: start, end: position())
        }
    }
}
