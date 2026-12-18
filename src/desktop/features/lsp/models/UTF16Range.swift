import Foundation

/// A range in UTF-16 code units, matching TextKit and AppKit text ranges.
public struct UTF16Range: Sendable, Equatable, Hashable {
    public let location: Int
    public let length: Int

    public init(location: Int, length: Int) {
        self.location = max(0, location)
        self.length = max(0, length)
    }

    public init(_ range: NSRange) {
        self.init(location: range.location == NSNotFound ? 0 : range.location, length: range.length)
    }

    public var nsRange: NSRange {
        NSRange(location: location, length: length)
    }

    public var end: Int {
        location + length
    }
}
