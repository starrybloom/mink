import Foundation
import MinkLsp

/// Optional, debounced, revision-guarded offline spelling checks (`#91`).
///
/// Findings are published as source `Spelling` with one-based UTF-16 ranges.
/// The service only ever adds or removes its own rows, so compiler, Roslyn,
/// companion, XML and Build diagnostics for the same line remain untouched.
@MainActor
final class SpellingDiagnosticsService {
    static let sourceName = "Spelling"

    /// Larger documents are skipped to bound memory and CPU on typing pauses.
    static let maximumDocumentByteCount = 512 * 1024

    /// Typing pause before spelling an edited or opened document.
    var debounce: Duration = .milliseconds(250)

    weak var model: WorkbenchViewModel?

    /// Spelling checks are opt-in; disabling clears pending work and only
    /// spelling rows.
    var isEnabled: Bool = false {
        didSet {
            guard oldValue != isEnabled else { return }
            if isEnabled {
                evaluateOpenDocuments(force: true)
            } else {
                cancelAllAndClear()
            }
        }
    }

    /// Case-insensitive custom dictionary supplied to the checker.
    var customWords: [String] = [] {
        didSet {
            guard isEnabled, oldValue != customWords else { return }
            evaluateOpenDocuments(force: true)
        }
    }

    private struct Tracked {
        let revision: Int
        let fileName: String
        let path: String?
        let language: DocumentLanguage
    }

    private var nextToken = 0
    private var tokens: [String: Int] = [:]
    private var pending: [Int: Task<Void, Never>] = [:]
    private var running: [Int: Task<[SpellingDiagnostic], Never>] = [:]
    private var tracked: [String: Tracked] = [:]

    // MARK: - Lifecycle hooks

    /// Called when a document is opened, edited, reloaded, renamed, restored
    /// or has its language switched explicitly.
    func documentChanged(
        _ document: WorkbenchDocument,
        replacing previous: WorkbenchDocument? = nil
    ) {
        schedule(document, replacing: previous, force: false)
    }

    /// Called when an editor tab closes; cancels pending checks and clears the
    /// closing document's spelling findings only.
    func documentClosed(_ documentID: String, document: WorkbenchDocument?) {
        guard let model else { return }
        let wasTracked = tracked[documentID] != nil || tokens[documentID] != nil
        let prior = tracked.removeValue(forKey: documentID)
        cancel(documentID)
        guard wasTracked else { return }
        removeDocumentIssues(documentID: documentID, in: model)
        var paths = Set<String>()
        for path in [prior?.path, document?.fileURL?.path].compactMap({ $0 }) where !path.isEmpty {
            paths.insert(path)
        }
        for path in paths {
            model.replaceDiagnosticReport(source: Self.sourceName, path: path, with: [])
        }
    }

    /// Called when the workspace visit is cleared; cancels all pending work
    /// and removes spelling findings while preserving other sources.
    func reset() {
        for task in pending.values { task.cancel() }
        for task in running.values { task.cancel() }
        pending.removeAll()
        running.removeAll()
        tokens.removeAll()
        tracked.removeAll()
        guard let model else { return }
        guard model.issues.contains(where: { Self.isSpellingSource($0.source) }) else { return }
        model.issues.removeAll { Self.isSpellingSource($0.source) }
    }

    // MARK: - Scheduling

    private func evaluateOpenDocuments(force: Bool) {
        guard let model else { return }
        for document in model.openDocuments {
            schedule(document, replacing: nil, force: force)
        }
    }

    private func schedule(
        _ document: WorkbenchDocument,
        replacing previous: WorkbenchDocument?,
        force: Bool
    ) {
        guard let model, isEnabled else { return }
        let id = document.id
        let language = document.documentLanguage
        let text = document.editableText
        let path = document.fileURL?.path
        let wasTracked = tracked[id] != nil || tokens[id] != nil

        guard let text, text.utf8.count <= Self.maximumDocumentByteCount else {
            guard wasTracked else { return }
            let prior = tracked.removeValue(forKey: id)
            cancel(id)
            clearIssues(documentID: id, paths: [prior?.path, previous?.fileURL?.path, path], in: model)
            return
        }

        if !force, let prior = tracked[id], tokens[id] != nil {
            let sameText = previous.map {
                $0.editableText?.utf8.elementsEqual(text.utf8) == true
            } ?? true
            if prior.revision == document.recoveryRevision,
               prior.fileName == document.fileName,
               prior.path == path,
               prior.language == language,
               sameText {
                return
            }
        }

        let prior = tracked[id]
        cancel(id)
        removeDocumentIssues(documentID: id, in: model)
        var stalePaths = Set<String>()
        if let prior, prior.path != path || prior.language != language {
            if let priorPath = prior.path, !priorPath.isEmpty { stalePaths.insert(priorPath) }
        }
        if let previous, previous.fileURL?.path != path || previous.documentLanguage != language {
            if let previousPath = previous.fileURL?.path, !previousPath.isEmpty {
                stalePaths.insert(previousPath)
            }
        }
        for stalePath in stalePaths {
            model.replaceDiagnosticReport(source: Self.sourceName, path: stalePath, with: [])
        }

        let snapshot = Tracked(
            revision: document.recoveryRevision,
            fileName: document.fileName,
            path: path,
            language: language
        )
        tracked[id] = snapshot

        let token = makeToken(for: id)
        let fileName = document.fileName
        let spellingLanguage = Self.spellingLanguageIdentifier(for: language)
        let customWords = self.customWords
        let pause = debounce

        let task = Task { [weak self] in
            defer { self?.pending[token] = nil }
            do {
                try await Task.sleep(for: pause)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.tokens[id] == token else { return }
            let work = Task.detached(priority: .utility) {
                MinkLsp.checkSpelling(
                    text: text,
                    language: spellingLanguage,
                    customWords: customWords
                )
            }
            self.running[token] = work
            let result = await work.value
            self.running[token] = nil
            guard !Task.isCancelled, self.tokens[id] == token else { return }
            guard let model = self.model,
                  let current = model.documents[id],
                  model.openDocumentIds.contains(id),
                  current.recoveryRevision == snapshot.revision,
                  current.fileName == fileName,
                  current.fileURL?.path == path,
                  current.documentLanguage == language,
                  current.editableText?.utf8.elementsEqual(text.utf8) == true else {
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

    // MARK: - Publishing

    private func publish(
        _ result: [SpellingDiagnostic],
        token: Int,
        documentID: String,
        fileName: String,
        path: String?,
        in model: WorkbenchViewModel
    ) {
        let rows = result.enumerated().map { index, item -> WorkbenchDiagnostic in
            let detail: String
            if let suggestion = item.suggestion {
                detail = "\(fileName)   ›   Line \(item.startLine)      \(item.word) → \(suggestion)"
            } else {
                detail = "\(fileName)   ›   Line \(item.startLine)      \(item.message)"
            }
            return WorkbenchDiagnostic(
                id: "spell|\(documentID)|\(token)|\(index)",
                code: "SPELL",
                message: item.message,
                fileName: fileName,
                line: Int(item.startLine),
                detail: detail,
                severity: .info,
                source: Self.sourceName,
                column: Int(item.startColumn),
                endLine: Int(item.endLine),
                endColumn: Int(item.endColumn),
                path: path
            )
        }
        let prefix = "spell|\(documentID)|"
        let existing = model.issues.filter { $0.id.hasPrefix(prefix) }
        if existing == rows { return }

        if let path, !path.isEmpty {
            model.replaceDiagnosticReport(source: Self.sourceName, path: path, with: rows)
        } else {
            if model.issues.contains(where: { $0.id.hasPrefix(prefix) }) {
                model.issues.removeAll { $0.id.hasPrefix(prefix) }
            }
            if !rows.isEmpty {
                var ids = Set(model.issues.lazy.map(\.id))
                for row in rows where ids.insert(row.id).inserted {
                    model.issues.append(row)
                }
            }
        }
    }

    // MARK: - Cleanup

    private func cancelAllAndClear() {
        for task in pending.values { task.cancel() }
        for task in running.values { task.cancel() }
        pending.removeAll()
        running.removeAll()
        tokens.removeAll()
        tracked.removeAll()
        guard let model else { return }
        guard model.issues.contains(where: { Self.isSpellingSource($0.source) }) else { return }
        model.issues.removeAll { Self.isSpellingSource($0.source) }
    }

    private func clearIssues(
        documentID: String,
        paths: [String?],
        in model: WorkbenchViewModel
    ) {
        removeDocumentIssues(documentID: documentID, in: model)
        for path in Set(paths.compactMap { $0 }.filter { !$0.isEmpty }) {
            model.replaceDiagnosticReport(source: Self.sourceName, path: path, with: [])
        }
    }

    private func removeDocumentIssues(
        documentID: String,
        in model: WorkbenchViewModel
    ) {
        let prefix = "spell|\(documentID)|"
        guard model.issues.contains(where: { $0.id.hasPrefix(prefix) }) else { return }
        model.issues.removeAll { $0.id.hasPrefix(prefix) }
    }

    private static func isSpellingSource(_ source: String) -> Bool {
        source.caseInsensitiveCompare(sourceName) == .orderedSame
    }

    private static func spellingLanguageIdentifier(for language: DocumentLanguage) -> String {
        switch language {
        case .protobuf:
            return "protobuf"
        default:
            return language.rawValue.lowercased()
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
