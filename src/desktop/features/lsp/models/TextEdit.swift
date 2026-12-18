import Foundation

/// A language-server text edit expressed in LSP positions. Additional edits
/// on a completion item use this form, for example inserting required `using`
/// directives.
public struct TextEdit: Identifiable, Sendable, Equatable, Hashable {
    public let range: LspRange
    public let newText: String

    public var id: String {
        "\(range.start.line):\(range.start.character)-\(range.end.line):\(range.end.character)->\(newText)"
    }

    public init(range: LspRange, newText: String) {
        self.range = range
        self.newText = newText
    }
}
