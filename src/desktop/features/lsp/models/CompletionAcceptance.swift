import Foundation

/// The complete, single undoable outcome of accepting a completion item: the
/// replacement edits, the resulting document text, and the new caret offset.
public struct CompletionAcceptance: Sendable, Equatable {
    public let itemID: String
    /// Edits sorted by ascending location. Applying them from the bottom of
    /// the document keeps every earlier range valid.
    public let edits: [EditorTextEdit]
    public let resultingText: String
    public let caretUTF16Location: Int

    public init(
        itemID: String,
        edits: [EditorTextEdit],
        resultingText: String,
        caretUTF16Location: Int
    ) {
        self.itemID = itemID
        self.edits = edits
        self.resultingText = resultingText
        self.caretUTF16Location = caretUTF16Location
    }

    public var selection: UTF16Range {
        UTF16Range(location: caretUTF16Location, length: 0)
    }
}
