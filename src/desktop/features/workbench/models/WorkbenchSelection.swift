import Foundation

/// A text selection in UTF-16 offsets, matching AppKit/TextKit ranges so it can
/// round-trip between the document model, persistent workspace sessions, and
/// the native editor.
public struct WorkbenchSelection: Codable, Equatable, Hashable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    public init(_ range: NSRange) {
        self.location = range.location == NSNotFound ? NSNotFound : max(0, range.location)
        self.length = range.location == NSNotFound ? 0 : max(0, range.length)
    }

    public var range: NSRange {
        NSRange(location: location, length: length)
    }

    /// Clamps the selection to a valid range for text with `utf16Length` units.
    public func clamped(toUTF16Length utf16Length: Int) -> WorkbenchSelection {
        let length = max(0, utf16Length)
        if location == NSNotFound {
            return WorkbenchSelection(location: length, length: 0)
        }
        let clampedLocation = min(max(0, location), length)
        let clampedLength = min(max(0, self.length), length - clampedLocation)
        return WorkbenchSelection(location: clampedLocation, length: clampedLength)
    }
}
