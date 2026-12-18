import Foundation
import MinkFeatures

extension DesktopShellState {
    /// Non-blocking reports for saved workspace tabs that could not be restored
    /// because the file is missing or unreadable (#23).
    public var sessionRestoreIssues: [WorkspaceSessionIssue] {
        workbenchViewModel.sessionRestoreIssues
    }

    public func dismissSessionRestoreIssues() {
        workbenchViewModel.clearSessionRestoreIssues()
    }

    /// Captures the current workspace's tabs and editor positions without
    /// touching unsaved text or recoverable drafts (#23, #24).
    package func persistCurrentSession() {
        sessionWrite?.cancel()
        sessionWrite = nil
        guard !workbenchViewModel.isRestoringSession else { return }
        let workspacePath = workbenchViewModel.workspaceLocationPath
        guard !workspacePath.isEmpty else { return }
        sessionStore.save(makeSessionSnapshot(), for: workspacePath)
    }

    func makeSessionSnapshot() -> WorkspaceSessionSnapshot {
        let model = workbenchViewModel
        var tabs: [WorkspaceDocumentSession] = []
        var seenPaths = Set<String>()
        var pathByDocumentID: [String: String] = [:]
        for id in model.openDocumentIds {
            guard let document = model.documents[id], let url = document.fileURL else {
                continue
            }
            let path = url.standardizedFileURL.path
            guard seenPaths.insert(path).inserted else { continue }
            pathByDocumentID[id] = path
            let scroll = Double(document.scrollOffset)
            tabs.append(WorkspaceDocumentSession(
                documentID: document.id,
                path: path,
                cursorLine: document.cursorLine,
                cursorColumn: document.cursorColumn,
                selection: document.selection,
                scrollOffset: scroll.isFinite ? scroll : 0,
                isPinned: document.isPinned
            ))
        }
        let activePath = model.activeDocumentId.flatMap { pathByDocumentID[$0] }
        return WorkspaceSessionSnapshot(tabs: tabs, activeDocumentPath: activePath)
    }

    func restoreSessionIfAvailable(
        for workspacePath: String,
        payload: WorkspaceLoadPayload
    ) {
        guard let snapshot = sessionStore.snapshot(for: workspacePath),
              !snapshot.tabs.isEmpty else { return }
        var loaders = workbenchViewModel.documentLoaders
        let items = snapshot.tabs.map { tab -> WorkbenchSessionRestoreItem in
            let url = URL(fileURLWithPath: tab.path)
            // Nested folders have no explorer loaders until expanded.
            if payload.documentSources[tab.documentID]?.url.standardizedFileURL.path != tab.path {
                let root = URL(fileURLWithPath: workspacePath)
                let folders = url.deletingLastPathComponent().pathComponents.dropFirst(root.pathComponents.count)
                let source = WorkspaceDocumentSource(url: url, documentID: tab.documentID,
                    workspaceTitle: payload.title, folderPath: Array(folders),
                    iconKind: FileSystemWorkspaceLoader.fileIconKind(for: url))
                loaders[tab.documentID] = source.loader
            }
            return WorkbenchSessionRestoreItem(
                documentID: tab.documentID,
                fileName: url.lastPathComponent,
                cursorLine: tab.cursorLine,
                cursorColumn: tab.cursorColumn,
                selection: tab.selection,
                scrollOffset: CGFloat(tab.scrollOffset),
                isPinned: tab.isPinned,
                isActive: tab.path == snapshot.activeDocumentPath
            )
        }
        workbenchViewModel.restoreSession(items, loaders: loaders)
    }
}
