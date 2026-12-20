import Foundation
import MinkLsp
import MinkPlugins
import Observation

/// One visit to a workspace. A new listener identifies each Roslyn process group.
@Observable @MainActor
final class LanguageWorkspace {
    private weak var model: WorkbenchViewModel?
    private let root: String
    private let project: String?
    private(set) var session: CSharpSession?
    let sourceActions = SourceActions()
    private var versions: [String: (revision: Int, wire: Int)] = [:]
    private var nextVersion = 1
    private var status = LanguageStatus()
    private var listener: LanguageEvents?

    init(model: WorkbenchViewModel, root: String, selectedPath: String?) {
        self.model = model
        self.root = root
        project = selectedPath.flatMap {
            $0 != root && ["csproj", "sln", "slnx"].contains(($0 as NSString).pathExtension.lowercased()) ? $0 : nil
        }
    }

    func refresh() {
        guard let model else { return }
        let trusted = model.workspaceTools?.isTrusted == true
        let plugins = model.pluginPreferences
        let enabled = plugins.isEnabled(.csharp)
        let allowed = builtinProvider(language: "csharp", enabled: enabled, trusted: trusted) == "csharp"
        let documents = model.openDocuments.filter {
            $0.documentLanguage == .csharp && $0.fileURL != nil && $0.editableText != nil
        }
        if !allowed || (project == nil && documents.isEmpty) {
            if listener != nil { stop() }
        } else {
            if listener == nil { start() }
            let paths = Set(documents.compactMap { $0.fileURL?.path })
            for path in versions.keys where !paths.contains(path) {
                do { try session?.closeDocument(path: path) }
                catch { fail(error); break }
                versions[path] = nil
                replaceDiagnostics(path: path, with: [])
            }
            for document in documents { sync(document) }
        }
        guard let active = model.activeDocument else {
            model.languageStatus = LanguageStatus()
            return
        }
        if active.documentLanguage == .csharp, active.fileURL != nil, allowed, listener != nil {
            model.languageStatus = status
        } else {
            var reason = "No language service is available for this document."
            if active.documentLanguage == .csharp {
                if !enabled { reason = "The C# plugin is disabled." }
                else if !trusted { reason = "Trust this workspace to use Roslyn." }
                else { reason = "Save this document to enable Roslyn." }
            } else if let plugin = active.documentLanguage.languagePlugin,
                      !plugins.isEnabled(plugin) {
                reason = "The \(plugin.displayName) plugin is disabled."
            }
            model.languageStatus = LanguageStatus(state: "local", detail: reason, language: active.documentLanguage.displayName)
        }
    }

    private func start() {
        let events = LanguageEvents(workspace: self)
        listener = events
        status = LanguageStatus(state: "loading", project: ((project ?? root) as NSString).lastPathComponent)
        do {
            let session = try CSharpSession.openProject(
                workspaceRoot: root, roslynDir: RoslynLspService.bundledRoslynDirectory,
                project: project, listener: events
            )
            self.session = session
            model?.setLspService(RoslynLspService(session: session, workspaceManaged: true))
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        status.state = "loadFailed"
        status.detail = String(describing: error)
        model?.languageStatus = status
    }

    func version(for path: String) -> Int? { versions[path]?.wire }

    func sync(_ document: WorkbenchDocument, force: Bool = false) {
        guard let session, document.documentLanguage == .csharp,
              let path = document.fileURL?.path, let text = document.editableText,
              force || versions[path]?.revision != document.recoveryRevision else { return }
        do {
            try session.syncDocument(path: path, text: text, version: Int64(nextVersion))
            versions[path] = (document.recoveryRevision, nextVersion)
            nextVersion += 1
            if model?.issues.contains(where: { $0.path == path && $0.source == "Roslyn" }) == true {
                replaceDiagnostics(path: path, with: [])
            }
        } catch { fail(error) }
    }

    func stop() {
        sourceActions.dismiss()
        listener = nil
        model?.setLspService(LocalLanguageService())
        if let closing = session {
            session = nil
            // Dropping the last handle joins the worker.
            Task.detached { withExtendedLifetime(closing) {} }
        }
        versions.removeAll()
        replaceDiagnostics(path: nil, with: [])
        model?.languageStatus = LanguageStatus()
    }

    func receive(_ sender: LanguageEvents, state: String, detail: String, attempt: UInt32, delay: UInt32) {
        guard listener === sender else { return }
        if state == "activity" {
            status.activity = WorkspaceActivity(rawValue: detail)
        } else {
            if state != "ready" { status.activity = nil }
            updateStatus(state: state, detail: detail, attempt: attempt, delay: delay)
        }
        if model?.activeDocument?.documentLanguage == .csharp, model?.activeDocument?.fileURL != nil {
            model?.languageStatus = status
        }
    }

    private func updateStatus(state: String, detail: String, attempt: UInt32, delay: UInt32) {
        status.state = state
        status.detail = state == "loadFailed" || (state == "failed" && attempt == 0) ? detail : ""
        status.attempt = Int(attempt)
        status.retryAt = delay > 0 ? Date().addingTimeInterval(Double(delay)) : nil
    }

    func receive(_ sender: LanguageEvents, path: String, version: Int64, items: [LanguageDiagnostic]) {
        guard listener === sender, versions[path]?.wire == Int(version) else { return }
        replaceDiagnostics(path: path, with: items.enumerated().map { index, item in
            WorkbenchDiagnostic(
                id: "roslyn-\(path)-\(version)-\(index)", code: item.code,
                message: item.message, fileName: (path as NSString).lastPathComponent,
                line: Int(item.startLine) + 1,
                severity: WorkbenchDiagnosticSeverity(rawValue: item.severity.lowercased()) ?? .info,
                source: "Roslyn", column: Int(item.startColumn) + 1,
                endLine: Int(item.endLine) + 1, endColumn: Int(item.endColumn) + 1, path: path
            )
        })
    }

    func replaceDiagnostics(path: String?, with reports: [WorkbenchDiagnostic]) {
        guard let model else { return }
        model.issues.removeAll { $0.source == "Roslyn" && (path == nil || $0.path == path) }
        model.issues.append(contentsOf: reports)
        if let id = model.selectedIssueId, !model.issues.contains(where: { $0.id == id }) {
            model.selectedIssueId = nil
        }
    }
}
