import Foundation

/// A zero-based position in a source document using UTF-16 character offsets,
/// matching the Language Server Protocol convention.
public struct LspPosition: Sendable, Equatable, Hashable {
    public let line: Int
    public let character: Int

    public init(line: Int, character: Int) {
        self.line = max(0, line)
        self.character = max(0, character)
    }
}
