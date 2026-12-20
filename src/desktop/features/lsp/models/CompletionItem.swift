import Foundation

/// A single member or symbol suggestion returned by the language service.
public struct CompletionItem: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable, Hashable, CaseIterable {
        case method
        case property
        case field
        case event
        case type
        case keyword
        case variable
        case namespace
        case constant
        case other
    }

    public let label: String
    public let kind: Kind
    public let detail: String?
    public let documentation: String?
    public let insertText: String?
    public let replacementRange: LspRange?
    let filterText: String?
    let preselect: Bool
    let resolveData: String?
    public let additionalTextEdits: [TextEdit]

    public var id: String {
        "\(label)|\(kind.rawValue)|\(insertText ?? label)|\(detail ?? "")"
    }

    var quickInfo: QuickInfo? {
        guard let documentation, !documentation.isEmpty else { return nil }
        if let info = RoslynHoverParser.parse(contents: documentation, documentURI: "", rangeStartLine: nil) {
            return info
        }
        return QuickInfo(signature: label, documentation: RoslynHoverParser.plainText(documentation), kind: kind == .method ? .method : .property)
    }

    var importHint: String? {
        for edit in additionalTextEdits {
            for line in edit.newText.split(whereSeparator: \.isNewline) {
                let directive = line.trimmingCharacters(in: .whitespaces)
                if directive.hasPrefix("using "), directive.hasSuffix(";") {
                    return String(directive.dropFirst(6).dropLast())
                }
            }
        }
        return nil
    }

    public var resolvedInsertText: String {
        insertText ?? label
    }

    public init(
        label: String,
        kind: Kind,
        detail: String? = nil,
        documentation: String? = nil,
        insertText: String? = nil,
        replacementRange: LspRange? = nil,
        additionalTextEdits: [TextEdit] = [],
        filterText: String? = nil,
        preselect: Bool = false,
        resolveData: String? = nil
    ) {
        self.filterText = filterText
        self.preselect = preselect
        self.resolveData = resolveData
        self.label = label
        self.kind = kind
        self.detail = detail
        self.documentation = documentation
        self.insertText = insertText
        self.replacementRange = replacementRange
        self.additionalTextEdits = additionalTextEdits
    }
}
