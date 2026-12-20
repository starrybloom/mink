import Foundation

/// Parses Roslyn's `textDocument/hover` markdown into the structured
/// `QuickInfo` model rendered by the Quick Info popover.
///
/// Roslyn serializes structured symbol documentation as markdown: a fenced
/// code block holds the signature, followed by a summary and optional
/// `#### Parameters` / `#### Returns` / `#### Exceptions` sections. This parser
/// recovers that structure so the popover can render method and property
/// documentation the way the Pencil `Editor / Method Quick Info` and
/// `Editor / Property Quick Info` frames do. Parsing is tolerant: any section
/// it cannot recognize is dropped rather than mislabelled, and a response with
/// no signature is rejected entirely so an empty answer never covers a symbol.
public enum RoslynHoverParser {

    /// Parses a Roslyn hover payload. `rangeStartLine` is the zero-based line
    /// of the symbol's range (used for the source footer); `documentURI` names
    /// the source file. Returns `nil` when no signature can be recovered.
    public static func parse(
        contents: String,
        documentURI: String,
        rangeStartLine: Int?
    ) -> QuickInfo? {
        let (signature, body) = extractSignatureAndBody(from: contents)
        guard let signature, !signature.isEmpty else { return nil }

        let sections = splitSections(body)
        let documentation = (sections["summary"] ?? sections["_preamble"]).map(plainText)
        let parameters = parseParameters(sections["parameters"])
        let returns = sections["returns"].map(plainText)
        let exceptions = parseExceptions(sections["exceptions"])
        let kind = symbolKind(forSignature: signature)
        let source = sourceLocation(documentURI: documentURI, rangeStartLine: rangeStartLine)

        return QuickInfo(
            signature: signature,
            documentation: documentation,
            parameters: parameters,
            returns: returns,
            exceptions: exceptions,
            sourceLocation: source,
            kind: kind
        )
    }

    static func plainText(_ markdown: String) -> String {
        guard let text = try? AttributedString(
            markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else { return markdown }
        return String(text.characters)
    }

    // MARK: - Signature

    /// Returns the first fenced code block's text as the signature, and the
    /// remaining markdown with that block removed.
    private static func extractSignatureAndBody(from contents: String) -> (String?, String) {
        let pattern = #"```[^\n]*\n([\s\S]*?)\n```"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: contents, range: NSRange(contents.startIndex..., in: contents)),
              let signatureRange = Range(match.range(at: 1), in: contents),
              let blockRange = Range(match.range, in: contents)
        else {
            return (nil, contents)
        }
        let signature = contents[signatureRange]
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var body = contents
        body.removeSubrange(blockRange)
        return (signature, body)
    }

    // MARK: - Sections

    /// Splits markdown after the signature into `####`-headed sections keyed by
    /// lowercased heading name. Text before the first heading is stored under
    /// `_preamble`.
    private static func splitSections(_ body: String) -> [String: String] {
        var buffers: [String: [String]] = ["_preamble": []]
        var current: String?

        for line in body.components(separatedBy: .newlines) {
            if let heading = headingName(from: line) {
                current = heading
                if buffers[heading] == nil { buffers[heading] = [] }
            } else {
                buffers[current ?? "_preamble", default: []].append(line)
            }
        }

        var sections: [String: String] = [:]
        for (key, lines) in buffers {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { sections[key] = text }
        }
        return sections
    }

    private static func headingName(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#"), !trimmed.hasPrefix("```") else { return nil }
        let name = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return name.lowercased()
    }

    // MARK: - Parameters

    private static func parseParameters(_ body: String?) -> [QuickInfo.Parameter] {
        guard let body else { return [] }
        var parameters: [QuickInfo.Parameter] = []
        for item in bulletItems(in: body) {
            let (span, documentation) = splitBacktickAndDescription(item)
            guard let span, let name = trailingIdentifier(in: span) else { continue }
            parameters.append(QuickInfo.Parameter(name: name, documentation: documentation.map(plainText)))
        }
        return parameters
    }

    // MARK: - Exceptions

    private static func parseExceptions(_ body: String?) -> [QuickInfo.ExceptionInfo] {
        guard let body else { return [] }
        var exceptions: [QuickInfo.ExceptionInfo] = []
        for item in bulletItems(in: body) {
            let (type, condition) = splitBacktickAndDescription(item)
            guard let type, !type.isEmpty else { continue }
            exceptions.append(QuickInfo.ExceptionInfo(type: type, condition: condition.map(plainText)))
        }
        return exceptions
    }

    /// Non-empty bullet items (`-` or `*`) from a section body.
    private static func bulletItems(in body: String) -> [String] {
        body.components(separatedBy: .newlines).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("-") || trimmed.hasPrefix("*") else { return nil }
            let content = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            return content.isEmpty ? nil : content
        }
    }

    // MARK: - Item parsing

    /// Splits `\`Type name\` — description` into the backtick span and the text
    /// after a separator. The parameter name is the trailing identifier inside
    /// the backticks; the caller recovers it from the returned span.
    private static func splitBacktickAndDescription(_ item: String) -> (String?, String?) {
        guard let firstTick = item.firstIndex(of: "`") else {
            return splitPlainDescription(item)
        }
        let afterFirst = item.index(after: firstTick)
        guard let secondTick = item[afterFirst...].firstIndex(of: "`") else {
            return (nil, nil)
        }
        let span = String(item[afterFirst..<secondTick])
        let rest = String(item[item.index(after: secondTick)...])
        return (span, descriptionAfterSeparator(rest))
    }

    /// Splits a backtick span such as `int a` into its trailing identifier `a`.
    private static func trailingIdentifier(in span: String) -> String? {
        let name = span
            .components(separatedBy: .whitespaces)
            .last?
            .trimmingCharacters(in: .whitespaces)
        return nonEmpty(name)
    }

    private static func splitPlainDescription(_ item: String) -> (String?, String?) {
        for separator in ["—", "–", "-", ":"] {
            if let index = item.range(of: separator) {
                let name = item[..<index.lowerBound].trimmingCharacters(in: .whitespaces)
                let description = item[item.index(after: index.lowerBound)...]
                    .trimmingCharacters(in: .whitespaces)
                return (nonEmpty(name), nonEmpty(description))
            }
        }
        return (nonEmpty(item), nil)
    }

    private static func descriptionAfterSeparator(_ rest: String) -> String? {
        for separator in ["—", "–", "-", ":"] {
            if let index = rest.range(of: separator) {
                let description = rest[rest.index(after: index.lowerBound)...]
                    .trimmingCharacters(in: .whitespaces)
                return nonEmpty(description)
            }
        }
        return nonEmpty(rest.trimmingCharacters(in: .whitespaces))
    }

    // MARK: - Symbol kind and source

    private static func symbolKind(forSignature signature: String) -> QuickInfo.SymbolKind {
        if signature.contains("{") { return .property }
        if signature.contains("(") { return .method }
        return .other
    }

    private static func sourceLocation(
        documentURI: String,
        rangeStartLine: Int?
    ) -> QuickInfo.SourceLocation? {
        guard let rangeStartLine, rangeStartLine >= 0 else { return nil }
        guard let fileName = URL(string: documentURI)?.lastPathComponent, !fileName.isEmpty else {
            return nil
        }
        return QuickInfo.SourceLocation(namespace: "", fileName: fileName, line: rangeStartLine + 1)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
