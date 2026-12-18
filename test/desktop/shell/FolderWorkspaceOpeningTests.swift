import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import SwiftUI
import Testing

final class LockedFileAccessStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var current: FileAccessStatus

    init(_ status: FileAccessStatus) {
        current = status
    }

    var status: FileAccessStatus {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}

@Suite("Folder workspace opening (#2)")
@MainActor
struct FolderWorkspaceOpeningTests {
    private let largeVisibleFrame = CGRect(x: 0, y: 0, width: 2200, height: 1400)

    private func makeParent() throws -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkFolderOpen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return parent
    }

    private func makeFolder(named name: String, in parent: URL) throws -> URL {
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("Choosing a readable folder opens that exact folder as one workspace and reports its full location (#2)")
    func readableFolderOpensAsSingleWorkspaceWithFullLocation() async throws {
        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }

        let notes = try makeFolder(named: "Notes", in: parent)
        let outside = try makeFolder(named: "Outside", in: parent)
        try "# Field notes\n".write(
            to: notes.appendingPathComponent("README.md"),
            atomically: true,
            encoding: .utf8
        )
        let nested = notes.appendingPathComponent("Drafts", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "draft\n".write(
            to: nested.appendingPathComponent("Plan.md"),
            atomically: true,
            encoding: .utf8
        )
        try "outside\n".write(
            to: outside.appendingPathComponent("Other.md"),
            atomically: true,
            encoding: .utf8
        )

        let picker = MockWorkspacePickerService(result: notes)
        let state = DesktopShellState(
            pickerService: picker,
            visibleFrameProvider: { largeVisibleFrame },
            openingMode: .asynchronous,
            workspaceLoader: FileSystemWorkspaceLoader()
        )

        await state.openFolder()

        #expect(picker.requests.map(\.kind) == [WorkspacePickerKind.folder])
        #expect(state.surface == .workbench)
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.fileAccessFailure == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "Notes")
        #expect(state.activeWindowTitle == "Notes — Mink")
        #expect(state.workbenchViewModel.documents.isEmpty)
        // The picked directory is the workspace boundary; sibling folders never
        // leak into the navigation tree.
        let root = try #require(state.workbenchViewModel.solutionTree.first)
        #expect(root.name == "Notes")
        #expect(root.children.map(\.name).sorted() == ["Drafts", "README.md"])
        #expect(state.workbenchViewModel.fileTree.first?.children.map(\.name).sorted() == ["Drafts", "README.md"])

        // The loader carries the full chosen location alongside the short title.
        let payload = try FileSystemWorkspaceLoader.loadWorkspaceSync(
            at: notes,
            kind: .folder,
            failOnUnreadableRoot: true
        )
        #expect(payload.title == "Notes")
        #expect(payload.locationPath == notes.standardizedFileURL.path)
    }

    @Test("Cancelling the folder picker leaves the Home selection and Workbench window unchanged (#2)")
    func cancellingFolderPickerPreservesSelectionAndWindow() async throws {
        let picker = MockWorkspacePickerService(result: nil)
        let homeState = DesktopShellState(
            pickerService: picker,
            visibleFrameProvider: { largeVisibleFrame },
            openingMode: .asynchronous
        )
        let alpha = RecentWorkspace(
            name: "Alpha.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/Alpha.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        let beta = RecentWorkspace(
            name: "Beta.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/Beta.sln",
            kind: .solution,
            lastOpenedLabel: "Yesterday"
        )
        homeState.homeViewModel.recents = [alpha, beta]
        homeState.homeViewModel.selectedWorkspaceID = beta.id
        homeState.homeViewModel.searchQuery = "Beta"
        let recentsBefore = homeState.homeViewModel.recents
        let sizeBefore = homeState.desiredWindowSize

        await homeState.openFolder()

        #expect(picker.requests.map(\.kind) == [WorkspacePickerKind.folder])
        #expect(homeState.surface == .home)
        #expect(homeState.homeViewModel.selectedWorkspaceID == beta.id)
        #expect(homeState.homeViewModel.searchQuery == "Beta")
        #expect(homeState.homeViewModel.recents == recentsBefore)
        #expect(homeState.workspaceOpeningSession == nil)
        #expect(homeState.workspaceOpenFailure == nil)
        #expect(homeState.fileAccessFailure == nil)
        #expect(homeState.activeWindowTitle == "Mink")
        #expect(homeState.desiredWindowSize == sizeBefore)

        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let existing = try makeFolder(named: "Existing", in: parent)
        try "class Note {}\n".write(
            to: existing.appendingPathComponent("Note.cs"),
            atomically: true,
            encoding: .utf8
        )

        let workbenchPicker = MockWorkspacePickerService(result: nil)
        let workbenchState = DesktopShellState(
            pickerService: workbenchPicker,
            visibleFrameProvider: { largeVisibleFrame },
            openingMode: .asynchronous,
            workspaceLoader: FileSystemWorkspaceLoader()
        )
        #expect(await workbenchState.openWorkspaceAsync(at: existing.path, kind: .folder))
        workbenchState.workbenchViewModel.openDocument("file.Note.cs")
        await workbenchState.workbenchViewModel.pendingDocumentLoad?.value
        workbenchState.workbenchViewModel.markDocumentDirty(true, for: "file.Note.cs")
        let workbenchSizeBefore = workbenchState.desiredWindowSize
        let workbenchDocumentsBefore = workbenchState.workbenchViewModel.documents
        let activeBefore = workbenchState.workbenchViewModel.activeDocumentId

        await workbenchState.openFolder()

        #expect(workbenchPicker.requests.map(\.kind) == [WorkspacePickerKind.folder])
        #expect(workbenchState.surface == .workbench)
        #expect(workbenchState.workbenchViewModel.workspaceTitle == "Existing")
        #expect(workbenchState.activeWindowTitle == "Existing — Mink")
        #expect(workbenchState.workbenchViewModel.activeDocumentId == activeBefore)
        #expect(workbenchState.workbenchViewModel.documents == workbenchDocumentsBefore)
        #expect(workbenchState.workbenchViewModel.documents["file.Note.cs"]?.isDirty == true)
        #expect(workbenchState.workspaceOpeningSession == nil)
        #expect(workbenchState.workspaceOpenFailure == nil)
        #expect(workbenchState.fileAccessFailure == nil)
        #expect(workbenchState.desiredWindowSize == workbenchSizeBefore)
    }

    @Test("An inaccessible folder reports a retryable error without replacing the current workspace (#2)")
    func inaccessibleFolderIsRetryableAndPreservesWorkspace() async throws {
        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let existing = try makeFolder(named: "Existing", in: parent)
        let protected = try makeFolder(named: "Protected", in: parent)
        try "class Note {}\n".write(
            to: existing.appendingPathComponent("Note.cs"),
            atomically: true,
            encoding: .utf8
        )

        let access = LockedFileAccessStatus(.accessible)
        let existingPath = existing.standardizedFileURL.path
        let picker = MockWorkspacePickerService(result: protected)
        let state = DesktopShellState(
            pickerService: picker,
            visibleFrameProvider: { largeVisibleFrame },
            fileAccessChecker: { url in
                url.standardizedFileURL.path == existingPath ? .accessible : access.status
            },
            openingMode: .asynchronous,
            workspaceLoader: FileSystemWorkspaceLoader()
        )
        #expect(await state.openWorkspaceAsync(at: existing.path, kind: .folder))
        state.workbenchViewModel.openDocument("file.Note.cs")
        await state.workbenchViewModel.pendingDocumentLoad?.value
        state.workbenchViewModel.markDocumentDirty(true, for: "file.Note.cs")

        access.status = .permissionDenied
        await state.openFolder()

        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Existing")
        #expect(state.workbenchViewModel.activeDocumentId == "file.Note.cs")
        #expect(state.workbenchViewModel.documents["file.Note.cs"]?.isDirty == true)
        #expect(state.workspaceOpeningSession == nil)
        let failure = try #require(state.fileAccessFailure)
        #expect(failure.status == .permissionDenied)
        #expect(failure.kind == WorkspacePickerKind.folder)
        #expect(failure.url.standardizedFileURL.path == protected.standardizedFileURL.path)
        let workspaceFailure = try #require(state.workspaceOpenFailure)
        #expect(workspaceFailure.reason == .permissionDenied)
        #expect(workspaceFailure.targetName == "Protected")
        #expect(state.workbenchViewModel.workspaceTitle != "Protected")
        if case let .workspaceUnavailable(_, targetPath, _, _, _, _, locateTitle) = state.activeTransition {
            #expect(targetPath == protected.path)
            #expect(locateTitle == "Choose Accessible Location…")
        } else {
            Issue.record("Expected retryable workspace-unavailable transition")
        }

        // Retrying once access is restored opens the folder without replacing
        // anything until the retry succeeds.
        access.status = .accessible
        let retried = await state.retryFileAccessFailureAsync()
        #expect(!retried)
        #expect(state.pendingReviewDocumentId == "file.Note.cs")
        state.confirmReviewDontSave()
        for _ in 0..<500 where state.workspaceOpeningSession != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.fileAccessFailure == nil)
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Protected")
        #expect(state.activeWindowTitle == "Protected — Mink")
    }

    @Test("A failed folder pick from Home keeps the selection and retries after access returns (#2)")
    func inaccessibleFolderFromHomePreservesSelectionAndRetries() async throws {
        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let protected = try makeFolder(named: "Protected", in: parent)
        let access = LockedFileAccessStatus(.volumeOffline)
        let picker = MockWorkspacePickerService(result: protected)
        let state = DesktopShellState(
            pickerService: picker,
            visibleFrameProvider: { largeVisibleFrame },
            fileAccessChecker: { _ in access.status },
            openingMode: .asynchronous,
            workspaceLoader: FileSystemWorkspaceLoader()
        )
        let recent = RecentWorkspace(
            name: "Current.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/Current.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        state.homeViewModel.recents = [recent]
        state.homeViewModel.selectedWorkspaceID = recent.id

        await state.openFolder()

        #expect(state.surface == .home)
        #expect(state.homeViewModel.recents.contains { $0.id == recent.id })
        #expect(state.homeViewModel.selectedWorkspaceID == recent.id)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        let failure = try #require(state.fileAccessFailure)
        #expect(failure.status == .volumeOffline)
        #expect(failure.kind == WorkspacePickerKind.folder)

        access.status = .accessible
        let retried = await state.retryFileAccessFailureAsync()
        #expect(retried)
        #expect(state.fileAccessFailure == nil)
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Protected")
    }
}

extension DesktopAppKitTestSuite {
    @Suite("Folder workspace toolbar location (#2)")
    @MainActor
    struct FolderWorkspaceToolbarTests {
        @Test("Workbench toolbar shows the workspace name and full folder path (#2)")
        func toolbarShowsWorkspaceNameAndFullLocation() throws {
            let vm = WorkbenchViewModel()
            vm.workspaceTitle = "Notes"
            vm.workspaceLocationPath = "/Users/example/Documents/Client Work/Notes"
            vm.branchName = ""
            defer {
                AccessibilityAuditHelper.drainMainRunLoopStop()
            }

            let elements = AccessibilityAuditHelper.audit(
                WorkbenchToolbarView(viewModel: vm),
                size: CGSize(width: 1016, height: WorkbenchToolbarView.liveToolbarHeight)
            )
            let title = try #require(elements.first { $0.identifier == "workbench.toolbar.title" })
            let titleLabel = [title.label, title.title, title.value].compactMap { $0 }.joined(separator: " ")
            #expect(titleLabel.contains("Notes"))
            #expect(titleLabel.contains("/Users/example/Documents/Client Work/Notes"))

            let path = try #require(elements.first { $0.identifier == "workbench.toolbar.locationPath" })
            let pathLabel = [path.label, path.title, path.value].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            #expect(pathLabel == "/Users/example/Documents/Client Work/Notes")

            // Clearing workspace state releases the stored location too.
            vm.clearDocumentState()
            #expect(vm.workspaceLocationPath.isEmpty)
        }
    }
}
