import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import Testing

@MainActor
final class AsyncTestPickerService: WorkspacePickerService {
    var result: URL?

    init(result: URL? = nil) {
        self.result = result
    }

    func pickLocation(
        for kind: WorkspacePickerKind,
        hostWindow: NSWindow?
    ) async -> URL? {
        result
    }
}

/// Deterministic async loader used to hold operations open, cancel them, or
/// deliver late/stale results for the live opening flow (#804–#810).
final class ControlledWorkspaceLoader: WorkspaceContentLoading, @unchecked Sendable {
    struct WorkspaceRequest: Sendable {
        let id: UUID
        let url: URL
        let kind: RecentWorkspace.Kind?
    }

    struct DocumentRequest: Sendable {
        let id: UUID
        let url: URL
    }

    private let lock = NSLock()
    private let honorsCancellation: Bool
    private var _workspaceRequests: [WorkspaceRequest] = []
    private var _documentRequests: [DocumentRequest] = []
    private var workspaceContinuations: [UUID: CheckedContinuation<WorkspaceLoadPayload, Error>] = [:]
    private var documentContinuations: [UUID: CheckedContinuation<WorkbenchDocument, Error>] = [:]
    private var cancelledWorkspaceIDs: Set<UUID> = []
    private var cancelledDocumentIDs: Set<UUID> = []

    init(honorsCancellation: Bool = true) {
        self.honorsCancellation = honorsCancellation
    }

    func workspaceRequests() -> [WorkspaceRequest] {
        lock.withLock { _workspaceRequests }
    }

    func documentRequests() -> [DocumentRequest] {
        lock.withLock { _documentRequests }
    }

    func loadWorkspace(
        at url: URL,
        kind: RecentWorkspace.Kind?,
        progress: @escaping WorkspaceOpeningProgressHandler
    ) async throws -> WorkspaceLoadPayload {
        await progress(.readingDirectory)
        let id = UUID()
        if honorsCancellation {
            return try await withTaskCancellationHandler {
                try await waitForWorkspace(id: id, url: url, kind: kind)
            } onCancel: {
                self.cancelWorkspace(id)
            }
        }
        return try await waitForWorkspace(id: id, url: url, kind: kind)
    }

    func loadStandaloneDocument(
        at url: URL,
        id: String,
        progress: @escaping WorkspaceOpeningProgressHandler
    ) async throws -> WorkbenchDocument {
        await progress(.loadingDocument)
        let requestID = UUID()
        if honorsCancellation {
            return try await withTaskCancellationHandler {
                try await waitForDocument(id: requestID, url: url)
            } onCancel: {
                self.cancelDocument(requestID)
            }
        }
        return try await waitForDocument(id: requestID, url: url)
    }

    private func waitForWorkspace(
        id: UUID,
        url: URL,
        kind: RecentWorkspace.Kind?
    ) async throws -> WorkspaceLoadPayload {
        try await withCheckedThrowingContinuation { continuation in
            let alreadyCancelled = lock.withLock { () -> Bool in
                if cancelledWorkspaceIDs.contains(id) {
                    return true
                }
                workspaceContinuations[id] = continuation
                _workspaceRequests.append(
                    WorkspaceRequest(id: id, url: url, kind: kind)
                )
                return false
            }
            if alreadyCancelled {
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    private func waitForDocument(
        id: UUID,
        url: URL
    ) async throws -> WorkbenchDocument {
        try await withCheckedThrowingContinuation { continuation in
            let alreadyCancelled = lock.withLock { () -> Bool in
                if cancelledDocumentIDs.contains(id) {
                    return true
                }
                documentContinuations[id] = continuation
                _documentRequests.append(DocumentRequest(id: id, url: url))
                return false
            }
            if alreadyCancelled {
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    private func cancelWorkspace(_ id: UUID) {
        let continuation = lock.withLock { () -> CheckedContinuation<WorkspaceLoadPayload, Error>? in
            cancelledWorkspaceIDs.insert(id)
            return workspaceContinuations.removeValue(forKey: id)
        }
        continuation?.resume(throwing: CancellationError())
    }

    private func cancelDocument(_ id: UUID) {
        let continuation = lock.withLock { () -> CheckedContinuation<WorkbenchDocument, Error>? in
            cancelledDocumentIDs.insert(id)
            return documentContinuations.removeValue(forKey: id)
        }
        continuation?.resume(throwing: CancellationError())
    }

    @discardableResult
    func completeWorkspace(id: UUID, with payload: WorkspaceLoadPayload) -> Bool {
        let continuation = lock.withLock { () -> CheckedContinuation<WorkspaceLoadPayload, Error>? in
            cancelledWorkspaceIDs.remove(id)
            return workspaceContinuations.removeValue(forKey: id)
        }
        guard let continuation else { return false }
        continuation.resume(returning: payload)
        return true
    }

    @discardableResult
    func failWorkspace(id: UUID, with error: WorkspaceOpeningError) -> Bool {
        let continuation = lock.withLock { () -> CheckedContinuation<WorkspaceLoadPayload, Error>? in
            cancelledWorkspaceIDs.remove(id)
            return workspaceContinuations.removeValue(forKey: id)
        }
        guard let continuation else { return false }
        continuation.resume(throwing: error)
        return true
    }

    @discardableResult
    func completeDocument(id: UUID, with document: WorkbenchDocument) -> Bool {
        let continuation = lock.withLock { () -> CheckedContinuation<WorkbenchDocument, Error>? in
            cancelledDocumentIDs.remove(id)
            return documentContinuations.removeValue(forKey: id)
        }
        guard let continuation else { return false }
        continuation.resume(returning: document)
        return true
    }
}

@Suite("Async workspace opening")
@MainActor
struct AsyncWorkspaceOpeningTests {
    private let largeVisibleFrame = CGRect(x: 0, y: 0, width: 2200, height: 1400)

    private func makeState(
        loader: ControlledWorkspaceLoader = ControlledWorkspaceLoader(),
        picker: AsyncTestPickerService = AsyncTestPickerService(),
        access: FileAccessStatus = .accessible,
        visibleFrame: CGRect? = nil,
        tools: FakeWorkspaceToolsProvider? = nil
    ) -> DesktopShellState {
        let frame = visibleFrame ?? largeVisibleFrame
        return DesktopShellState(
            pickerService: picker,
            visibleFrameProvider: { frame },
            fileAccessChecker: { _ in access },
            openingMode: .asynchronous,
            workspaceLoader: loader,
            workspaceToolsProvider: tools
        )
    }

    private func payload(title: String) -> WorkspaceLoadPayload {
        let root = WorkspaceTreeNode(
            id: "workspace.root",
            name: title,
            iconKind: .folderOpen,
            tint: .project,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: []
        )
        return WorkspaceLoadPayload(
            title: title,
            branchName: "main",
            solutionTree: [root],
            fileTree: [root]
        )
    }

    private func seedWorkbench(
        _ state: DesktopShellState,
        title: String = "Harbor"
    ) {
        let doc = WorkbenchDocument(id: "Order.cs", fileName: "Order.cs")
        let root = WorkspaceTreeNode(
            id: "workspace.root",
            name: title,
            iconKind: .solution,
            tint: .solution,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: []
        )
        state.surface = .workbench
        state.workbenchViewModel.workspaceTitle = title
        state.workbenchViewModel.branchName = "main"
        state.workbenchViewModel.configureWorkspace(
            solutionTree: [root],
            fileTree: [root],
            documents: ["Order.cs": doc]
        )
        state.workbenchViewModel.openDocument("Order.cs")
    }

    private func waitUntil(
        timeoutIterations: Int = 2000,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if condition() { return true }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return condition()
    }

    private func waitForWorkspaceRequest(
        _ loader: ControlledWorkspaceLoader,
        count: Int
    ) async -> ControlledWorkspaceLoader.WorkspaceRequest? {
        let ready = await waitUntil {
            loader.workspaceRequests().count >= count
        }
        guard ready else { return nil }
        let requests = loader.workspaceRequests()
        return requests.indices.contains(count - 1) ? requests[count - 1] : nil
    }

    private func waitForDocumentRequest(
        _ loader: ControlledWorkspaceLoader,
        count: Int = 1
    ) async -> ControlledWorkspaceLoader.DocumentRequest? {
        let ready = await waitUntil {
            loader.documentRequests().count >= count
        }
        guard ready else { return nil }
        let requests = loader.documentRequests()
        return requests.indices.contains(count - 1) ? requests[count - 1] : nil
    }

    // MARK: - #804 launch routing and deduplication

    @Test("Initial workspace/file launch resolves the first surface without drawing Home and deduplicates (#804)")
    func launchPreflightNoHomeAndDeduplication() async throws {
        let loader = ControlledWorkspaceLoader()
        let state = makeState(loader: loader)
        let request = LaunchRequest.workspace(path: "/tmp/MinkAsync/Fake.sln")

        state.launch(request: request)
        #expect(state.surface == .workbench)
        #expect(state.homeViewModel.recents.isEmpty)
        let session = try #require(state.workspaceOpeningSession)
        let operationId = session.operationId
        #expect(session.targetName == "Fake.sln")
        #expect(session.totalProjects == nil)
        #expect(session.stage == .checkingAccess)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(
            state.activeTransition == .openingWorkspace(
                operationId: operationId,
                targetName: "Fake.sln",
                completedProjects: 0,
                totalProjects: 0,
                statusText: "Checking access"
            )
        )

        // A duplicated initial delivery is one pending open.
        state.launch(request: request)
        #expect(state.workspaceOpeningSession?.operationId == operationId)
        let workspaceRequest = try #require(
            await waitForWorkspaceRequest(loader, count: 1)
        )
        #expect(state.workspaceOpeningSession?.stage == .readingDirectory)
        #expect(state.workspaceOpeningSession?.isIndeterminate == true)
        #expect(state.workspaceOpeningSession?.completionFraction == nil)
        await Task.yield()
        try await Task.sleep(nanoseconds: 5_000_000)
        #expect(loader.workspaceRequests().count == 1)

        #expect(
            loader.completeWorkspace(
                id: workspaceRequest.id,
                with: payload(title: "Fake")
            )
        )
        let finished = await waitUntil { state.workspaceOpeningSession == nil }
        #expect(finished)
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Fake")
        #expect(state.workbenchViewModel.focusedRegion == .sidebar)
        #expect(state.workbenchViewModel.solutionTree.first?.name == "Fake")
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(state.activeTransition == nil)
        #expect(state.activeWindowTitle == "Fake — Mink")

        // A standalone file launch lands in the document presentation first.
        let fileLoader = ControlledWorkspaceLoader()
        let fileState = makeState(loader: fileLoader)
        let filePath = "/tmp/MinkAsync/Note.cs"
        fileState.launch(request: .standaloneFile(path: filePath))
        #expect(fileState.surface == .workbench)
        #expect(fileState.workbenchViewModel.windowMode == .standalone)
        #expect(fileState.workbenchViewModel.activeDocument?.fileName == "Note.cs")
        #expect(fileState.workbenchViewModel.solutionTree.isEmpty)
        #expect(fileState.workbenchViewModel.fileTree.isEmpty)
        #expect(fileState.workbenchViewModel.focusedRegion == .editor)
        #expect(fileState.workspaceOpeningSession?.isStandaloneDocument == true)
        let documentRequest = try #require(
            await waitForDocumentRequest(fileLoader)
        )
        let loadedDocument = WorkbenchDocument(
            id: "standalone.\(filePath)",
            fileName: "Note.cs",
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken("public class Note {}", .keyword)]),
            ]
        )
        #expect(
            fileLoader.completeDocument(id: documentRequest.id, with: loadedDocument)
        )
        let fileFinished = await waitUntil {
            fileState.workspaceOpeningSession == nil
        }
        #expect(fileFinished)
        #expect(fileState.workbenchViewModel.activeDocument?.codeLines.first?.text == "public class Note {}")
        #expect(fileState.workbenchViewModel.focusedRegion == .editor)
        #expect(fileState.activeWindowTitle == "Note.cs — Mink")

        // A rejected request leaves exactly one actionable recovery surface.
        let rejectedLoader = ControlledWorkspaceLoader()
        let rejectedState = makeState(loader: rejectedLoader)
        rejectedState.launch(request: .workspace(path: "/tmp/MinkAsync/Unreadable.sln"))
        let rejectedRequest = try #require(
            await waitForWorkspaceRequest(rejectedLoader, count: 1)
        )
        rejectedLoader.failWorkspace(
            id: rejectedRequest.id,
            with: .unreadable(detail: "The folder descriptor could not be decoded.")
        )
        let rejectedFinished = await waitUntil {
            rejectedState.workspaceOpeningSession == nil
        }
        #expect(rejectedFinished)
        #expect(rejectedState.surface == .home)
        #expect(rejectedState.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(rejectedState.workbenchViewModel.documents.isEmpty)
        #expect(rejectedState.workspaceOpenFailure == nil)
        let failure = try #require(rejectedState.fileAccessFailure)
        #expect(failure.status == .unreadable)
        #expect(failure.diagnosticDetail == "The folder descriptor could not be decoded.")
    }

    // MARK: - #805 / #808 live loader progress and lazy tokenization

    @Test("Live filesystem opening is nonblocking, lazy, and focuses the right region (#805, #808)")
    func liveFilesystemOpeningLazyAndFocus() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkAsyncLive-\(UUID().uuidString)", isDirectory: true)
        let models = root.appendingPathComponent("Models", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = models.appendingPathComponent("OrderService.cs")
        try "public class OrderService {}\n".write(to: source, atomically: true, encoding: .utf8)

        let state = DesktopShellState(
            pickerService: AsyncTestPickerService(),
            visibleFrameProvider: { CGRect(x: 0, y: 0, width: 1000, height: 700) },
            openingMode: .asynchronous,
            workspaceLoader: FileSystemWorkspaceLoader()
        )
        let opened = await state.openWorkspaceAsync(at: root.path, kind: .folder)
        #expect(opened)
        #expect(state.surface == .workbench)
        #expect(state.workspaceOpeningSession == nil)
        #expect(!state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.workbenchViewModel.workspaceTitle == root.lastPathComponent)
        #expect(state.workbenchViewModel.focusedRegion == .sidebar)
        #expect(state.workbenchViewModel.solutionTree.first?.name == root.lastPathComponent)
        #expect(state.workbenchViewModel.solutionTree.first?.children.map(\.name) == ["Models"])
        // Eager tokenization is avoided: no document is materialized until opened.
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(state.workbenchViewModel.documentLoaders.isEmpty)
        state.workbenchViewModel.setNodeExpanded(true, nodeId: "file.Models")
        while state.workbenchViewModel.isExplorerLoading { await Task.yield() }
        #expect(!state.workbenchViewModel.documentLoaders.isEmpty)
        #expect(
            state.desiredWindowSize
                == DesktopShellState.clampedWindowSize(
                    for: .workbench,
                    visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 700)
                )
        )
        #expect(state.activeWindowTitle == "\(root.lastPathComponent) — Mink")

        state.workbenchViewModel.openDocument("file.Models/OrderService.cs")
        await state.workbenchViewModel.pendingDocumentLoad?.value
        #expect(
            state.workbenchViewModel.activeDocument?.codeLines.first?.text
                == "public class OrderService {}"
        )

        let standalone = root.appendingPathComponent("Note.cs")
        try "// standalone note\n".write(to: standalone, atomically: true, encoding: .utf8)
        let fileOpened = await state.openStandaloneDocumentAsync(at: standalone)
        #expect(fileOpened)
        #expect(state.workbenchViewModel.windowMode == .windowed)
        #expect(state.workbenchViewModel.activeDocument?.fileName == "Note.cs")
        #expect(state.workbenchViewModel.activeDocument?.codeLines.first?.text == "// standalone note")
        #expect(!state.workbenchViewModel.solutionTree.isEmpty)
        #expect(!state.workbenchViewModel.fileTree.isEmpty)
        #expect(state.workbenchViewModel.focusedRegion == .editor)
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.activeWindowTitle == "\(root.lastPathComponent) — Mink")
    }

    // MARK: - #805 / #806 cancellation, progress, stale completion

    @Test("Cancelling from Home restores query and selection and ignores late completion (#805–#806)")
    func cancelFromHomeRestoresSnapshotAndIgnoresLateResult() async throws {
        let loader = ControlledWorkspaceLoader(honorsCancellation: false)
        let state = makeState(loader: loader, tools: FakeWorkspaceToolsProvider())
        let alpha = RecentWorkspace(
            name: "Alpha.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/MinkAsync/Alpha.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        let beta = RecentWorkspace(
            name: "Beta.sln",
            displayPath: "/tmp",
            fullPath: "/tmp/MinkAsync/Beta.sln",
            kind: .solution,
            lastOpenedLabel: "Today"
        )
        state.homeViewModel.recents = [alpha, beta]
        state.homeViewModel.searchQuery = "Beta"
        state.homeViewModel.selectedWorkspaceID = beta.id

        state.openWorkspace(alpha)
        #expect(state.surface == .workbench)
        #expect(state.workspaceOpeningSession?.targetName == "Alpha.sln")
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        let request = try #require(await waitForWorkspaceRequest(loader, count: 1))
        let session = try #require(state.workspaceOpeningSession)
        #expect(session.isIndeterminate)
        #expect(session.completionFraction == nil)
        #expect(session.stage == .readingDirectory)
        #expect(state.activeTransition != nil)

        let prepared = try #require(state.workbenchViewModel.workspaceTools)
        #expect(prepared.trustPath == alpha.fullPath)
        #expect(prepared.pendingTrustRequest == nil)
        state.cancelOpeningWorkspace()
        #expect(state.workbenchViewModel.workspaceTools == nil)
        #expect(state.surface == .home)
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.activeTransition == nil)
        #expect(state.homeViewModel.searchQuery == "Beta")
        #expect(state.homeViewModel.selectedWorkspaceID == beta.id)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.workbenchViewModel.documents.isEmpty)

        // Late completion for the cancelled operation is discarded.
        #expect(loader.completeWorkspace(id: request.id, with: payload(title: "Alpha")))
        await Task.yield()
        try await Task.sleep(nanoseconds: 5_000_000)
        #expect(state.surface == .home)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.activeWindowTitle == "Mink")
    }

    @Test("Cancelling a switch keeps current documents and dirty edits intact (#806)")
    func cancelSwitchKeepsCurrentWorkspace() async throws {
        let loader = ControlledWorkspaceLoader()
        let state = makeState(loader: loader)
        seedWorkbench(state, title: "Harbor")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        let openTask = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/MinkAsync/Atlas.sln", kind: .solution)
        }
        let request = try #require(await waitForWorkspaceRequest(loader, count: 1))
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)

        state.cancelOpeningWorkspace()
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)
        loader.completeWorkspace(id: request.id, with: payload(title: "Atlas"))
        let result = await openTask.value
        #expect(result == false)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
    }

    @Test("Only the newest request can commit, and a cancelled retry of the same location accepts only the new result (#806)")
    func staleCompletionAndSameLocationRetry() async throws {
        let loader = ControlledWorkspaceLoader(honorsCancellation: false)
        let state = makeState(loader: loader)
        seedWorkbench(state, title: "Harbor")

        let taskA = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/MinkAsync/A.sln", kind: .solution)
        }
        let requestA = try #require(await waitForWorkspaceRequest(loader, count: 1))
        let opA = try #require(state.workspaceOpeningSession?.operationId)

        let taskB = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/MinkAsync/B.sln", kind: .solution)
        }
        let requestB = try #require(await waitForWorkspaceRequest(loader, count: 2))
        let opB = try #require(state.workspaceOpeningSession?.operationId)
        #expect(opA != opB)
        #expect(state.workspaceOpeningSession?.targetName == "B.sln")

        // A finishes after B started; it must not become active.
        loader.completeWorkspace(id: requestA.id, with: payload(title: "A"))
        let resultA = await taskA.value
        #expect(resultA == false)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workspaceOpeningSession?.operationId == opB)

        loader.completeWorkspace(id: requestB.id, with: payload(title: "B"))
        let resultB = await taskB.value
        #expect(resultB == true)
        #expect(state.workbenchViewModel.workspaceTitle == "B")
        #expect(state.workspaceOpeningSession == nil)

        // Cancel then retry the exact same location; only the new result wins.
        seedWorkbench(state, title: "Harbor")
        let retryState = makeState(loader: loader)
        seedWorkbench(retryState, title: "Harbor")
        let oldTask = Task { @MainActor in
            await retryState.openWorkspaceAsync(
                at: "/tmp/MinkAsync/Same.sln",
                kind: .solution
            )
        }
        let oldRequest = try #require(await waitForWorkspaceRequest(loader, count: 3))
        let oldOp = try #require(retryState.workspaceOpeningSession?.operationId)
        retryState.cancelOpeningWorkspace()
        #expect(retryState.workbenchViewModel.workspaceTitle == "Harbor")

        let newTask = Task { @MainActor in
            await retryState.openWorkspaceAsync(
                at: "/tmp/MinkAsync/Same.sln",
                kind: .solution
            )
        }
        let newRequest = try #require(await waitForWorkspaceRequest(loader, count: 4))
        let newOp = try #require(retryState.workspaceOpeningSession?.operationId)
        #expect(newOp != oldOp)

        loader.completeWorkspace(id: oldRequest.id, with: payload(title: "Old"))
        let oldResult = await oldTask.value
        #expect(oldResult == false)
        #expect(retryState.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(retryState.workspaceOpeningSession?.operationId == newOp)

        loader.completeWorkspace(id: newRequest.id, with: payload(title: "New"))
        let newResult = await newTask.value
        #expect(newResult == true)
        #expect(retryState.workbenchViewModel.workspaceTitle == "New")
        #expect(retryState.workspaceOpeningSession == nil)
    }

    // MARK: - #807 failures, diagnostics, retry, different choice

    @Test("Failed switches preserve workspace and edits, distinguish reasons, and retry opens once (#807, #809)")
    func failedSwitchReasonsRetryAndNewChoice() async throws {
        let loader = ControlledWorkspaceLoader()
        let state = makeState(loader: loader)
        seedWorkbench(state, title: "Harbor")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        let failTask = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/MinkAsync/Atlas.sln", kind: .solution)
        }
        let request = try #require(await waitForWorkspaceRequest(loader, count: 1))
        loader.failWorkspace(
            id: request.id,
            with: .unreadable(detail: "The folder descriptor could not be decoded.")
        )
        let failed = await failTask.value
        #expect(failed == false)
        let failure = try #require(state.workspaceOpenFailure)
        #expect(failure.reason == .unreadable)
        #expect(failure.targetName == "Atlas.sln")
        #expect(failure.currentWorkspaceName == "Harbor.sln")
        #expect(failure.diagnosticDetail == "The folder descriptor could not be decoded.")
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)
        #expect(state.workspaceOpeningSession == nil)

        // Missing and insufficient-access reasons remain distinct.
        let missingState = makeState(loader: loader, access: .missing)
        seedWorkbench(missingState, title: "Harbor")
        _ = await missingState.openWorkspaceAsync(at: "/tmp/MinkAsync/Gone.sln", kind: .solution)
        #expect(missingState.workspaceOpenFailure?.reason == .missing)

        let deniedState = makeState(loader: loader, access: .permissionDenied)
        seedWorkbench(deniedState, title: "Harbor")
        _ = await deniedState.openWorkspaceAsync(at: "/tmp/MinkAsync/Secret.sln", kind: .solution)
        #expect(deniedState.workspaceOpenFailure?.reason == .permissionDenied)
        #expect(deniedState.workspaceOpenFailure?.diagnosticDetail == nil)
        if case let .workspaceUnavailable(_, _, _, _, _, _, locate) = deniedState.activeTransition {
            #expect(locate == "Choose Accessible Location…")
        } else {
            Issue.record("Missing recovery sheet for denied workspace")
        }

        // Retry clears the failure, shows progress over the preserved workspace,
        // and opens the destination exactly once.
        state.retryFailedWorkspaceOpen()
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.workspaceOpeningSession != nil)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        let retryRequest = try #require(await waitForWorkspaceRequest(loader, count: 2))
        #expect(retryRequest.url.path.hasSuffix("Atlas.sln"))
        loader.completeWorkspace(id: retryRequest.id, with: payload(title: "Atlas"))
        let retried = await waitUntil { state.workspaceOpeningSession == nil }
        #expect(retried)
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "Atlas")
        #expect(state.workbenchViewModel.branchName == "main")
        await Task.yield()
        try await Task.sleep(nanoseconds: 5_000_000)
        #expect(loader.workspaceRequests().filter { $0.url.path.hasSuffix("Atlas.sln") }.count == 2)

        // Choosing a different location dismisses the stale failure details.
        let choiceLoader = ControlledWorkspaceLoader()
        let choiceState = makeState(loader: choiceLoader)
        seedWorkbench(choiceState, title: "Harbor")
        let firstTask = Task { @MainActor in
            await choiceState.openWorkspaceAsync(
                at: "/tmp/MinkAsync/Unavailable.sln",
                kind: .solution
            )
        }
        let firstRequest = try #require(await waitForWorkspaceRequest(choiceLoader, count: 1))
        choiceLoader.failWorkspace(id: firstRequest.id, with: .missing)
        _ = await firstTask.value
        #expect(choiceState.workspaceOpenFailure?.reason == .missing)

        let secondTask = Task { @MainActor in
            await choiceState.openWorkspaceAsync(
                at: "/tmp/MinkAsync/Chosen.sln",
                kind: .solution
            )
        }
        let secondRequest = try #require(await waitForWorkspaceRequest(choiceLoader, count: 2))
        #expect(choiceState.workspaceOpenFailure == nil)
        #expect(choiceState.workspaceOpeningSession?.targetName == "Chosen.sln")
        choiceLoader.completeWorkspace(id: secondRequest.id, with: payload(title: "Chosen"))
        let secondResult = await secondTask.value
        #expect(secondResult == true)
        #expect(choiceState.workbenchViewModel.workspaceTitle == "Chosen")
        #expect(choiceState.workspaceOpenFailure == nil)
    }

    // MARK: - #809 dirty switch review coordination

    @Test("Dirty switch waits for every decision and commits the destination exactly once (#809)")
    func dirtySwitchReviewCommitsOnce() async throws {
        let loader = ControlledWorkspaceLoader()
        let destination = URL(fileURLWithPath: "/tmp/MinkAsync/Destination.sln")
        let picker = AsyncTestPickerService(result: destination)
        let state = makeState(loader: loader, picker: picker)
        seedWorkbench(state, title: "Harbor")
        let invoice = WorkbenchDocument(id: "Invoice.cs", fileName: "Invoice.cs")
        var docs = state.workbenchViewModel.documents
        docs["Invoice.cs"] = invoice
        state.workbenchViewModel.configureWorkspace(
            solutionTree: state.workbenchViewModel.solutionTree,
            fileTree: state.workbenchViewModel.fileTree,
            documents: docs
        )
        state.workbenchViewModel.openDocument("Invoice.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Invoice.cs")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        await state.openProjectOrSolution()
        #expect(state.isReviewActive)
        #expect(state.workspaceOpeningSession == nil)
        #expect(loader.workspaceRequests().isEmpty)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)
        #expect(state.workbenchViewModel.documents["Invoice.cs"]?.isDirty == true)

        // Cancelling the review keeps the original window and edits active.
        state.cancelReview()
        #expect(!state.isReviewActive)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)
        #expect(state.workbenchViewModel.documents["Invoice.cs"]?.isDirty == true)

        await state.openProjectOrSolution()
        #expect(state.pendingReviewDocumentIds.count == 2)
        var saved: [String] = []
        state.onSaveDocument = { saved.append($0.id) }
        state.confirmReviewSave()
        #expect(state.pendingReviewDocumentIds.count == 1)
        #expect(state.workspaceOpeningSession == nil)
        #expect(loader.workspaceRequests().isEmpty)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")

        state.confirmReviewSave()
        #expect(saved.sorted() == ["Invoice.cs", "Order.cs"])
        let request = try #require(await waitForWorkspaceRequest(loader, count: 1))
        #expect(state.workspaceOpeningSession?.targetName == "Destination.sln")
        // Previous workspace remains identifiable while the destination loads.
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.documents.keys.sorted() == ["Invoice.cs", "Order.cs"])
        #expect(loader.workspaceRequests().count == 1)

        loader.completeWorkspace(id: request.id, with: payload(title: "Destination"))
        let settled = await waitUntil { state.workspaceOpeningSession == nil }
        #expect(settled)
        #expect(state.workbenchViewModel.workspaceTitle == "Destination")
        #expect(!state.isReviewActive)
        #expect(state.workspaceOpenFailure == nil)
        #expect(loader.workspaceRequests().count == 1)
    }

    // MARK: - #810 close workspace during opening

    @Test("Closing the workspace cancels an in-flight opening and late results never restore it (#810)")
    func closeWorkspaceCancelsOpeningAndIgnoresLateResult() async throws {
        let loader = ControlledWorkspaceLoader(honorsCancellation: false)
        let state = makeState(loader: loader)
        seedWorkbench(state, title: "Harbor")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")

        let openTask = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/MinkAsync/Harbor.sln", kind: .solution)
        }
        let oldRequest = try #require(await waitForWorkspaceRequest(loader, count: 1))
        #expect(state.workspaceOpeningSession != nil)

        state.closeWorkspace()
        #expect(state.surface == .home)
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(state.workbenchViewModel.branchName.isEmpty)
        #expect(state.workbenchViewModel.documents.isEmpty)
        #expect(state.activeTransition == nil)
        #expect(state.activeWindowTitle == "Mink")

        loader.completeWorkspace(id: oldRequest.id, with: payload(title: "Late"))
        let oldResult = await openTask.value
        #expect(oldResult == false)
        #expect(state.surface == .home)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)

        // Reopening after the close cycle works once with a fresh operation.
        let reopenTask = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/MinkAsync/Harbor.sln", kind: .solution)
        }
        let newRequest = try #require(await waitForWorkspaceRequest(loader, count: 2))
        loader.completeWorkspace(id: newRequest.id, with: payload(title: "Harbor"))
        let reopened = await reopenTask.value
        #expect(reopened)
        #expect(state.surface == .workbench)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workspaceOpeningSession == nil)
    }
    @Test
    func reviewRequestsWaitForCancellation() {
        let state = makeState(loader: ControlledWorkspaceLoader())
        seedWorkbench(state, title: "Harbor")
        state.workbenchViewModel.markDocumentDirty(true, for: "Order.cs")
        _ = state.requestCloseWorkspace()
        _ = state.requestQuit()
        _ = state.requestQuit()
        #expect(state.reviewIntent == .closeWorkspace)
        state.cancelReview()
        #expect(state.reviewIntent == .quit)
        state.cancelReview()
        #expect(!state.isReviewActive)
        #expect(state.workbenchViewModel.documents["Order.cs"]?.isDirty == true)
    }

    @Test
    func failedSaveAndDeferredStopPreserveWorkspace() async throws {
        let loader = ControlledWorkspaceLoader()
        let state = makeState(loader: loader)
        seedWorkbench(state, title: "Harbor")
        let model = state.workbenchViewModel
        model.markDocumentDirty(true, for: "Order.cs")
        model.runState = .running
        state.requestToolStop = { false }
        let path = "/tmp/MinkAsync/Destination.sln"
        _ = state.requestSwitchWorkspace(to: path)
        #expect(!state.isReviewActive)
        #expect(model.runState == .running)
        state.requestToolStop = { true }
        _ = state.requestSwitchWorkspace(to: path)
        state.confirmReviewSave()
        #expect(state.saveFailure != nil)
        #expect(model.documents["Order.cs"]?.isDirty == true)
        state.onSaveDocument = { _ in throw CocoaError(.fileWriteNoPermission) }
        state.confirmReviewSave()
        #expect(state.saveFailure != nil)
        #expect(state.pendingReviewDocumentId == "Order.cs")
        #expect(model.documents["Order.cs"]?.isDirty == true)
        #expect(model.workspaceTitle == "Harbor")
        #expect(loader.workspaceRequests().isEmpty)
        state.onSaveDocument = { _ in }
        state.confirmReviewSave()
        #expect(state.saveFailure == nil)
        #expect(!state.isReviewActive)
        #expect(state.workspaceOpeningSession != nil)
        state.cancelOpeningWorkspace()
    }

}
