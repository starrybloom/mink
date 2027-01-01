import AppKit
import Foundation
import MinkFeatures
@testable import MinkShell
import Testing

@MainActor
@Suite("Review recovered drafts before restoring (#25)")
struct RecoveryReviewTests {
    private func makeDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkRecoveryReviewTests-\(UUID().uuidString)", isDirectory: true)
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

    @Test("A changed original shows both versions and restore opens a dirty tab without touching disk")
    func changedOriginalShowsBothVersionsAndRestoresDirtyTab() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Order.cs")
        try Data("disk version\n".utf8).write(to: file)
        let store = DraftStore(directory: root.appendingPathComponent("drafts"))
        let draft = RecoveryDraft(
            id: "changed-draft",
            revision: 4,
            fileURL: file,
            fileName: "Order.cs",
            text: "recovered version\n"
        )
        try await store.save(draft)

        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        await shell.launchAsync(request: .empty)

        let item = try #require(shell.activeRecoveryReviewItem)
        #expect(item.id == "changed-draft")
        #expect(item.recoveredText == "recovered version\n")
        #expect(item.currentDiskText == "disk version\n")
        #expect(item.showsBothVersions)
        #expect(item.originalURL == file.resolvingSymlinksInPath())
        #expect(item.originalLocationText.contains("Order.cs"))

        let restoredID = try #require(shell.restoreActiveRecoveryDraft())
        let model = shell.workbenchViewModel
        let document = try #require(model.documents[restoredID])
        #expect(document.editableText == "recovered version\n")
        #expect(document.isDirty)
        #expect(document.recoveryID == "changed-draft")
        #expect(document.fileURL == file.resolvingSymlinksInPath())
        #expect(document.baseline?.text == "disk version\n")
        #expect(model.activeDocumentId == restoredID)
        #expect(shell.surface == .workbench)
        #expect(try Data(contentsOf: file) == Data("disk version\n".utf8))
        #expect(shell.activeRecoveryReviewItem == nil)

        // Restoring keeps the draft live and continues its revision history.
        #expect(try await store.drafts().contains { $0.id == "changed-draft" })
        model.editDocument(restoredID, text: "recovered version\nmore edits\n")
        let continued = await waitUntil {
            (try? await store.drafts().first { $0.id == "changed-draft" })?.text
                == "recovered version\nmore edits\n"
        }
        #expect(continued)
        let latest = try #require(try await store.drafts().first { $0.id == "changed-draft" })
        #expect(latest.revision > draft.revision)
        #expect(latest.id == "changed-draft")
    }

    @Test("A missing original restores as an untitled dirty tab without creating the file")
    func missingOriginalRestoresAsUntitled() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("Deleted.cs")
        let store = DraftStore(directory: root.appendingPathComponent("drafts"))
        let draft = RecoveryDraft(
            id: "missing-draft",
            revision: 2,
            fileURL: missing,
            fileName: "Deleted.cs",
            text: "only copy\n"
        )
        try await store.save(draft)

        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        await shell.launchAsync(request: .empty)

        let item = try #require(shell.activeRecoveryReviewItem)
        #expect(item.currentDiskText == nil)
        #expect(!item.showsBothVersions)
        #expect(item.isOriginalMissing)
        #expect(item.restoresAsUntitled)
        #expect(item.originalLocationText.contains("Deleted.cs"))

        let restoredID = try #require(shell.restoreActiveRecoveryDraft())
        let document = try #require(shell.workbenchViewModel.documents[restoredID])
        #expect(document.fileURL == nil)
        #expect(document.fileName == "Deleted.cs")
        #expect(document.editableText == "only copy\n")
        #expect(document.isDirty)
        #expect(document.recoveryID == "missing-draft")
        #expect(!FileManager.default.fileExists(atPath: missing.path))
        #expect(shell.workbenchViewModel.activeDocumentId == restoredID)
        #expect(shell.surface == .workbench)
    }

    @Test("Dismissal keeps the draft for later while explicit discard removes only that draft")
    func dismissalKeepsDraftAndExplicitDiscardRemovesIt() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(directory: root.appendingPathComponent("drafts"))
        let first = RecoveryDraft(
            id: "first-draft",
            revision: 1,
            fileURL: nil,
            fileName: "Untitled.cs",
            text: "scratch one"
        )
        let sharedOriginal = root.appendingPathComponent("Shared.txt")
        try Data("disk".utf8).write(to: sharedOriginal)
        let second = RecoveryDraft(
            id: "second-draft",
            revision: 3,
            fileURL: sharedOriginal,
            fileName: "Shared.txt",
            text: "scratch two"
        )
        try await store.save(first)
        try await store.save(second)

        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        await shell.launchAsync(request: .empty)
        #expect(shell.recoveryReviewItems.count == 2)

        let dismissedItem = try #require(shell.activeRecoveryReviewItem)
        #expect(dismissedItem.id == "first-draft")
        #expect(dismissedItem.currentDiskText == nil)
        #expect(dismissedItem.restoresAsUntitled)
        shell.dismissActiveRecoveryDraft()
        #expect(shell.recoveryReviewItems.map(\.id) == ["second-draft"])
        // The dismissed draft is still retained for a later review.
        #expect(try await store.drafts().contains { $0.id == "first-draft" })

        let discardedItem = try #require(shell.activeRecoveryReviewItem)
        #expect(discardedItem.id == "second-draft")
        #expect(discardedItem.currentDiskText == "disk")
        shell.discardActiveRecoveryDraft()
        #expect(shell.recoveryReviewItems.isEmpty)
        let removed = try await waitUntil {
            try await store.drafts().allSatisfy { $0.id != "second-draft" }
        }
        #expect(removed)
        #expect(try await store.drafts().map(\.id) == ["first-draft"])
    }

    @Test("A live launch starts draft review asynchronously and Escape dismisses without deleting")
    func liveLaunchStartsReviewAndEscapeDefersDraft() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(directory: root.appendingPathComponent("drafts"))
        try await store.save(RecoveryDraft(
            id: "launch-draft",
            revision: 1,
            fileURL: nil,
            fileName: "Untitled.cs",
            text: "pending scratch"
        ))

        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        shell.launch(request: .empty)
        let presented = await waitUntil { shell.activeRecoveryReviewItem?.id == "launch-draft" }
        #expect(presented)
        #expect(shell.handleEscape())
        #expect(shell.activeRecoveryReviewItem == nil)
        #expect(try await store.drafts().map(\.id) == ["launch-draft"])
    }

    @Test("Recovery review surface exposes both versions, location and actions for Light and Dark")
    func recoveryReviewSurfaceAccessibility() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Order.cs")
        try Data("disk version\n".utf8).write(to: file)
        let item = RecoveryReviewItem(
            draft: RecoveryDraft(
                id: "visual-draft",
                revision: 7,
                fileURL: file,
                fileName: "Order.cs",
                text: "recovered version\n"
            ),
            diskState: .read(at: file)
        )
        var invoked: [String] = []
        let view = RecoveryReviewDialogView(
            item: item,
            onRestore: { invoked.append("restore") },
            onDismiss: { invoked.append("dismiss") },
            onDiscard: { invoked.append("discard") }
        )
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = AccessibilityAuditHelper.audit(
                view,
                size: CGSize(width: 700, height: 560),
                appearance: appearance
            )
            let identifiers = Set(elements.compactMap(\.identifier))
            #expect(identifiers.contains("recoveryReview.title"))
            #expect(identifiers.contains("recoveryReview.location"))
            #expect(identifiers.contains("recoveryReview.recoveredText"))
            #expect(identifiers.contains("recoveryReview.diskText"))
            #expect(identifiers.contains("recoveryReview.discard"))
            #expect(identifiers.contains("recoveryReview.notNow"))
            #expect(identifiers.contains("recoveryReview.restore"))
            let values = elements.compactMap(\.value)
            #expect(values.contains("recovered version\n"))
            #expect(values.contains("disk version\n"))
            let labels = elements.compactMap(\.label) + elements.compactMap(\.title)
            #expect(labels.contains("Recovered edits"))
            #expect(labels.contains { $0.contains("Current file on disk") })
            #expect(labels.contains("Restore"))
        }
        _ = invoked
    }

    @Test("Restoring leaves disk untouched and an explicit save writes the recovered edits and clears the draft")
    func explicitSaveAfterRestoreWritesDiskAndClearsDraft() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Order.cs")
        try Data("disk version\n".utf8).write(to: file)
        let store = DraftStore(directory: root.appendingPathComponent("drafts"))
        let originalDraft = RecoveryDraft(
            id: "save-draft",
            revision: 3,
            fileURL: file,
            fileName: "Order.cs",
            text: "recovered version\n"
        )
        try await store.save(originalDraft)

        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        await shell.launchAsync(request: .empty)
        let restoredID = try #require(shell.restoreActiveRecoveryDraft())
        #expect(try Data(contentsOf: file) == Data("disk version\n".utf8))

        let model = shell.workbenchViewModel
        model.editDocument(restoredID, text: "recovered version\nsaved edit\n")
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(shell.saveFailure == nil)
        #expect(try Data(contentsOf: file) == Data("recovered version\nsaved edit\n".utf8))
        #expect(model.documents[restoredID]?.isDirty == false)
        #expect(model.documents[restoredID]?.recoveryID == "save-draft")
        #expect(model.documents[restoredID]?.recoveryRevision ?? 0 > originalDraft.revision)
        let cleared = try await waitUntil {
            try await store.drafts().contains { $0.id == "save-draft" } == false
        }
        #expect(cleared)
    }

    @Test("Restoring an already open identical draft reuses the tab and keeps its edits")
    func restoringReusesExistingRecoveryTab() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Note.txt")
        try Data("disk\n".utf8).write(to: file)
        let store = DraftStore(directory: root.appendingPathComponent("drafts"))
        try await store.save(RecoveryDraft(
            id: "reuse-draft",
            revision: 1,
            fileURL: file,
            fileName: "Note.txt",
            text: "recovered\n"
        ))

        let shell = DesktopShellState(openingMode: .asynchronous, draftStore: store)
        await shell.launchAsync(request: .empty)
        let firstID = try #require(shell.restoreActiveRecoveryDraft())
        shell.workbenchViewModel.editDocument(firstID, text: "newer local edit\n")

        try await store.save(RecoveryDraft(
            id: "reuse-draft",
            revision: 2,
            fileURL: file,
            fileName: "Note.txt",
            text: "recovered again\n"
        ))
        await shell.loadRecoveryDrafts()
        let secondID = try #require(shell.restoreActiveRecoveryDraft())
        #expect(secondID == firstID)
        #expect(shell.workbenchViewModel.openDocuments.filter { $0.recoveryID == "reuse-draft" }.count == 1)
        #expect(shell.workbenchViewModel.documents[firstID]?.editableText == "newer local edit\n")
    }

    @Test("Two interrupted edits to one file preserve both versions")
    func separateEditingLifetimes() async throws {
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Note.txt")
        try Data("disk".utf8).write(to: file)
        let store = DraftStore(directory: root)
        for id in ["first", "second"] {
            try await store.save(RecoveryDraft(id: id, revision: 1, fileURL: file,
                                               fileName: "Note.txt", text: id))
        }
        let shell = DesktopShellState(draftStore: store)
        await shell.loadRecoveryDrafts()
        let first = try #require(shell.restoreActiveRecoveryDraft())
        let second = try #require(shell.restoreActiveRecoveryDraft())
        #expect(first != second)
        #expect(shell.workbenchViewModel.documents[first]?.editableText == "first")
        #expect(shell.workbenchViewModel.documents[second]?.fileURL == nil)
        #expect(shell.workbenchViewModel.documents[second]?.editableText == "second")
    }
}
