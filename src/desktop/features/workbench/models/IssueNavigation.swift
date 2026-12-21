import Foundation

/// Readable notice shown when an activated diagnostic points at a file that
/// is no longer available (`VsDFR` / `eZ3CA`).
public struct IssueNavigationNotice: Equatable, Sendable {
    public let issueId: String
    public let fileName: String
    public let title: String
    public let message: String

    public init(issueId: String, fileName: String) {
        self.issueId = issueId
        self.fileName = fileName
        self.title = "File unavailable"
        let displayName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if displayName.isEmpty {
            self.message = "File was moved or deleted."
        } else {
            self.message = "\(displayName) was moved or deleted."
        }
    }
}
