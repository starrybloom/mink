import Foundation
import MinkLsp

/// Debounced, revision-guarded companion language checks (`#84`–`#90`).
///
/// Each open companion document is validated independently for its own
/// language and diagnostic source. Every published row carries a prefix scoped
/// to its document (`companion|<documentID>|`), so refreshing, switching
/// languages, closing a tab or resetting the workspace only ever touches that
/// document's companion findings and never disturbs Roslyn, Build, XML or
/// spelling reports.
@MainActor
final class CompanionDiagnosticsService {
    /// Larger documents are skipped to bound memory and CPU on typing pauses.
    static let maximumDocumentByteCount = 512 * 1024

    /// True when the local JSON/JSONC/YAML validator (or a test provider)
    /// owns this document rather than a live `LanguageServerSession`.
    private func isLocallyValidated(
        _ languageID: String,
        document: WorkbenchDocument
    ) -> Bool {
        switch LspLanguageRouting.normalize(languageID) {
        case "html", "css", "sql":
            return false
        default:
            break
        }
        if providerEvaluator != nil {
            if let model,
               model.languageWorkspace?.managedSession(for: document.documentLanguage) != nil {
                return false
            }
            return true
        }
        return !Self.liveSessionLanguages.contains(languageID.lowercased())
    }

    /// Display source names produced by companion languages.
    private static let companionSourceNames: Set<String> = [
        "typescript", "javascript", "yaml", "json", "html", "css", "markdown", "razor",
    ]

    /// Language identifiers served by a live `LanguageServerSession`; the local
    /// JSON/JSONC/YAML validator must never overwrite or clear their reports.
    private static let liveSessionLanguages: Set<String> = [
        "html", "htm", "xhtml",
        "css", "scss", "less",
        "typescript", "ts", "tsx", "typescriptreact",
        "javascript", "js", "mjs", "cjs", "jsx", "javascriptreact",
        "sql", "pgsql", "psql",
    ]

    /// Source names that can carry live `LanguageServerSession` diagnostics.
    private static let liveSessionSourceNames: Set<String> = [
        "html", "css", "typescript", "javascript", "sql",
    ]

    /// Typing pause before validating an edited or opened companion document.
    var debounce: Duration = .milliseconds(250)

    /// Optional replacement evaluator for tests and future companion providers.
    /// Receives `(text, language, path)` and returns zero-based UTF-16 findings.
    var providerEvaluator: (@Sendable (String, String, String) -> [CompanionDiagnostic])?

    weak var model: WorkbenchViewModel?

    private struct Tracked {
        let revision: Int
        let fileName: String
        let path: String?
        let languageID: String
        let source: String
    }

    private var nextToken = 0
    private var tokens: [String: Int] = [:]
    private var pending: [Int: Task<Void, Never>] = [:]
    private var running: [Int: Task<[CompanionDiagnostic], Never>] = [:]
    private var tracked: [String: Tracked] = [:]
    private var sourcesByDocument: [String: Set<String>] = [:]

    // MARK: - Lifecycle hooks

    /// Called when a document is opened, edited, reloaded, renamed, restored
    /// or has its language switched explicitly.
    func documentChanged(
        _ document: WorkbenchDocument,
        replacing previous: WorkbenchDocument? = nil
    ) {
        guard let model else { return }
        let id = document.id
        let languageID = document.documentLanguage.lspLanguageIdentifier
        let source = MinkLsp.companionSourceName(language: languageID)
        let text = document.editableText
        let path = document.fileURL?.path
        let wasTracked = tracked[id] != nil || tokens[id] != nil || sourcesByDocument[id] != nil
        // Only clear a previous document's source if this service tracked it;
        // never clear live session diagnostics for untracked documents.
        let previousSource = wasTracked ? previous.flatMap {
            MinkLsp.companionSourceName(language: $0.documentLanguage.lspLanguageIdentifier)
        } : nil
        let trackable = source != nil && isLocallyValidated(languageID, document: document)

        guard trackable, let source, let text, text.utf8.count <= Self.maximumDocumentByteCount else {
            guard wasTracked || previousSource != nil else { return }
            let prior = tracked.removeValue(forKey: id)
            let priorSources = sourcesByDocument.removeValue(forKey: id) ?? []
            cancel(id)
            clearIssues(
                documentID: id,
                paths: [prior?.path, previous?.fileURL?.path, path],
                sources: priorSources.union(previousSource.map { [$0] } ?? []),
                in: model
            )
            return
        }

        if let prior = tracked[id], tokens[id] != nil {
            let sameText = previous.map {
                $0.editableText?.utf8.elementsEqual(text.utf8) == true
            } ?? true
            if prior.revision == document.recoveryRevision,
               prior.fileName == document.fileName,
               prior.path == path,
               prior.languageID == languageID,
               prior.source == source,
               sameText {
                return
            }
        }

        let prior = tracked[id]
        let priorSources = sourcesByDocument[id] ?? []
        cancel(id)
        removeDocumentIssues(documentID: id, in: model)
        if let prior, prior.path != path || prior.source != source || prior.languageID != languageID {
            clearPathReports(
                paths: [prior.path, previous?.fileURL?.path],
                sources: priorSources.union([prior.source]),
                in: model
            )
        } else if let previous, previous.fileURL?.path != path || previousSource != source {
            clearPathReports(
                paths: [previous.fileURL?.path],
                sources: Set(previousSource.map { [$0] } ?? []),
                in: model
            )
        }

        let snapshot = Tracked(
            revision: document.recoveryRevision,
            fileName: document.fileName,
            path: path,
            languageID: languageID,
            source: source
        )
        tracked[id] = snapshot
        sourcesByDocument[id] = [source]

        let token = makeToken(for: id)
        let fileName = document.fileName
        let requestPath = path ?? fileName
        let pause = debounce
        let evaluator = Self.makeEvaluator(providerEvaluator)

        let task = Task { [weak self] in
            defer { self?.pending[token] = nil }
            do {
                try await Task.sleep(for: pause)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.tokens[id] == token else { return }
            let work = Task.detached(priority: .utility) {
                evaluator(text, languageID, requestPath)
            }
            self.running[token] = work
            let result = await work.value
            self.running[token] = nil
            guard !Task.isCancelled, self.tokens[id] == token else { return }
            guard let model = self.model,
                  let current = model.documents[id],
                  model.openDocumentIds.contains(id),
                  current.editableText?.utf8.elementsEqual(text.utf8) == true,
                  current.fileName == fileName,
                  current.fileURL?.path == path,
                  current.recoveryRevision == snapshot.revision,
                  current.documentLanguage.lspLanguageIdentifier == languageID,
                  MinkLsp.companionSourceName(language: current.documentLanguage.lspLanguageIdentifier) == source else {
                return
            }
            self.publish(
                result,
                documentID: id,
                expectedSource: source,
                fileName: fileName,
                path: path,
                in: model
            )
        }
        pending[token] = task
    }

    /// Called when an editor tab closes; cancels pending checks and clears the
    /// closing document's companion findings only.
    func documentClosed(_ documentID: String, document: WorkbenchDocument?) {
        guard let model else { return }
        let wasTracked = tracked[documentID] != nil
            || tokens[documentID] != nil
            || sourcesByDocument[documentID] != nil
        let prior = tracked.removeValue(forKey: documentID)
        let priorSources = sourcesByDocument.removeValue(forKey: documentID) ?? []
        cancel(documentID)
        let documentSource = document.flatMap {
            MinkLsp.companionSourceName(language: $0.documentLanguage.lspLanguageIdentifier)
        }
        // Live session documents are closed by LanguageWorkspace; only clear
        // sources this local validator actually tracked.
        guard wasTracked || !priorSources.isEmpty else { return }
        clearIssues(
            documentID: documentID,
            paths: [prior?.path, document?.fileURL?.path],
            sources: priorSources.union(wasTracked ? (documentSource.map { [$0] } ?? []) : []),
            in: model
        )
    }

    /// Called when the workspace visit is cleared; cancels all pending work
    /// and removes companion findings while preserving other sources.
    func reset() {
        for task in pending.values { task.cancel() }
        for task in running.values { task.cancel() }
        pending.removeAll()
        running.removeAll()
        tokens.removeAll()
        tracked.removeAll()
        sourcesByDocument.removeAll()
        guard let model else { return }
        guard model.issues.contains(where: { Self.isCompanionIssue($0) }) else { return }
        model.issues.removeAll { Self.isCompanionIssue($0) }
    }

    // MARK: - Publishing

    private func publish(
        _ result: [CompanionDiagnostic],
        documentID: String,
        expectedSource: String,
        fileName: String,
        path: String?,
        in model: WorkbenchViewModel
    ) {
        var bySource: [String: [WorkbenchDiagnostic]] = [:]
        var sourceOrder: [String] = []
        for (index, item) in result.enumerated() {
            let rawSource = item.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let rowSource = rawSource.isEmpty ? expectedSource : rawSource
            let line = Int(item.startLine) + 1
            let column = Int(item.startColumn) + 1
            let endLine = Int(item.endLine) + 1
            let endColumn = Int(item.endColumn) + 1
            let row = WorkbenchDiagnostic(
                id: "companion|\(documentID)|\(rowSource.lowercased())|\(index)",
                code: item.code,
                message: item.message,
                fileName: fileName,
                line: line,
                detail: "\(fileName)   ›   Line \(line)      \(item.message)",
                severity: WorkbenchDiagnosticSeverity(rawValue: item.severity.lowercased()) ?? .info,
                source: rowSource,
                column: column,
                endLine: endLine,
                endColumn: endColumn,
                path: path
            )
            if bySource[rowSource] == nil { sourceOrder.append(rowSource) }
            bySource[rowSource, default: []].append(row)
        }
        let report = sourceOrder.flatMap { bySource[$0] ?? [] }
        let prefix = "companion|\(documentID)|"
        let existing = model.issues.filter { $0.id.hasPrefix(prefix) }
        if existing == report { return }
        if let path, !path.isEmpty {
            var allSources = Set(sourceOrder)
            allSources.insert(expectedSource)
            for source in allSources {
                model.replaceDiagnosticReport(
                    source: source,
                    path: path,
                    with: bySource[source] ?? []
                )
            }
        } else {
            if !existing.isEmpty {
                model.issues.removeAll { $0.id.hasPrefix(prefix) }
            }
            if !report.isEmpty {
                var ids = Set(model.issues.lazy.map(\.id))
                for row in report where ids.insert(row.id).inserted {
                    model.issues.append(row)
                }
            }
        }
        sourcesByDocument[documentID] = Set(sourceOrder).union([expectedSource])
    }

    // MARK: - Cleanup

    private func clearIssues(
        documentID: String,
        paths: [String?],
        sources: Set<String>,
        in model: WorkbenchViewModel
    ) {
        removeDocumentIssues(documentID: documentID, in: model)
        clearPathReports(paths: paths, sources: sources, in: model)
    }

    private func clearPathReports(
        paths: [String?],
        sources: Set<String>,
        in model: WorkbenchViewModel
    ) {
        guard !sources.isEmpty else { return }
        for path in paths.compactMap({ $0 }).filter({ !$0.isEmpty }) {
            for source in sources {
                model.replaceDiagnosticReport(source: source, path: path, with: [])
            }
        }
    }

    private func removeDocumentIssues(
        documentID: String,
        in model: WorkbenchViewModel
    ) {
        let prefix = "companion|\(documentID)|"
        guard model.issues.contains(where: { $0.id.hasPrefix(prefix) }) else { return }
        model.issues.removeAll { $0.id.hasPrefix(prefix) }
    }

    private static func isCompanionIssue(_ issue: WorkbenchDiagnostic) -> Bool {
        if issue.id.hasPrefix("companion|") { return true }
        let source = issue.source.lowercased()
        guard companionSourceNames.contains(source) else { return false }
        return !liveSessionSourceNames.contains(source)
    }

    // MARK: - Task bookkeeping

    private static func makeEvaluator(
        _ provider: (@Sendable (String, String, String) -> [CompanionDiagnostic])?
    ) -> @Sendable (String, String, String) -> [CompanionDiagnostic] {
        if let provider { return provider }
        return { text, language, path in
            MinkLsp.validateCompanionDocument(text: text, language: language, path: path)
        }
    }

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
