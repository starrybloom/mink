import CoreGraphics
import Foundation

/// A restorable cursor/selection/scroll snapshot recorded for navigation (#73).
public struct NavigationLocation: Sendable, Equatable {
    public let documentID: String
    public let path: String?
    public let fileName: String
    public let selection: WorkbenchSelection?
    public let cursorLine: Int
    public let cursorColumn: Int
    public let scrollOffset: CGFloat
    /// Caller snapshots restore the exact recorded scroll offset; jump
    /// destinations reveal their selected declaration so Forward retraces the
    /// jump with the destination visible.
    public let revealsSelection: Bool

    public init(
        documentID: String,
        path: String? = nil,
        fileName: String,
        selection: WorkbenchSelection? = nil,
        cursorLine: Int,
        cursorColumn: Int,
        scrollOffset: CGFloat = 0,
        revealsSelection: Bool = false
    ) {
        self.documentID = documentID
        self.path = path
        self.fileName = fileName
        self.selection = selection
        self.cursorLine = max(1, cursorLine)
        self.cursorColumn = max(1, cursorColumn)
        self.scrollOffset = max(0, scrollOffset.isFinite ? scrollOffset : 0)
        self.revealsSelection = revealsSelection
    }

    public func revealingSelection() -> NavigationLocation {
        NavigationLocation(
            documentID: documentID,
            path: path,
            fileName: fileName,
            selection: selection,
            cursorLine: cursorLine,
            cursorColumn: cursorColumn,
            scrollOffset: scrollOffset,
            revealsSelection: true
        )
    }

    public var targetLine: Int { cursorLine }

    public var forwardLabel: String {
        "Forward to \(fileName) · \(targetLine)"
    }

    public static func snapshot(of document: WorkbenchDocument) -> NavigationLocation {
        NavigationLocation(
            documentID: document.id,
            path: document.fileURL?.path,
            fileName: document.fileName,
            selection: document.selection,
            cursorLine: document.cursorLine,
            cursorColumn: document.cursorColumn,
            scrollOffset: document.scrollOffset
        )
    }
}

/// The Back/Forward trail of deliberate jumps (#73). Back and Forward only
/// move the cursor through recorded entries; a new jump after stepping back
/// discards the obsolete forward branch.
public struct NavigationHistory: Sendable, Equatable {
    public private(set) var entries: [NavigationLocation] = []
    public private(set) var currentIndex: Int?

    public init() {}

    public var canGoBack: Bool {
        guard let currentIndex else { return false }
        return currentIndex > 0
    }

    public var canGoForward: Bool {
        guard let currentIndex else { return false }
        return currentIndex + 1 < entries.count
    }

    public var current: NavigationLocation? {
        guard let currentIndex, entries.indices.contains(currentIndex) else { return nil }
        return entries[currentIndex]
    }

    public var backwardDestination: NavigationLocation? {
        guard let currentIndex, currentIndex > 0, entries.indices.contains(currentIndex - 1) else {
            return nil
        }
        return entries[currentIndex - 1]
    }

    public var forwardDestination: NavigationLocation? {
        guard let currentIndex, currentIndex + 1 < entries.count else { return nil }
        return entries[currentIndex + 1]
    }

    /// Records a deliberate jump from `caller` to `destination`.
    public mutating func recordJump(from caller: NavigationLocation, to destination: NavigationLocation) {
        guard caller != destination else { return }
        if entries.isEmpty || currentIndex == nil {
            entries = [caller]
            currentIndex = 0
        } else if let index = currentIndex, entries.indices.contains(index) {
            entries = Array(entries.prefix(index + 1))
            if let last = entries.last, last.documentID == caller.documentID {
                entries[entries.count - 1] = caller
            } else if entries.last != caller {
                entries.append(caller)
            }
        } else {
            entries = [caller]
            currentIndex = 0
        }
        if entries.last == destination {
            currentIndex = entries.count - 1
            return
        }
        entries.append(destination)
        currentIndex = entries.count - 1
    }

    /// Moves one step backward along the trail and returns the destination.
    public mutating func stepBack() -> NavigationLocation? {
        guard let currentIndex, currentIndex > 0 else { return nil }
        self.currentIndex = currentIndex - 1
        return entries[currentIndex - 1]
    }

    /// Moves one step forward along the trail and returns the destination.
    public mutating func stepForward() -> NavigationLocation? {
        guard let currentIndex, currentIndex + 1 < entries.count else { return nil }
        self.currentIndex = currentIndex + 1
        return entries[currentIndex + 1]
    }

    public mutating func setCurrentIndex(_ index: Int?) {
        guard let index else {
            currentIndex = nil
            return
        }
        guard entries.indices.contains(index) else { return }
        currentIndex = index
    }

    public mutating func clear() {
        entries.removeAll()
        currentIndex = nil
    }
}
