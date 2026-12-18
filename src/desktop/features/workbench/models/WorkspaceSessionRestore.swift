import CoreGraphics
import Foundation

/// One file-backed tab queued for restoration in the active workspace.
public struct WorkbenchSessionRestoreItem: Equatable, Sendable {
    public let documentID: String
    public let fileName: String
    public let cursorLine: Int
    public let cursorColumn: Int
    public let selection: WorkbenchSelection?
    public let scrollOffset: CGFloat
    public let isPinned: Bool
    public let isActive: Bool

    public init(
        documentID: String,
        fileName: String,
        cursorLine: Int = 1,
        cursorColumn: Int = 1,
        selection: WorkbenchSelection? = nil,
        scrollOffset: CGFloat = 0,
        isPinned: Bool = false,
        isActive: Bool = false
    ) {
        self.documentID = documentID
        self.fileName = fileName
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.selection = selection
        self.scrollOffset = scrollOffset
        self.isPinned = isPinned
        self.isActive = isActive
    }
}

/// A non-blocking report for a saved tab that could not be restored.
public struct WorkspaceSessionIssue: Equatable, Sendable {
    public let documentID: String
    public let fileName: String
    public let message: String

    public init(documentID: String, fileName: String, message: String) {
        self.documentID = documentID
        self.fileName = fileName
        self.message = message
    }
}
