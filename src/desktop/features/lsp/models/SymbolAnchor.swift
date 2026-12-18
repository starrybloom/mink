import Foundation

/// The identifier a Quick Info request belongs to. Keeping the range on the
/// presentation prevents a delayed response from covering another symbol.
public struct SymbolAnchor: Sendable, Equatable, Hashable {
    public let symbol: String
    public let range: UTF16Range

    public init(symbol: String, range: UTF16Range) {
        self.symbol = symbol
        self.range = range
    }
}

/// The visible Quick Info popover state.
public struct QuickInfoPresentation: Sendable, Equatable {
    public let info: QuickInfo
    public let anchor: SymbolAnchor

    public init(info: QuickInfo, anchor: SymbolAnchor) {
        self.info = info
        self.anchor = anchor
    }
}
