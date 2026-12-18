import Foundation
import MinkFeatures

/// The state of a recovered draft's original location at review time (#25).
public enum RecoveryDiskState: Sendable, Equatable {
    /// The original file exists and was decoded for comparison.
    case available(DocumentFile)
    /// The original path no longer exists on disk.
    case missing
    /// The original path exists but could not be read as text.
    case unreadable
    /// The draft came from an untitled document with no original path.
    case untitled

    /// Reads the current disk contents. Callers invoke this away from the main
    /// actor so a large file never blocks the interface.
    public static func read(at url: URL) -> RecoveryDiskState {
        do {
            return .available(try DocumentFile.read(url))
        } catch DocumentFileError.missing {
            return .missing
        } catch DocumentFileError.ambiguousEncoding {
            if let file = try? DocumentFile.read(url, windows1252: true) {
                return .available(file)
            }
            return .unreadable
        } catch {
            return .unreadable
        }
    }

    public var file: DocumentFile? {
        if case let .available(file) = self { return file }
        return nil
    }

    public var text: String? {
        file?.text
    }
}

/// One recovered draft prepared for side-by-side review before restoring (#25).
public struct RecoveryReviewItem: Identifiable, Sendable, Equatable {
    public let draft: RecoveryDraft
    public let diskState: RecoveryDiskState

    public init(draft: RecoveryDraft, diskState: RecoveryDiskState) {
        self.draft = draft
        self.diskState = diskState
    }

    public var id: String { draft.id }
    public var revision: Int { draft.revision }
    public var recoveredText: String { draft.text }
    public var fileName: String {
        draft.fileName.isEmpty ? "Untitled" : draft.fileName
    }
    public var originalURL: URL? { draft.fileURL }

    /// Identifies where the interrupted draft originally came from.
    public var originalLocationText: String {
        draft.fileURL?.path ?? "Untitled document"
    }

    /// The latest saved version on disk, absent when the original is missing,
    /// unreadable, or never had a path.
    public var currentDiskText: String? { diskState.text }

    /// True when a saved original exists and both versions can be compared.
    public var showsBothVersions: Bool { diskState.file != nil }

    /// True when the draft belonged to a named file that is now gone.
    public var isOriginalMissing: Bool {
        draft.fileURL != nil && diskState == .missing
    }

    /// True when the original exists but could not be decoded as text.
    public var isOriginalUnreadable: Bool {
        draft.fileURL != nil && diskState == .unreadable
    }

    /// Restoring a missing, unreadable, or originally untitled draft opens an
    /// untitled dirty tab with no path bound on disk.
    public var restoresAsUntitled: Bool {
        draft.fileURL == nil || diskState == .missing || diskState == .unreadable
    }

    /// Whether the disk version differs from the recovered edits.
    public var diskDiffersFromRecovered: Bool {
        guard let diskText = currentDiskText else { return false }
        return diskText.utf8.elementsEqual(recoveredText.utf8) == false
    }

    public var restoreActionTitle: String {
        restoresAsUntitled ? "Restore as Untitled" : "Restore"
    }
}
