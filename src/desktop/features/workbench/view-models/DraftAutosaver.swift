import Foundation

/// Debounces recoverable draft snapshots for edited documents (`#24`).
///
/// One lightweight task per edited document waits for an edit pause, then
/// writes only the latest snapshot off the main actor through `DraftStore`.
/// Save and explicit discard hooks cancel matching pending work and remove the
/// matching durable draft; newer revisions are preserved.
@MainActor
public final class DraftAutosaver {
    public static let defaultDebounce: Duration = .milliseconds(300)

    public let store: DraftStore
    private let debounce: Duration

    private var pending: [String: RecoveryDraft] = [:]
    package private(set) var removal: Task<Void, Never>?
    private var tasks: [String: Task<Void, Never>] = [:]

    public init(store: DraftStore = .shared, debounce: Duration = DraftAutosaver.defaultDebounce) {
        self.store = store
        self.debounce = debounce
    }

    /// Records the latest text of an edited document. Clean text (for example
    /// after undoing back to the saved baseline) removes its draft instead.
    public func documentEdited(_ document: WorkbenchDocument) {
        guard let text = document.editableText else { return }
        let draft = RecoveryDraft(
            id: document.recoveryID,
            revision: document.recoveryRevision,
            fileURL: document.fileURL,
            fileName: document.fileName,
            text: text
        )
        if !document.isDirty {
            discard(draft)
            return
        }
        schedule(draft)
    }

    /// Queues `draft` to be written after the current edit pause.
    public func schedule(_ draft: RecoveryDraft) {
        guard draft.revision > 0 else { return }
        if let existing = pending[draft.id], draft.revision < existing.revision {
            return
        }
        pending[draft.id] = draft
        guard tasks[draft.id] == nil else { return }
        startTask(for: draft.id)
    }

    /// Records a completed save. Pending or stored snapshots at or below the
    /// saved revision are cleared; newer edits remain queued and durable.
    public func documentSaved(_ snapshot: WorkbenchDocument, live: WorkbenchDocument?) async {
        guard let text = snapshot.editableText else { return }
        let revision = snapshot.recoveryRevision
        guard revision > 0 else { return }
        let id = snapshot.recoveryID
        if let queued = pending[id], queued.revision > revision {
            if let live, live.recoveryID == id {
                pending[id] = RecoveryDraft(
                    id: id,
                    revision: queued.revision,
                    fileURL: live.fileURL,
                    fileName: live.fileName,
                    text: queued.text
                )
            }
        } else {
            cancelPending(id: id, upTo: revision)
        }
        let draft = RecoveryDraft(
            id: id,
            revision: revision,
            fileURL: snapshot.fileURL,
            fileName: snapshot.fileName,
            text: text
        )
        try? await store.discard(draft)
    }

    /// Explicitly discards the document's unsaved edits across its current
    /// editing lifetime.
    public func documentDiscarded(_ document: WorkbenchDocument) {
        guard let text = document.editableText, document.recoveryRevision > 0 else { return }
        let draft = RecoveryDraft(
            id: document.recoveryID,
            revision: document.recoveryRevision,
            fileURL: document.fileURL,
            fileName: document.fileName,
            text: text
        )
        discard(draft)
    }

    /// Awaits removal for an explicit discard (used by conflict reload paths).
    public func documentDiscardedAndWait(_ document: WorkbenchDocument) async {
        guard let text = document.editableText else { return }
        let revision = document.recoveryRevision
        guard revision > 0 else { return }
        let id = document.recoveryID
        cancelPending(id: id, upTo: revision)
        let draft = RecoveryDraft(
            id: id,
            revision: revision,
            fileURL: document.fileURL,
            fileName: document.fileName,
            text: text
        )
        try? await store.discard(draft)
    }

    /// Immediately writes any queued snapshots, skipping the remaining
    /// debounce pause. Used by deterministic tests and orderly shutdown.
    public func flushPending() async {
        let ids = Array(pending.keys)
        for id in ids {
            tasks.removeValue(forKey: id)?.cancel()
            await flush(id)
        }
    }

    private func discard(_ draft: RecoveryDraft) {
        cancelPending(id: draft.id, upTo: draft.revision)
        removal = Task { [store, removal] in
            await removal?.value
            try? await store.discard(draft)
        }
    }

    private func cancelPending(id: String, upTo revision: Int) {
        guard let queued = pending[id], queued.revision <= revision else { return }
        pending.removeValue(forKey: id)
        tasks.removeValue(forKey: id)?.cancel()
    }

    private func startTask(for id: String) {
        tasks[id] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let observed = self.pending[id]?.revision
                try? await Task.sleep(for: self.debounce)
                if Task.isCancelled { return }
                guard self.pending[id] != nil else { return }
                if self.pending[id]?.revision == observed { break }
            }
            guard !Task.isCancelled else { return }
            await self?.flush(id)
        }
    }

    private func flush(_ id: String) async {
        tasks.removeValue(forKey: id)
        guard let draft = pending.removeValue(forKey: id) else { return }
        do {
            try await store.save(draft)
        } catch {
            // Snapshot retention is best-effort and must not interrupt editing.
        }
    }
}
