import Foundation
import MinkFeatures

extension DesktopShellState {
    /// A snapshot belongs to a tab, not to whichever document is active when I/O completes.
    func persist(_ snapshot: WorkbenchDocument, to target: URL, checkOnly: Bool = false) async throws -> Bool {
        guard let baseline = snapshot.baseline, let text = snapshot.editableText else { return false }
        let model = workbenchViewModel
        let sameFile = snapshot.fileURL == target
        guard !model.openDocuments.contains(where: { $0.id != snapshot.id && $0.fileURL == target }) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let windows = baseline.encodingLabel == "Windows-1252"
        let disk = try await Task.detached { () throws -> DocumentFile? in
            do { return try DocumentFile.read(target, windows1252: sameFile && windows) }
            catch DocumentFileError.missing { return nil as DocumentFile? }
        }.value
        guard !Task.isCancelled, let current = model.documents[snapshot.id],
              current.fileURL == snapshot.fileURL, current.baseline == baseline else { return false }
        if sameFile && disk?.data != baseline.data {
            if checkOnly {
                guard model.activeDocumentId == current.id, !isSaving, !isReviewActive,
                      model.pendingTransition == nil, isWindowActive else { return false }
            }
            let decision: DocumentDialogs.Choice
            if !current.isDirty && disk != nil {
                decision = .reload
            } else {
                guard current.editableText?.utf8.elementsEqual(text.utf8) == true else { return false }
                decision = resolveConflict(target, baseline.text, text, disk?.text)
            }
            switch decision {
            case .cancel: return false
            case .reload:
                guard let disk else { return false }
                let latest = try await Task.detached { try DocumentFile.read(target, windows1252: windows) }.value
                guard latest.data == disk.data else { throw DocumentFileError.changed }
                guard let live = model.documents[snapshot.id], live.baseline == baseline,
                      live.editableText?.utf8.elementsEqual(text.utf8) == true else { return false }
                installRevision(disk, in: live, target: target, reload: true)
                await model.recoveryDidDiscardAndWait(live)
                return true
            case .overwrite: break
            }
        } else if checkOnly { return false }

        let writer = writeBytes
        let saved = try await Task.detached(priority: .userInitiated) {
            let bytes = try baseline.encoded(text)
            let file = try DocumentFile(data: bytes, windows1252: windows)
            guard file.text.utf8.elementsEqual(text.utf8) else { throw DocumentFileError.unrepresentable }
            try writer(bytes, target, disk?.data)
            return file
        }.value
        guard !Task.isCancelled, let live = model.documents[snapshot.id], live.fileURL == snapshot.fileURL,
              live.baseline == baseline else { return false }
        installRevision(saved, in: live, target: target, reload: false)
        await model.recoveryDidSave(snapshot, live: model.documents[live.id])
        return model.documents[live.id]?.isDirty == false
    }

    private func installRevision(_ file: DocumentFile, in live: WorkbenchDocument, target: URL, reload: Bool) {
        var document = live
        if target != live.fileURL {
            document.fileURL = target
            document.fileName = target.lastPathComponent
            document.language = FileSystemWorkspaceLoader.language(for: target)
            document.iconKind = FileSystemWorkspaceLoader.fileIconKind(for: target)
            document.breadcrumbs = FileSystemWorkspaceLoader.makeBreadcrumbs(
                documentID: live.id, workspaceTitle: target.deletingLastPathComponent().lastPathComponent,
                folderPath: [], fileName: document.fileName, fileURL: target)
        }
        if reload { document.editableText = file.text }
        document.baseline = file
        document.encoding = file.encodingLabel
        document.lineEnding = file.lineEndingLabel
        document.isDirty = document.editableText?.utf8.elementsEqual(file.text.utf8) != true
        document.codeLines = []
        workbenchViewModel.updateFile(document, reloaded: reload)
        configureStandaloneLsp(for: document)
    }

    /// Watch only the visible file. Switching tabs checks for changes made while hidden.
    func observeActiveFile() async {
        let model = workbenchViewModel
        guard let initial = model.activeDocument, let url = initial.fileURL else { return }
        while !Task.isCancelled, model.activeDocumentId == initial.id, model.activeDocument?.fileURL == url {
            let fd = open(url.path, O_EVTONLY | O_NOFOLLOW)
            let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            var watcher: DispatchSourceFileSystemObject?
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
                source.setEventHandler { continuation.yield(()) }
                source.setCancelHandler { close(fd) }
                source.resume()
                watcher = source
            }
            defer { watcher?.cancel(); continuation.finish() }
            if let active = model.activeDocument, !isSaving, isWindowActive {
                do { _ = try await persist(active, to: url, checkOnly: true) }
                catch { if !Task.isCancelled { DocumentDialogs.error(error.localizedDescription) } }
            }
            guard fd >= 0 else { return }
            for await _ in events { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }
}
