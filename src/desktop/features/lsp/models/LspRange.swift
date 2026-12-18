import Foundation

/// A half-open range between two zero-based LSP positions.
public struct LspRange: Sendable, Equatable, Hashable {
    public let start: LspPosition
    public let end: LspPosition

    public init(start: LspPosition, end: LspPosition) {
        self.start = start
        self.end = end
    }

    public init(line: Int, startCharacter: Int, endCharacter: Int) {
        self.init(
            start: LspPosition(line: line, character: startCharacter),
            end: LspPosition(line: line, character: endCharacter)
        )
    }
}
