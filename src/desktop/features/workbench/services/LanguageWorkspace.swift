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
    /// Synced documents keyed by canonical path identity so reports that spell
    /// a path through a symlink still match the open document's revision.
    private var versions: [String: (path: String, revision: Int, wire: Int)] = [:]
    /// Test hooks for deterministic companion provider status without touching
    /// the process `PATH`. Production uses the FFI probes directly.
    package var companionBinaryProbe: ((String) -> Bool)?
    package var companionStatusResolver: ((String, Bool, Bool, Bool) -> CompanionProviderStatus)?
    private var versionKeyCache: [String: String] = [:]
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
            let paths = Set(documents.compactMap { document in
                document.fileURL.map { versionKey(for: $0.path) }
            })
            let closedKeys = versions.keys.filter { !paths.contains($0) }
            for key in closedKeys {
                guard let entry = versions[key] else { continue }
                do { try session?.closeDocument(path: entry.path) }
                catch { fail(error); break }
                versions[key] = nil
                versionKeyCache.removeValue(forKey: entry.path)
                replaceDiagnostics(path: entry.path, with: [])
            }
            if !closedKeys.isEmpty { model.codeLensController.workspaceDidChange() }
            for document in documents { sync(document) }
        }
        guard let active = model.activeDocument else {
            model.languageStatus = LanguageStatus()
            return
        }
        if active.documentLanguage == .csharp, active.fileURL != nil, allowed, listener != nil {
            model.languageStatus = status
        } else if active.documentLanguage != .csharp {
            model.languageStatus = companionStatus(
                for: active,
                trusted: trusted,
                plugins: plugins
            )
        } else {
            var reason = "No language service is available for this document."
            if !enabled { reason = "The C# plugin is disabled." }
            else if !trusted { reason = "Trust this workspace to use Roslyn." }
            else { reason = "Save this document to enable Roslyn." }
            model.languageStatus = LanguageStatus(state: "local", detail: reason, language: active.documentLanguage.displayName)
        }
    }

    /// Resolves the active companion document's provider status without ever
    /// touching Roslyn. Passive, disabled, untrusted and local-only languages
    /// keep the existing local-highlighting fallback.
    private func companionStatus(
        for document: WorkbenchDocument,
        trusted: Bool,
        plugins: LanguagePluginPreferencesStore
    ) -> LanguageStatus {
        let languageID = document.documentLanguage.lspLanguageIdentifier
        let language = document.documentLanguage
        let pluginEnabled = language.languagePlugin.map { plugins.isEnabled($0) } ?? true
        let binaryAvailable = companionBinaryProbe?(languageID)
            ?? MinkPlugins.companionBinaryAvailable(language: languageID)
        let provider = companionStatusResolver?(languageID, pluginEnabled, trusted, binaryAvailable)
            ?? MinkPlugins.companionProviderStatus(
                language: languageID,
                enabled: pluginEnabled,
                trusted: trusted,
                binaryAvailable: binaryAvailable
            )
        let projectName = ((project ?? root) as NSString).lastPathComponent
        switch provider.state {
        case .unavailable:
            return LanguageStatus(
                state: "local",
                detail: provider.reason,
                project: projectName,
                language: language.displayName,
                providerName: provider.providerName,
                activeCapabilities: provider.activeCapabilities,
                unavailableCapabilities: provider.unavailableCapabilities,
                isCompanionUnavailable: true
            )
        case .active:
            return LanguageStatus(
                state: "ready",
                detail: provider.reason,
                project: projectName,
                language: language.displayName,
                providerName: provider.providerName,
                activeCapabilities: provider.activeCapabilities,
                unavailableCapabilities: [],
                isCompanionUnavailable: false
            )
        case .disabled, .untrusted, .localOnly:
            var reason = "No language service is available for this document."
            if let plugin = language.languagePlugin, !plugins.isEnabled(plugin) {
                reason = "The \(plugin.displayName) plugin is disabled."
            }
            return LanguageStatus(
                state: "local",
                detail: reason,
                language: language.displayName
            )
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

    func version(for path: String) -> Int? { versions[versionKey(for: path)]?.wire }

    private func versionKey(for path: String) -> String {
        if let cached = versionKeyCache[path] { return cached }
        let key = DiagnosticTargetIdentity.canonicalPath(path)
        versionKeyCache[path] = key
        return key
    }

    func sync(_ document: WorkbenchDocument, force: Bool = false) {
        guard let session, document.documentLanguage == .csharp,
              let path = document.fileURL?.path, let text = document.editableText else { return }
        let key = versionKey(for: path)
        guard force || versions[key]?.revision != document.recoveryRevision else { return }
        do {
            try session.syncDocument(path: path, text: text, version: Int64(nextVersion))
            if versions[key] != nil || document.isDirty {
                model?.codeLensController.workspaceDidChange()
            }
            versions[key] = (path: path, revision: document.recoveryRevision, wire: nextVersion)
            nextVersion += 1
            // The new revision supersedes any report for the previous text.
            replaceDiagnostics(path: path, with: [])
        } catch { fail(error) }
    }

    func stop() {
        model?.codeLensController.dismiss()
        sourceActions.dismiss()
        listener = nil
        model?.setLspService(LocalLanguageService())
        if let closing = session {
            session = nil
            // Dropping the last handle joins the worker.
            Task.detached { withExtendedLifetime(closing) {} }
        }
        versions.removeAll()
        versionKeyCache.removeAll()
        replaceDiagnostics(path: nil, with: [])
        model?.languageStatus = LanguageStatus()
    }

    func receive(_ sender: LanguageEvents, state: String, detail: String, attempt: UInt32, delay: UInt32) {
        guard listener === sender else { return }
        if state == "activity" {
            status.activity = WorkspaceActivity(rawValue: detail)
        } else {
            if state != "ready" { status.activity = nil }
            if state == "ready", status.state != "ready" { model?.codeLensController.workspaceDidChange() }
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
        guard listener === sender,
              let entry = versions[versionKeyCache[path] ?? DiagnosticTargetIdentity.canonicalPath(path)],
              entry.wire == Int(version) else { return }
        replaceDiagnostics(path: path, with: items.enumerated().map { index, item in
            WorkbenchDiagnostic(
                id: "roslyn-\(path)-\(version)-\(index)", code: item.code,
                message: item.message, fileName: (path as NSString).lastPathComponent,
                line: Int(item.startLine) + 1,
                severity: WorkbenchDiagnosticSeverity(rawValue: item.severity.lowercased()) ?? .info,
                source: "Roslyn", column: Int(item.startColumn) + 1,
                endLine: Int(item.endLine) + 1, endColumn: Int(item.endColumn) + 1, path: path,
                target: project
            )
        })
    }

    func replaceDiagnostics(path: String?, with reports: [WorkbenchDiagnostic]) {
        model?.replaceDiagnosticReport(source: "Roslyn", path: path, with: reports)
    }
}
