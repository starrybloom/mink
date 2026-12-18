import Foundation
import MinkFeatures

/// Review, restore, dismiss and explicit-discard flow for recovered drafts
/// found on relaunch (`#25`).
extension DesktopShellState {
    /// The draft currently shown in the review surface, if any.
    public var activeRecoveryReviewItem: RecoveryReviewItem? {
        recoveryReviewItems.first
    }

    public var isRecoveryReviewPresented: Bool {
        !recoveryReviewItems.isEmpty
    }

    private var recoveryDraftStore: DraftStore {
        workbenchViewModel.draftAutosaver?.store ?? .shared
    }

    /// Starts the one-time relaunch draft scan without blocking launch. The
    /// store and disk reads happen off the main actor; the returned task is
    /// observable by tests and the live launch path.
    @discardableResult
    func beginRecoveryReviewIfNeeded(after opening: Task<Bool, Never>? = nil) -> Task<Void, Never>? {
        if let existing = recoveryReviewLoadTask, didStartRecoveryReview {
            return existing
        }
        guard !didStartRecoveryReview else { return nil }
        didStartRecoveryReview = true
        let task = Task { @MainActor [weak self] in
            _ = await opening?.value
            await self?.workbenchViewModel.pendingDocumentLoad?.value
            guard let self else { return }
            await self.performRecoveryLoad()
        }
        recoveryReviewLoadTask = task
        return task
    }

    /// Refreshes the review queue from the draft store. Safe to call directly
    /// in tests or after new drafts are saved.
    public func loadRecoveryDrafts() async {
        await performRecoveryLoad()
    }

    private func performRecoveryLoad() async {
        let store = recoveryDraftStore
        do {
            let drafts = try await store.drafts()
            guard !Task.isCancelled else { return }
            // Disk comparisons run sequentially off the main actor and only
            // read files that still have an original location.
            let items = await Task.detached(priority: .utility) { () -> [RecoveryReviewItem] in
                drafts.map { draft in
                    let state: RecoveryDiskState
                    if let url = draft.fileURL {
                        state = RecoveryDiskState.read(at: url)
                    } else {
                        state = .untitled
                    }
                    return RecoveryReviewItem(draft: draft, diskState: state)
                }
            }.value
            guard !Task.isCancelled else { return }
            recoveryReviewItems = items
            recoveryReviewError = nil
        } catch {
            recoveryReviewError = error.localizedDescription
        }
    }

    /// Restores the draft currently being reviewed into a dirty tab. Disk is
    /// never written here; the final save decision remains with the user.
    @discardableResult
    public func restoreActiveRecoveryDraft() -> String? {
        guard let item = activeRecoveryReviewItem else { return nil }
        return restoreRecoveryDraft(item)
    }

    /// Restores a specific recovered draft, marking its transcript reviewed
    /// and reusing its recovery identity and revision.
    @discardableResult
    public func restoreRecoveryDraft(_ item: RecoveryReviewItem) -> String? {
        let draft = item.draft
        let hasDirtyTab = workbenchViewModel.openDocuments.contains { $0.fileURL == draft.fileURL && $0.isDirty }
        let resolvedURL = item.restoresAsUntitled || hasDirtyTab ? nil : draft.fileURL
        let baseline = resolvedURL == nil ? nil : item.diskState.file
        let name = item.fileName

        if surface == .home || workbenchViewModel.windowMode == .emptyWorkspace {
            resetWorkbenchState()
            workbenchViewModel.windowMode = .standalone
            workbenchViewModel.bottomPanelVisible = false
        }

        let metadataURL = resolvedURL ?? URL(fileURLWithPath: name)
        let iconKind = FileSystemWorkspaceLoader.fileIconKind(for: metadataURL)
        let language = FileSystemWorkspaceLoader.language(for: metadataURL)
        var breadcrumbs: [BreadcrumbSegment] = []
        if let resolvedURL {
            let workspaceTitle = resolvedURL.deletingLastPathComponent().lastPathComponent
            breadcrumbs = FileSystemWorkspaceLoader.makeBreadcrumbs(
                documentID: "recovery.\(draft.id)",
                workspaceTitle: workspaceTitle,
                folderPath: [],
                fileName: name,
                fileURL: resolvedURL
            )
        }

        let restoredID = workbenchViewModel.restoreRecoveredDraft(
            recoveryID: draft.id,
            fileName: name,
            text: draft.text,
            fileURL: resolvedURL,
            baseline: baseline,
            iconKind: iconKind,
            breadcrumbs: breadcrumbs,
            language: language,
            draftRevision: draft.revision
        )
        recoveryReviewItems.removeAll { $0.id == item.id }
        surface = .workbench
        return restoredID
    }

    /// Dismisses the current draft without deleting it. The draft stays in the
    /// store for a later review; the next queued draft is shown if present.
    public func dismissActiveRecoveryDraft() {
        guard !recoveryReviewItems.isEmpty else { return }
        recoveryReviewItems.removeFirst()
    }

    /// Dismisses the entire review surface while retaining every draft.
    public func dismissRecoveryReview() {
        recoveryReviewItems.removeAll()
    }

    /// Explicitly discards a specific draft. Only that draft's matching
    /// revision is removed from the store.
    @discardableResult
    public func discardRecoveryDraft(_ item: RecoveryReviewItem) async -> Bool {
        do {
            try await recoveryDraftStore.discard(item.draft)
        } catch {
            recoveryReviewError = error.localizedDescription
            return false
        }
        recoveryReviewItems.removeAll { $0.id == item.id }
        return true
    }

    /// Explicitly discards the draft currently under review. The queue
    /// advances immediately and durable removal completes off the main actor.
    public func discardActiveRecoveryDraft() {
        guard let item = activeRecoveryReviewItem else { return }
        recoveryReviewItems.removeFirst()
        let store = recoveryDraftStore
        recoveryReviewDiscardTask = Task { @MainActor [weak self, recoveryReviewDiscardTask] in
            await recoveryReviewDiscardTask?.value
            do {
                try await store.discard(item.draft)
            } catch {
                self?.recoveryReviewItems.insert(item, at: 0)
                self?.recoveryReviewError = error.localizedDescription
            }
        }
    }
}
