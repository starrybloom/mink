import Foundation

/// Debounced, revision-guarded offline XML checks for open project XML
/// documents (`#59`).
///
/// The controller runs regardless of workspace trust, language plugins or
/// language-service availability. Edits cancel obsolete debounce timers and
/// in-flight scans; results are published only when the document still exists
/// at the same revision, file name and path. Findings are stored through the
/// shared diagnostic report API as source `XML`, so other sources are never
/// disturbed and resolved XML findings disappear on the next validation.
@MainActor
final class ProjectXMLDiagnostics {
    static let sourceName = "XML"

    /// Typing pause before validating an edited or opened XML document.
    var debounce: Duration = .milliseconds(300)

    weak var model: WorkbenchViewModel?

    private var nextToken = 0
    private var tokens: [String: Int] = [:]
    private var pending: [Int: Task<Void, Never>] = [:]
    private var running: [Int: Task<ProjectXMLValidation, Never>] = [:]
    private var tracked: Set<String> = []

    // MARK: - Lifecycle hooks

    /// Called when a document is opened, edited, reloaded, renamed or restored.
    func documentChanged(
        _ document: WorkbenchDocument,
        replacing previous: WorkbenchDocument? = nil
    ) {
        guard let model else { return }
        let id = document.id
        let pathChanged = previous?.fileURL?.path != document.fileURL?.path
        let nameChanged = previous?.fileName != document.fileName

        guard ProjectXMLValidator.handles(fileName: document.fileName) else {
            let wasTracked = tracked.contains(id) || tokens[id] != nil
            guard wasTracked || (previous.map { ProjectXMLValidator.handles(fileName: $0.fileName) } ?? false) else {
                return
            }
            cancel(id)
            tracked.remove(id)
            clearIssues(for: document, previous: previous, in: model)
            return
        }

        guard let text = document.editableText else {
            cancel(id)
            tracked.remove(id)
            clearIssues(for: document, previous: previous, in: model)
            return
        }

        if let previous, !pathChanged, !nameChanged,
           previous.recoveryRevision == document.recoveryRevision,
           previous.editableText?.utf8.elementsEqual(text.utf8) == true { return }
        cancel(id)
        removeDocumentScopedIssues(documentID: id, in: model)
        if let previous, pathChanged || nameChanged {
            clearIssues(for: document, previous: previous, in: model)
        }
        tracked.insert(id)

        let token = makeToken(for: id)
        let fileName = document.fileName
        let path = document.fileURL?.path
        let revision = document.recoveryRevision
        let pause = debounce

        let task = Task { [weak self] in
            do {
                try await Task.sleep(for: pause)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.tokens[id] == token else { return }
            let validation = Task.detached(priority: .utility) {
                ProjectXMLValidator.validate(text, isCancelled: { Task.isCancelled })
            }
            self.running[token] = validation
            let result = await validation.value
            self.running[token] = nil
            self.pending[token] = nil
            guard !Task.isCancelled, self.tokens[id] == token else { return }
            guard let model = self.model,
                  let current = model.documents[id],
                  model.openDocumentIds.contains(id),
                  current.editableText != nil,
                  current.fileName == fileName,
                  current.fileURL?.path == path,
                  current.recoveryRevision == revision,
                  ProjectXMLValidator.handles(fileName: current.fileName) else {
                return
            }
            self.publish(
                result,
                token: token,
                documentID: id,
                fileName: fileName,
                path: path,
                in: model
            )
        }
        pending[token] = task
    }

    /// Called when an editor tab closes; cancels pending checks and clears the
    /// closing document's XML findings only.
    func documentClosed(_ documentID: String, document: WorkbenchDocument?) {
        guard let model else { return }
        let wasTracked = tracked.remove(documentID) != nil
        let isXML = document.map { ProjectXMLValidator.handles(fileName: $0.fileName) } ?? false
        cancel(documentID)
        guard wasTracked || isXML else { return }
        if let path = document?.fileURL?.path, !path.isEmpty {
            model.replaceDiagnosticReport(source: Self.sourceName, path: path, with: [])
        }
        removeDocumentScopedIssues(documentID: documentID, in: model)
    }

    /// Called when the workspace visit is cleared; drops all pending work and
    /// XML findings while preserving findings from other sources.
    func reset() {
        for task in pending.values { task.cancel() }
        for task in running.values { task.cancel() }
        pending.removeAll()
        running.removeAll()
        tokens.removeAll()
        tracked.removeAll()
        guard let model else { return }
        model.issues.removeAll { $0.source.caseInsensitiveCompare(Self.sourceName) == .orderedSame }
        if let selected = model.selectedIssueId,
           !model.issues.contains(where: { $0.id == selected }) {
            model.selectedIssueId = nil
        }
    }

    // MARK: - Publishing

    private func publish(
        _ result: ProjectXMLValidation,
        token: Int,
        documentID: String,
        fileName: String,
        path: String?,
        in model: WorkbenchViewModel
    ) {
        let report: [WorkbenchDiagnostic]
        switch result {
        case .cancelled:
            return
        case .valid:
            report = []
        case let .invalid(failure):
            report = [
                WorkbenchDiagnostic(
                    id: "xml|\(documentID)|\(token)",
                    code: ProjectXMLValidator.diagnosticCode,
                    message: failure.message,
                    fileName: fileName,
                    line: failure.start.line,
                    detail: "\(fileName)   ›   Line \(failure.start.line)      \(failure.message)",
                    severity: .error,
                    source: Self.sourceName,
                    column: failure.start.column,
                    endLine: failure.end.line,
                    endColumn: failure.end.column,
                    path: path
                ),
            ]
        }

        let prefix = "xml|\(documentID)|"
        let existing = model.issues.filter { issue in
            guard issue.source.caseInsensitiveCompare(Self.sourceName) == .orderedSame else { return false }
            if issue.id.hasPrefix(prefix) { return true }
            guard let path, !path.isEmpty else { return false }
            return DiagnosticTargetIdentity.pathsMatch(issue.path, path)
        }
        if existing == report { return }

        // Retire any document-scoped rows (including untitled documents moved to
        // a path) before the report API replaces the path-scoped XML report.
        removeDocumentScopedIssues(documentID: documentID, in: model)
        if let path, !path.isEmpty {
            model.replaceDiagnosticReport(source: Self.sourceName, path: path, with: report)
        } else if !report.isEmpty {
            model.issues.append(contentsOf: report)
            if let selected = model.selectedIssueId,
               !model.issues.contains(where: { $0.id == selected }) {
                model.selectedIssueId = nil
            }
        }
    }

    // MARK: - Cleanup

    private func clearIssues(
        for document: WorkbenchDocument,
        previous: WorkbenchDocument?,
        in model: WorkbenchViewModel
    ) {
        if let previousPath = previous?.fileURL?.path,
           !previousPath.isEmpty,
           previousPath != document.fileURL?.path {
            model.replaceDiagnosticReport(source: Self.sourceName, path: previousPath, with: [])
        }
        if let path = document.fileURL?.path, !path.isEmpty {
            model.replaceDiagnosticReport(source: Self.sourceName, path: path, with: [])
        }
        removeDocumentScopedIssues(documentID: document.id, in: model)
    }

    private func removeDocumentScopedIssues(
        documentID: String,
        in model: WorkbenchViewModel
    ) {
        let prefix = "xml|\(documentID)|"
        guard model.issues.contains(where: {
            $0.source.caseInsensitiveCompare(Self.sourceName) == .orderedSame && $0.id.hasPrefix(prefix)
        }) else { return }
        model.issues.removeAll {
            $0.source.caseInsensitiveCompare(Self.sourceName) == .orderedSame && $0.id.hasPrefix(prefix)
        }
        if let selected = model.selectedIssueId,
           !model.issues.contains(where: { $0.id == selected }) {
            model.selectedIssueId = nil
        }
    }

    // MARK: - Task bookkeeping

    private func makeToken(for id: String) -> Int {
        nextToken &+= 1
        tokens[id] = nextToken
        return nextToken
    }

    private func cancel(_ id: String) {
        guard let token = tokens.removeValue(forKey: id) else { return }
        pending.removeValue(forKey: token)?.cancel()
        running.removeValue(forKey: token)?.cancel()
    }
}
