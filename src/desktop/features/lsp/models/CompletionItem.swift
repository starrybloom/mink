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
    public let additionalTextEdits: [TextEdit]

    public var id: String {
        "\(label)|\(kind.rawValue)|\(insertText ?? label)|\(detail ?? "")"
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
        additionalTextEdits: [TextEdit] = []
    ) {
        self.label = label
        self.kind = kind
        self.detail = detail
        self.documentation = documentation
        self.insertText = insertText
        self.replacementRange = replacementRange
        self.additionalTextEdits = additionalTextEdits
    }
}
