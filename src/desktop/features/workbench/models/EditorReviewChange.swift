import Foundation

/// One document's validated before/after text proposed by a development tool
/// (`#79`). The `uri` identifies the destination file, `version` binds the
/// proposal to the revision that was reviewed, and `before`/`after` hold the
/// exact text for side-by-side review and per-document undo.
struct EditorReviewChange: Sendable, Equatable {
    let uri: String
    let version: Int64
    let before: String
    let after: String

    init(uri: String, version: Int64, before: String, after: String) {
        self.uri = uri
        self.version = version
        self.before = before
        self.after = after
    }
}

/// Typed failures from applying a review proposal to the workbench buffers.
/// Every validation runs before the first edit, so any thrown error leaves all
/// documents, tabs, and editors untouched.
enum EditorReviewError: Error, Equatable, LocalizedError, Sendable {
    case duplicateDocument(uri: String)
    case invalidURI(uri: String)
    case notEditable(uri: String)
    case staleVersion(uri: String, proposed: Int64, current: Int64)
    case contentChanged(uri: String)
    case documentUnavailable(uri: String)
    case editorBusy(uri: String)
    case editRejected(uri: String)

    var errorDescription: String? {
        switch self {
        case let .duplicateDocument(uri):
            return "The proposal contains more than one change for \(uri)."
        case let .invalidURI(uri):
            return "The proposal targets an invalid document URI: \(uri)."
        case let .notEditable(uri):
            return "\(uri) cannot be edited."
        case let .staleVersion(uri, proposed, current):
            return "\(uri) changed since the proposal was created (version \(proposed); current version \(current))."
        case let .contentChanged(uri):
            return "\(uri) changed since the proposal was created."
        case let .documentUnavailable(uri):
            return "\(uri) is no longer available on disk."
        case let .editorBusy(uri):
            return "\(uri) is still being composed and cannot be changed."
        case let .editRejected(uri):
            return "The editor rejected the proposed change for \(uri)."
        }
    }
}
