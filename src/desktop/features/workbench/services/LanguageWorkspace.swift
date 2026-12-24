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

    /// One lazily started companion session kept warm for the workspace visit.
    private final class CompanionState {
        let family: CompanionLanguageFamily
        let events: CompanionLanguageEvents
        var session: MinkLsp.LanguageServerSession?
        var status: LanguageStatus
        var versions: [String: (path: String, revision: Int, wire: Int)] = [:]
        var nextVersion = 1

        init(
            family: CompanionLanguageFamily,
            events: CompanionLanguageEvents,
            session: MinkLsp.LanguageServerSession?,
            status: LanguageStatus
        ) {
            self.family = family
            self.events = events
            self.session = session
            self.status = status
        }
    }

    @ObservationIgnored private var companions: [CompanionLanguageFamily: CompanionState] = [:]
    @ObservationIgnored private var binaryAvailabilityCache: [String: Bool] = [:]
    @ObservationIgnored private var providerNameCache: [String: String] = [:]

    private struct ServiceSignature: Equatable {
        var roslyn: ObjectIdentifier?
        var companions: [String: ObjectIdentifier]
    }

    @ObservationIgnored private var serviceSignature: ServiceSignature?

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
            model.effectiveLanguage(for: $0) == .csharp && $0.fileURL != nil && $0.editableText != nil
        }
        if !allowed || (project == nil && documents.isEmpty) {
            if listener != nil { stopRoslyn() }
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
        refreshCompanions(model: model, trusted: trusted, plugins: plugins)
        updateLspService()
        guard let active = model.activeDocument else {
            model.languageStatus = LanguageStatus()
            return
        }
        let activeLanguage = model.effectiveLanguage(for: active)
        if activeLanguage == .csharp, active.fileURL != nil, allowed, listener != nil {
            model.languageStatus = status
        } else if activeLanguage != .csharp {
            model.languageStatus = companionStatus(
                for: active,
                language: activeLanguage,
                trusted: trusted,
                plugins: plugins
            )
        } else {
            var reason = "No language service is available for this document."
            if !enabled { reason = "The C# plugin is disabled." }
            else if !trusted { reason = "Trust this workspace to use Roslyn." }
            else { reason = "Save this document to enable Roslyn." }
            model.languageStatus = LanguageStatus(
                state: "local",
                detail: reason,
                language: activeLanguage.displayName,
                requiresWorkspaceTrust: enabled && !trusted
            )
        }
    }

    // MARK: - Companion sessions

    private func refreshCompanions(
        model: WorkbenchViewModel,
        trusted: Bool,
        plugins: LanguagePluginPreferencesStore
    ) {
        var byFamily: [CompanionLanguageFamily: [WorkbenchDocument]] = [:]
        for document in model.openDocuments where document.fileURL != nil && document.editableText != nil {
            let language = model.effectiveLanguage(for: document)
            guard let family = CompanionLanguageFamily.family(for: language) else { continue }
            byFamily[family, default: []].append(document)
        }

        // Stop sessions whose workspace trust (for trust-gated servers like
        // SQL) or plugin was withdrawn. Built-in HTML/CSS and bundled native
        // Go `tsgo` stay active without trust. Other families and Roslyn are
        // never touched here.
        for family in Array(companions.keys) {
            let pluginEnabled = family.languagePlugin.map(plugins.isEnabled) ?? true
            let trustSatisfied = !family.requiresWorkspaceTrust || trusted
            if !trustSatisfied || !pluginEnabled {
                stopCompanion(family, clearDiagnostics: true)
            }
        }

        for family in CompanionLanguageFamily.allCases {
            let pluginEnabled = family.languagePlugin.map(plugins.isEnabled) ?? true
            let trustSatisfied = !family.requiresWorkspaceTrust || trusted
            guard trustSatisfied, pluginEnabled else { continue }
            let familyDocuments = byFamily[family] ?? []
            if companions[family] == nil {
                // Lazy start: only a saved, editable document opens a session.
                guard let first = familyDocuments.first else { continue }
                let languageID = model.effectiveLanguage(for: first).lspLanguageIdentifier
                let provider = resolveProvider(
                    family: family,
                    languageID: languageID,
                    trusted: trusted,
                    plugins: plugins
                )
                guard provider.provider.state == .active else { continue }
                startCompanion(family: family, document: first)
            }
            guard let state = companions[family] else { continue }
            let desiredPaths = Set(familyDocuments.compactMap { document in
                document.fileURL.map { versionKey(for: $0.path) }
            })
            let closedKeys = state.versions.keys.filter { !desiredPaths.contains($0) }
            for key in closedKeys {
                guard let entry = state.versions[key] else { continue }
                do { try state.session?.closeDocument(path: entry.path) }
                catch { markCompanionFailed(state, error: error) }
                state.versions[key] = nil
                versionKeyCache.removeValue(forKey: entry.path)
                replaceCompanionDiagnostics(family: family, path: entry.path, with: [])
            }
            for document in familyDocuments { sync(document) }
        }
    }

    private func cachedProviderName(
        for family: CompanionLanguageFamily,
        filePath: String?
    ) -> String {
        switch family {
        case .html: return "Built-in"
        case .css: return "Biome"
        case .typescript: return "tsgo"
        case .sql:
            let key = "\(family.rawValue)|\(filePath ?? "")"
            if let cached = providerNameCache[key] { return cached }
            let resolved = CompanionLspService.providerName(
                for: .sql,
                workspaceRoot: root,
                filePath: filePath,
                toolsDirectory: CompanionLspService.bundledCompanionToolsDirectory
            )
            providerNameCache[key] = resolved
            return resolved
        }
    }

    private func startCompanion(family: CompanionLanguageFamily, document: WorkbenchDocument) {
        let events = CompanionLanguageEvents(workspace: self, family: family)
        let providerName = cachedProviderName(for: family, filePath: document.fileURL?.path)
        let projectName = ((project ?? root) as NSString).lastPathComponent
        let initialStatus = LanguageStatus(
            state: family.isInProcess ? "ready" : "loading",
            detail: family.isInProcess ? "" : "Starting \(providerName)…",
            project: projectName,
            language: family.displayLanguage.displayName,
            providerName: providerName
        )
        let state = CompanionState(
            family: family,
            events: events,
            session: nil,
            status: initialStatus
        )
        companions[family] = state
        do {
            let session = try MinkLsp.LanguageServerSession.open(
                language: family.sessionLanguage(for: document),
                workspaceRoot: root,
                filePath: document.fileURL?.path,
                toolsDir: CompanionLspService.bundledCompanionToolsDirectory,
                listener: events
            )
            state.session = session
        } catch {
            markCompanionFailed(state, error: error)
        }
    }

    private func stopCompanion(
        _ family: CompanionLanguageFamily,
        clearDiagnostics: Bool
    ) {
        guard let state = companions.removeValue(forKey: family) else { return }
        if let closing = state.session {
            state.session = nil
            // Dropping the last handle joins the worker/process.
            Task.detached { withExtendedLifetime(closing) {} }
        }
        if clearDiagnostics {
            replaceCompanionDiagnostics(family: family, path: nil, with: [])
        }
        if let model, let active = model.activeDocument,
           CompanionLanguageFamily.family(for: active.documentLanguage) == family {
            model.completionController.dismiss()
            model.quickInfoController.dismiss()
            sourceActions.dismiss()
        }
    }

    private func markCompanionFailed(_ state: CompanionState, error: Error) {
        state.status.state = "failed"
        state.status.detail = String(describing: error)
        state.status.isCompanionUnavailable = true
        if let closing = state.session {
            state.session = nil
            Task.detached { withExtendedLifetime(closing) {} }
        }
        refreshActiveLanguageStatus(matching: state.family)
    }

    private func companionBinaryAvailable(
        family: CompanionLanguageFamily,
        languageID: String
    ) -> Bool {
        // Built-in in-process providers need no external binary.
        if family.isInProcess { return true }
        if let companionBinaryProbe { return companionBinaryProbe(languageID) }
        if let cached = binaryAvailabilityCache[languageID] { return cached }
        let available = MinkLsp.companionToolAvailable(
            language: languageID,
            workspaceRoot: root,
            toolsDir: CompanionLspService.bundledCompanionToolsDirectory
        )
        binaryAvailabilityCache[languageID] = available
        return available
    }

    private func resolveProvider(
        family: CompanionLanguageFamily?,
        languageID: String,
        trusted: Bool,
        plugins: LanguagePluginPreferencesStore
    ) -> (
        provider: CompanionProviderStatus,
        pluginEnabled: Bool,
        binaryAvailable: Bool
    ) {
        let pluginEnabled: Bool
        if let family {
            pluginEnabled = family.languagePlugin.map(plugins.isEnabled) ?? true
        } else {
            pluginEnabled = DocumentLanguage.languagePlugin(forLSPIdentifier: languageID)
                .map(plugins.isEnabled) ?? true
        }
        let binaryAvailable: Bool
        if let family {
            binaryAvailable = companionBinaryAvailable(family: family, languageID: languageID)
        } else {
            binaryAvailable = companionBinaryProbe?(languageID)
                ?? MinkPlugins.companionBinaryAvailableIn(
                    language: languageID,
                    toolsDir: CompanionLspService.bundledCompanionToolsDirectory
                )
        }
        let provider = companionStatusResolver?(languageID, pluginEnabled, trusted, binaryAvailable)
            ?? MinkPlugins.companionProviderStatus(
                language: languageID,
                enabled: pluginEnabled,
                trusted: trusted,
                binaryAvailable: binaryAvailable
            )
        return (provider, pluginEnabled, binaryAvailable)
    }

    // MARK: - Companion status

    /// Resolves the active companion document's provider status without ever
    /// touching Roslyn. Passive, disabled, untrusted and local-only languages
    /// keep the existing local-highlighting fallback.
    private func companionStatus(
        for document: WorkbenchDocument,
        language: DocumentLanguage,
        trusted: Bool,
        plugins: LanguagePluginPreferencesStore
    ) -> LanguageStatus {
        let languageID = language.lspLanguageIdentifier
        let family = CompanionLanguageFamily.family(for: language)
        let resolved = resolveProvider(
            family: family,
            languageID: languageID,
            trusted: trusted,
            plugins: plugins
        )
        let provider = resolved.provider
        let providerName = family.map {
            cachedProviderName(for: $0, filePath: document.fileURL?.path)
        } ?? provider.providerName
        let projectName = ((project ?? root) as NSString).lastPathComponent
        switch provider.state {
        case .unavailable:
            return LanguageStatus(
                state: "local",
                detail: provider.reason,
                project: projectName,
                language: language.displayName,
                providerName: providerName,
                activeCapabilities: provider.activeCapabilities,
                unavailableCapabilities: provider.unavailableCapabilities,
                isCompanionUnavailable: true
            )
        case .active:
            if let family, let state = companions[family] {
                let live = state.status.state
                if live == "failed" || live == "loadFailed" {
                    let detail = state.status.detail.isEmpty ? provider.reason : state.status.detail
                    return LanguageStatus(
                        state: "failed",
                        detail: detail,
                        project: projectName,
                        language: language.displayName,
                        providerName: providerName,
                        activeCapabilities: ["Local syntax highlighting"],
                        unavailableCapabilities: provider.unavailableCapabilities,
                        isCompanionUnavailable: true
                    )
                }
                if live == "loading" || live == "closed" {
                    let detail = state.status.detail.isEmpty
                        ? "Starting \(providerName)…"
                        : state.status.detail
                    return LanguageStatus(
                        state: "loading",
                        detail: detail,
                        project: projectName,
                        language: language.displayName,
                        providerName: providerName,
                        activeCapabilities: ["Local syntax highlighting"],
                        unavailableCapabilities: provider.unavailableCapabilities,
                        isCompanionUnavailable: false
                    )
                }
            }
            return LanguageStatus(
                state: "ready",
                detail: provider.reason,
                project: projectName,
                language: language.displayName,
                providerName: providerName,
                activeCapabilities: provider.activeCapabilities,
                unavailableCapabilities: [],
                isCompanionUnavailable: false
            )
        case .untrusted:
            return LanguageStatus(
                state: "local",
                detail: "Trust this workspace to use \(providerName).",
                language: language.displayName,
                isCompanionUnavailable: false,
                requiresWorkspaceTrust: true
            )
        case .disabled, .localOnly:
            var reason = "No language service is available for this document."
            if let plugin = document.documentLanguage.languagePlugin ?? language.languagePlugin ?? family?.languagePlugin,
               !plugins.isEnabled(plugin) {
                reason = "The \(plugin.displayName) plugin is disabled."
            }
            return LanguageStatus(
                state: "local",
                detail: reason,
                language: language.displayName
            )
        }
    }

    private func refreshActiveLanguageStatus(matching family: CompanionLanguageFamily? = nil) {
        guard let model, let active = model.activeDocument else { return }
        let activeLanguage = model.effectiveLanguage(for: active)
        guard activeLanguage != .csharp else { return }
        if let family, CompanionLanguageFamily.family(for: activeLanguage) != family {
            return
        }
        let trusted = model.workspaceTools?.isTrusted == true
        model.languageStatus = companionStatus(
            for: active,
            language: activeLanguage,
            trusted: trusted,
            plugins: model.pluginPreferences
        )
    }

    // MARK: - Roslyn lifecycle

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
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        status.state = "loadFailed"
        status.detail = String(describing: error)
        model?.languageStatus = status
    }

    private func stopRoslyn() {
        model?.codeLensController.dismiss()
        sourceActions.dismiss()
        listener = nil
        if let closing = session {
            session = nil
            // Dropping the last handle joins the worker.
            Task.detached { withExtendedLifetime(closing) {} }
        }
        versions.removeAll()
        replaceDiagnostics(path: nil, with: [])
        status = LanguageStatus()
    }

    private func updateLspService(force: Bool = false) {
        guard let model else { return }
        let activeCompanions = companions.filter { $0.value.session != nil }
        let signature = ServiceSignature(
            roslyn: session.map { ObjectIdentifier($0) },
            companions: Dictionary(
                uniqueKeysWithValues: activeCompanions.compactMap { family, state in
                    state.session.map { (family.rawValue, ObjectIdentifier($0)) }
                }
            )
        )
        guard force || signature != serviceSignature else { return }
        serviceSignature = signature
        if session == nil && activeCompanions.isEmpty {
            model.setLspService(LocalLanguageService())
            return
        }
        var services: [String: any LspService] = [:]
        if let session {
            services["csharp"] = RoslynLspService(session: session, workspaceManaged: true)
        }
        for (family, state) in activeCompanions {
            guard let session = state.session else { continue }
            let service = CompanionLspService(
                session: session,
                family: family,
                workspaceManaged: true
            )
            for languageID in family.acceptedLanguageIDs {
                services[languageID] = service
            }
        }
        model.setLspService(MultiLanguageLspService(services: services))
    }

    // MARK: - Document sync

    func version(for path: String) -> Int? { versions[versionKey(for: path)]?.wire }

    func version(for path: String, language: DocumentLanguage) -> Int? {
        if language == .csharp { return version(for: path) }
        guard let family = CompanionLanguageFamily.family(for: language),
              let state = companions[family] else { return nil }
        return state.versions[versionKey(for: path)]?.wire
    }

    /// Returns the live session for `language` — Roslyn for C# and the
    /// family's `LanguageServerSession` for companion languages.
    func managedSession(for language: DocumentLanguage) -> (any ManagedLanguageSession)? {
        if language == .csharp { return session }
        guard let family = CompanionLanguageFamily.family(for: language) else { return nil }
        return companions[family]?.session
    }

    package func companionEventsForTesting(family: CompanionLanguageFamily) -> CompanionLanguageEvents? {
        companions[family]?.events
    }

    private func versionKey(for path: String) -> String {
        if let cached = versionKeyCache[path] { return cached }
        let key = DiagnosticTargetIdentity.canonicalPath(path)
        versionKeyCache[path] = key
        return key
    }

    func sync(_ document: WorkbenchDocument, force: Bool = false) {
        guard let path = document.fileURL?.path, let text = document.editableText else { return }
        let language = model?.effectiveLanguage(for: document) ?? document.documentLanguage
        if language == .csharp {
            syncCSharp(document, path: path, text: text, force: force)
            return
        }
        guard let family = CompanionLanguageFamily.family(for: language),
              let state = companions[family], let session = state.session else { return }
        let key = versionKey(for: path)
        guard force || state.versions[key]?.revision != document.recoveryRevision else { return }
        do {
            try session.syncDocument(path: path, text: text, version: Int64(state.nextVersion))
            state.versions[key] = (path: path, revision: document.recoveryRevision, wire: state.nextVersion)
            state.nextVersion += 1
            // The new revision supersedes any report for the previous text.
            replaceCompanionDiagnostics(family: family, path: path, with: [])
        } catch {
            markCompanionFailed(state, error: error)
        }
    }

    private func syncCSharp(
        _ document: WorkbenchDocument,
        path: String,
        text: String,
        force: Bool
    ) {
        guard let session else { return }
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
        stopRoslyn()
        for family in Array(companions.keys) {
            stopCompanion(family, clearDiagnostics: true)
        }
        companions.removeAll()
        binaryAvailabilityCache.removeAll()
        providerNameCache.removeAll()
        versions.removeAll()
        versionKeyCache.removeAll()
        updateLspService(force: true)
        sourceActions.dismiss()
        model?.languageStatus = LanguageStatus()
    }

    // MARK: - Roslyn listener callbacks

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

    // MARK: - Companion listener callbacks

    func receiveCompanion(
        _ sender: CompanionLanguageEvents,
        family: CompanionLanguageFamily,
        state: String,
        detail: String,
        attempt: UInt32,
        delay: UInt32
    ) {
        guard let companion = companions[family], companion.events === sender else { return }
        switch state {
        case "ready":
            companion.status.state = "ready"
            companion.status.detail = detail
        case "loading", "restarting":
            companion.status.state = "loading"
            companion.status.detail = detail
        case "failed", "loadFailed":
            companion.status.state = state
            companion.status.detail = detail
            companion.status.isCompanionUnavailable = true
            if let closing = companion.session {
                companion.session = nil
                Task.detached { withExtendedLifetime(closing) {} }
            }
            updateLspService()
        case "closed", "activity":
            return
        default:
            companion.status.detail = detail
        }
        refreshActiveLanguageStatus(matching: family)
    }

    func receiveCompanion(
        _ sender: CompanionLanguageEvents,
        family: CompanionLanguageFamily,
        path: String,
        version: Int64,
        items: [LanguageDiagnostic]
    ) {
        guard let companion = companions[family], companion.events === sender else { return }
        let key = versionKey(for: path)
        guard let entry = companion.versions[key] else { return }
        if version != 0, entry.wire != Int(version) { return }
        let reports = items.enumerated().map { index, item in
            WorkbenchDiagnostic(
                id: "lsp|\(family.rawValue)|\(path)|\(version)|\(index)",
                code: item.code,
                message: item.message,
                fileName: (path as NSString).lastPathComponent,
                line: Int(item.startLine) + 1,
                severity: WorkbenchDiagnosticSeverity(rawValue: item.severity.lowercased()) ?? .info,
                source: family.sourceName,
                column: Int(item.startColumn) + 1,
                endLine: Int(item.endLine) + 1,
                endColumn: Int(item.endColumn) + 1,
                path: path,
                target: project
            )
        }
        replaceCompanionDiagnostics(family: family, path: path, with: reports)
    }

    func replaceDiagnostics(path: String?, with reports: [WorkbenchDiagnostic]) {
        model?.replaceDiagnosticReport(source: "Roslyn", path: path, with: reports)
    }

    func replaceCompanionDiagnostics(
        family: CompanionLanguageFamily,
        path: String?,
        with reports: [WorkbenchDiagnostic]
    ) {
        model?.replaceDiagnosticReport(
            source: family.sourceName,
            path: path,
            with: reports
        )
    }
}

private extension DocumentLanguage {
    static func languagePlugin(forLSPIdentifier identifier: String) -> LanguagePluginID? {
        LanguagePluginID.plugin(forLanguageIdentifier: identifier)
    }
}
