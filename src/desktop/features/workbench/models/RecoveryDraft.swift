import Foundation

/// A recoverable snapshot of unsaved document text (`#24`).
///
/// `id` is the editing lifetime's `WorkbenchDocument.recoveryID`, not the tab's
/// stable document identifier, so separate editing lifetimes (for example a
/// recovered copy) never overwrite each other's snapshots. `revision` is
/// strictly increased for every accepted text change in that lifetime and lets
/// `DraftStore` ignore delayed writes and stale discards.
public struct RecoveryDraft: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let revision: Int
    public let fileURL: URL?
    public let fileName: String
    public let text: String
    public let editedAt: Date?

    public init(
        id: String,
        revision: Int,
        fileURL: URL?,
        fileName: String,
        text: String
    ) {
        self.id = id
        self.revision = revision
        self.fileURL = fileURL
        self.fileName = fileName
        self.text = text
        self.editedAt = Date()
    }
}
