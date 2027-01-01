import Foundation
import MinkFeatures
@testable import MinkShell
import Testing

@MainActor
@Suite("Recoverable drafts of unsaved edits (#24)")
struct RecoveryDraftTests {
    private func makeDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkRecoveryDraftTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        _ condition: () async throws -> Bool
    ) async rethrows -> Bool {
        let deadline = ContinuousClock.now + max(timeout, loadedRunTimeout)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return try await condition()
    }

    @Test("Draft storage keeps the newest revision, persists atomically and discards only matching work")
    func draftStoreOrderingAndDiscard() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(directory: root)
        let first = RecoveryDraft(
            id: "draft-a",
            revision: 1,
            fileURL: root.appendingPathComponent("Original.cs"),
            fileName: "Original.cs",
            text: "first"
        )
        let second = RecoveryDraft(
            id: "draft-a",
            revision: 2,
            fileURL: first.fileURL,
            fileName: "Original.cs",
            text: "second"
        )

        try await store.save(first)
        try await store.save(second)
        #expect(try await store.drafts() == [second])

        // A delayed older snapshot never replaces a newer one.
        try await store.save(first)
        #expect(try await store.drafts() == [second])

        // An old discard never clears a newer draft.
        try await store.discard(first)
        #expect(try await store.drafts() == [second])

        // A fresh store over the same directory reads the durable draft.
        let reopened = DraftStore(directory: root)
        #expect(try await reopened.drafts() == [second])

        // Discarding the matching revision removes it, and a late snapshot
        // cannot revive discarded work.
        try await reopened.discard(second)
        #expect(try await reopened.drafts().isEmpty)
        try await reopened.save(second)
        try await reopened.save(first)
        #expect(try await reopened.drafts().isEmpty)

        // A genuinely new revision is accepted after a discard tombstone.
        let third = RecoveryDraft(
            id: "draft-a",
            revision: 3,
            fileURL: first.fileURL,
            fileName: "Original.cs",
            text: "third"
        )
        try await reopened.save(third)
        #expect(try await reopened.drafts() == [third])
    }

    @Test("A delayed older snapshot queued after a newer one is ignored")
    func autosaverIgnoresDelayedOlderSnapshot() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(directory: root)
        let autosaver = DraftAutosaver(store: store, debounce: .seconds(10))
        let newer = RecoveryDraft(
            id: "delayed",
            revision: 2,
            fileURL: nil,
            fileName: "Untitled.cs",
            text: "newer"
        )
        let older = RecoveryDraft(
            id: "delayed",
            revision: 1,
            fileURL: nil,
            fileName: "Untitled.cs",
            text: "older"
        )
        autosaver.schedule(newer)
        autosaver.schedule(older)
        await autosaver.flushPending()
        #expect(try await store.drafts() == [newer])
    }

    @Test("Draft files and their directory are private")
    func draftStorePermissions() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(directory: root)
        let draft = RecoveryDraft(
            id: "private",
            revision: 1,
            fileURL: nil,
            fileName: "Untitled.cs",
            text: "secret"
        )
        try await store.save(draft)

        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        var checkedFile = false
        while let url = enumerator?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            if values.isDirectory == true {
                #expect(permissions & 0o077 == 0)
            } else if values.isRegularFile == true {
                checkedFile = true
                #expect(permissions & 0o077 == 0)
            }
        }
        #expect(checkedFile)
    }

    @Test("Paused edits survive relaunch into a fresh draft store without touching the original file")
    func pausedEditSurvivesRelaunch() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let draftsDirectory = root.appendingPathComponent("drafts", isDirectory: true)
        let file = root.appendingPathComponent("Original.txt")
        let original = "original"
        try Data(original.utf8).write(to: file)

        let store = DraftStore(directory: draftsDirectory)
        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        #expect(await shell.openStandaloneDocumentAsync(at: file))
        let model = shell.workbenchViewModel
        let id = try #require(model.activeDocumentId)
        let recoveryID = try #require(model.documents[id]?.recoveryID)
        model.editDocument(id, text: "unsaved edit")

        let saved = await waitUntil {
            (try? await store.drafts())?.contains { $0.id == recoveryID } == true
        }
        #expect(saved)
        let draft = try #require(try await store.drafts().first { $0.id == recoveryID })
        #expect(draft.revision > 0)
        #expect(draft.fileURL == file.resolvingSymlinksInPath())
        #expect(draft.fileName == "Original.txt")
        #expect(draft.text == "unsaved edit")
        // The original file is never modified by draft retention.
        #expect(try Data(contentsOf: file) == Data(original.utf8))

        // A brand new store instance simulates the next process after a
        // forced termination.
        let relaunched = DraftStore(directory: draftsDirectory)
        let recovered = try #require(try await relaunched.drafts().first { $0.id == recoveryID })
        #expect(recovered.text == "unsaved edit")
        #expect(recovered.fileURL == file.resolvingSymlinksInPath())
        #expect(recovered.fileName == "Original.txt")
    }

    @Test("Untitled edits retain a draft with no file URL and recoverable text")
    func untitledEditRetainsDraft() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(directory: root)
        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        shell.newFile()
        let model = shell.workbenchViewModel
        let id = try #require(model.activeDocumentId)
        let recoveryID = try #require(model.documents[id]?.recoveryID)
        model.editDocument(id, text: "scratch work")

        await model.draftAutosaver?.flushPending()
        let draft = try #require(try await store.drafts().first { $0.id == recoveryID })
        #expect(draft.fileURL == nil)
        #expect(draft.fileName == "Untitled.cs")
        #expect(draft.text == "scratch work")
    }

    @Test("Completed save removes the matching draft and explicit discard removes discarded edits only")
    func saveAndDiscardHooks() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(directory: root)
        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        let model = shell.workbenchViewModel

        // Save path: draft appears, then the completed save clears it.
        shell.newFile()
        let savedID = try #require(model.activeDocumentId)
        let savedRecoveryID = try #require(model.documents[savedID]?.recoveryID)
        model.editDocument(savedID, text: "to save")
        await model.draftAutosaver?.flushPending()
        #expect(try await store.drafts().contains { $0.id == savedRecoveryID })
        let destination = root.appendingPathComponent("Saved.txt")
        shell.chooseDestination = { _, _ in destination }
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(try Data(contentsOf: destination) == Data("to save".utf8))
        #expect(try await store.drafts().contains { $0.id == savedRecoveryID } == false)

        // Explicit discard through closing without saving removes the draft.
        shell.newFile()
        let discardedID = try #require(model.activeDocumentId)
        let discardedRecoveryID = try #require(model.documents[discardedID]?.recoveryID)
        model.editDocument(discardedID, text: "discard me")
        await model.draftAutosaver?.flushPending()
        #expect(try await store.drafts().contains { $0.id == discardedRecoveryID })
        model.requestCloseTab(discardedID)
        shell.discardDirtyTabAndClose()
        #expect(await waitUntil {
            (try? await store.drafts())?.contains { $0.id == discardedRecoveryID } == false
        })

        // An explicit discard of one recovery lifetime never clears another
        // document's newer draft.
        shell.newFile()
        let keepID = try #require(model.activeDocumentId)
        let keepRecoveryID = try #require(model.documents[keepID]?.recoveryID)
        model.editDocument(keepID, text: "keep me")
        await model.draftAutosaver?.flushPending()
        #expect(try await store.drafts().contains { $0.id == keepRecoveryID })
        let keepDraft = try #require(try await store.drafts().first { $0.id == keepRecoveryID })
        try await store.save(RecoveryDraft(
            id: keepRecoveryID,
            revision: keepDraft.revision + 5,
            fileURL: nil,
            fileName: keepDraft.fileName,
            text: "newer edits"
        ))
        // Explicit discard for the earlier revision only leaves the newer
        // draft intact.
        model.requestCloseTab(keepID)
        shell.discardDirtyTabAndClose()
        #expect(try await store.drafts().first { $0.id == keepRecoveryID }?.text == "newer edits")
    }

    @Test("New documents and recovered copies start independent editing lifetimes")
    func independentRecoveryIdentities() throws {
        let state = DesktopShellState()
        state.newFile()
        let model = state.workbenchViewModel
        let first = try #require(model.activeDocumentId)
        state.newFile()
        let second = try #require(model.activeDocumentId)
        #expect(model.documents[first]?.recoveryID != model.documents[second]?.recoveryID)

        let before = try #require(model.documents[first]?.recoveryID)
        model.presentRecoverEdits(documentId: first)
        let copy = try #require(model.reviewRecoveredCopy())
        #expect(model.documents[copy]?.recoveryID != before)
    }
}
