import Foundation

/// A concrete UTF-16 replacement ready to apply to an editor text storage.
public struct EditorTextEdit: Sendable, Equatable, Hashable {
    public let range: UTF16Range
    public let replacement: String

    public init(range: UTF16Range, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}
