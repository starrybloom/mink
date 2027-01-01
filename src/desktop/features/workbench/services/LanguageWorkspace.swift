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
    private var usesTypeScriptBindings: Bool { typeScriptLaunchResolver == nil || typeScriptDocumentBinder != nil }
    private var foreignTypeScriptDemand: Set<String> = []
    private var typeScriptBindingProcesses: [String: LanguageServerSession] = [:]
    private var typeScriptDocumentStatuses: [String: LanguageStatus] = [:]
    private var typeScriptBindings: [String: TypeScriptDocumentSession] = [:]
    private var typeScriptBindingFailures: Set<String> = []
    private var typeScriptBindingTasks: [String: String] = [:]
    private let typeScriptAccess: CompanionDocumentAccess
    private let typeScriptPolicy: TypeScriptLaunchPolicy
    private var typeScriptStart: Task<Void, Never>?
    private var typeScriptStartingDocument: String?
    private var typeScriptGeneration = 0
    private var typeScriptResolved = false
    private var typeScriptTrusted = false
    private var typeScriptHadDemand = false
    private var hadTypeScriptDemandForRevocation = false
    private var typeScriptIntentEpoch: UInt64 = 0
    private var typeScriptReceiptRoot: String?
    private var typeScriptRevocation: TypeScriptRevocation?
    private var typeScriptDrain: Task<Void, Never>?
    private var typeScriptDrainFailed = false
    private var typeScriptDrainEpoch: UInt64 = 0
    private var typeScriptStopping = false
    private var typeScriptSource: TypeScriptToolSource?
    /// Synced documents keyed by canonical path identity so reports that spell
    /// a path through a symlink still match the open document's revision.
    private var versions: [String: (path: String, revision: Int, wire: Int)] = [:]
    /// Test hooks for deterministic companion provider status without touching
    /// the process `PATH`. Production uses the FFI probes directly.
    package typealias TypeScriptLaunch = @Sendable (String, any LanguageListener) throws -> MinkLsp.LanguageServerSession
    package var typeScriptDiagnosticReceivedForTesting: ((String, Int64, [LanguageDiagnostic]) -> Void)?
    package var typeScriptDocumentBinder: (@Sendable (LanguageServerSession, TypeScriptDocumentPermit, TypeScriptDocumentListener) throws -> TypeScriptDocumentSession)?
    package var typeScriptStartScheduledForTesting: (() -> Void)?
    package var typeScriptLaunchResolver: (@Sendable (Bool) -> (TypeScriptToolSource, TypeScriptLaunch)?)?
    package var typeScriptDrainFinishedForTesting: (() -> Void)?
    package var typeScriptRevocationWaiter: (@Sendable (TypeScriptRevocation) async throws -> Void)?
    package var typeScriptDrainFailedForTesting: Bool { typeScriptDrainFailed }
    package var typeScriptRevocationGenerationForTesting: UInt64? { typeScriptRevocation?.generation() }
    package var typeScriptDrainPendingForTesting: Bool { typeScriptRevocation != nil }
    package var typeScriptOpenStartedForTesting: (() -> Void)?
    package var typeScriptStartFinishedForTesting: (() -> Void)?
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
        typeScriptAccess = CompanionDocumentAccess(root: root)
        typeScriptPolicy = TypeScriptLaunchPolicy(workspaceRoot: root, trusted: false)
        project = selectedPath.flatMap {
            $0 != root && ["csproj", "sln", "slnx"].contains(($0 as NSString).pathExtension.lowercased()) ? $0 : nil
        }
    }

    func refresh() {
        guard let model else { return }
        typeScriptStopping = false
        let trusted = model.workspaceTools?.isTrusted == true && model.windowMode != .standalone
        let hadDemand = typeScriptHadDemand
        let demand = hasTypeScriptDemand
        if typeScriptTrusted != trusted || hadDemand != demand { typeScriptIntentEpoch += 1 }
        hadTypeScriptDemandForRevocation = hadDemand && !demand
        typeScriptHadDemand = demand
        if let receipt = typeScriptPolicy.setTrusted(trusted: trusted) {
            observeTypeScriptRevocation(receipt)
        } else if let receipt = typeScriptRevocation, typeScriptDrainEpoch != typeScriptIntentEpoch {
            observeTypeScriptRevocation(receipt)
        }
        if typeScriptTrusted != trusted {
            typeScriptTrusted = trusted
            model.onTypeScriptOwnerPolicyChange?()
            let pending = typeScriptStart != nil
            invalidateTypeScriptStart()
            if pending || (!trusted && typeScriptSource != .bundled) {
                stopCompanion(.typescript, clearDiagnostics: true)
            }
        }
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
            if family == .typescript, !containsTypeScriptDocument(document) { continue }
            if family == .typescript, let owner = model.typeScriptOwner(for: document.id), owner !== model {
                routeForeignTypeScript(document, owner: owner)
                continue
            }
            byFamily[family, default: []].append(document)
        }

        // Stop sessions whose workspace trust (for trust-gated servers like
        // SQL) or plugin was withdrawn. Built-in HTML/CSS and bundled native
        // Go `tsgo` stay active without trust. Other families and Roslyn are
        // never touched here.
        for family in Array(companions.keys) {
            let pluginEnabled = family.languagePlugin.map(plugins.isEnabled) ?? true
            let trustSatisfied = !family.requiresWorkspaceTrust || trusted
            if !trustSatisfied || !pluginEnabled || (family == .typescript && byFamily[family, default: []].isEmpty && foreignTypeScriptDemand.isEmpty) {
                stopCompanion(family, clearDiagnostics: true)
            }
        }

        if !hasTypeScriptDemand {
            if hadTypeScriptDemandForRevocation {
                observeTypeScriptRevocation(typeScriptPolicy.invalidate())
            }
            invalidateTypeScriptStart()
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
                if family == .typescript {
                    startTypeScriptIfNeeded(document: first, languageID: languageID)
                    continue
                }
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
                do {
            if typeScriptLaunchResolver != nil { try state.session?.closeDocument(path: entry.path) }
        }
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

    private func observeTypeScriptRevocation(_ receipt: TypeScriptRevocation) {
        let epoch = typeScriptIntentEpoch
        let generation = receipt.generation()
        let receiptRoot = receipt.workspaceRoot()
        guard !receiptRoot.isEmpty, typeScriptReceiptRoot == nil || typeScriptReceiptRoot == receiptRoot else { return }
        typeScriptReceiptRoot = receiptRoot
        if let current = typeScriptRevocation, current.generation() == generation,
           typeScriptDrainEpoch == epoch,
           typeScriptDrain != nil || typeScriptDrainFailed { return }
        typeScriptRevocation = receipt
        typeScriptDrainEpoch = epoch
        typeScriptDrain?.cancel()
        let policy = typeScriptPolicy
        let waiter = typeScriptRevocationWaiter
        let finished = typeScriptDrainFinishedForTesting
        typeScriptDrain = Task { [weak self] in
            defer { finished?() }
            let result = await Task.detached { () -> Result<Void, Error> in
                do {
                    if let waiter { try await waiter(receipt) }
                    else { try await receipt.waitForCompletion() }
                    return .success(())
                }
                catch { return .failure(error) }
            }.value
            guard !Task.isCancelled, let self,
                  self.model?.languageWorkspace === self,
                  self.typeScriptPolicy === policy,
                  self.typeScriptReceiptRoot == receiptRoot,
                  self.typeScriptIntentEpoch == epoch,
                  self.typeScriptRevocation?.generation() == generation else { return }
            self.typeScriptDrain = nil
            switch result {
            case .failure:
                self.typeScriptDrainFailed = true
                self.refreshActiveLanguageStatus(matching: .typescript)
            case .success:
                self.typeScriptDrainFailed = false
                self.typeScriptRevocation = nil
                self.typeScriptResolved = false
                guard !self.typeScriptStopping else { return }
                let wanted = self.model?.workspaceTools?.isTrusted == true
                    && self.model?.windowMode != .standalone
                if let next = policy.setTrusted(trusted: wanted) {
                    self.observeTypeScriptRevocation(next)
                } else {
                    self.refresh()
                    self.model?.onTypeScriptOwnerPolicyChange?()
                }
            }
        }
    }

    func retryTypeScriptRevocation() -> Bool {
        guard let receipt = typeScriptRevocation else { return false }
        if typeScriptDrain == nil {
            typeScriptDrainFailed = false
            observeTypeScriptRevocation(receipt)
        }
        return true
    }

    private func invalidateTypeScriptStart() {
        typeScriptGeneration += 1
        typeScriptStart?.cancel()
        typeScriptStart = nil
        typeScriptStartingDocument = nil
        typeScriptResolved = false
    }

    private func startTypeScriptIfNeeded(document: WorkbenchDocument, languageID: String, permitOverride: TypeScriptDocumentPermit? = nil) {
        let permit = permitOverride ?? model?.typeScriptDocumentPermits[document.id]
        guard permit != nil || typeScriptLaunchResolver != nil else { return }
        guard typeScriptRevocation == nil, !typeScriptDrainFailed,
              !typeScriptResolved, typeScriptStart == nil else { return }
        if companionBinaryProbe?(languageID) == false {
            typeScriptResolved = true
            return
        }
        let policy = typeScriptPolicy
        let generation = typeScriptGeneration
        let resolver = typeScriptLaunchResolver
        let trusted = typeScriptTrusted
        let finished = typeScriptStartFinishedForTesting
        typeScriptStartingDocument = permitOverride == nil ? document.id : nil
        typeScriptStartScheduledForTesting?()
        typeScriptStart = Task { [weak self] in
            defer { finished?() }
            let launch = await Task.detached { () -> (TypeScriptToolSource, TypeScriptLaunch)? in
                if let resolver { return resolver(trusted) }
                guard let permit, let selection = policy.resolve(document: permit) else { return nil }
                return (selection.source(), { @Sendable language, events in
                    try selection.open(language: language, listener: events)
                } as TypeScriptLaunch)
            }.value
            guard !Task.isCancelled, let self, self.typeScriptGeneration == generation,
                  self.hasTypeScriptDemand else { return }
            self.typeScriptResolved = true
            guard let launch else {
                self.typeScriptStart = nil
                self.refreshActiveLanguageStatus(matching: .typescript)
                return
            }
            let events = CompanionLanguageEvents(workspace: self, family: .typescript)
            let state = CompanionState(
                family: .typescript, events: events, session: nil,
                status: LanguageStatus(state: "loading", detail: "Starting tsgo…",
                    language: "TypeScript", providerName: "tsgo")
            )
            self.companions[.typescript] = state
            self.typeScriptSource = launch.0
            self.refreshActiveLanguageStatus(matching: .typescript)
            self.typeScriptOpenStartedForTesting?()
            let result = await Task.detached {
                Result { try launch.1(languageID, events) }
            }.value
            guard !Task.isCancelled, self.typeScriptGeneration == generation,
                  self.companions[.typescript] === state, self.hasTypeScriptDemand else {
                if case .success(let session) = result {
                    Task.detached { session.shutdown() }
                }
                return
            }
            self.typeScriptStart = nil
            switch result {
            case .success(let session):
                state.session = session
                self.refresh()
            case .failure:
                self.stopCompanion(.typescript, clearDiagnostics: true)
                self.typeScriptResolved = true
                self.updateLspService()
                self.refreshActiveLanguageStatus(matching: .typescript)
            }
        }
    }

    func releaseForeignDemand(_ bindingID: String) {
        guard foreignTypeScriptDemand.remove(bindingID) != nil else { return }
        refresh()
    }

    private func foreignProcess(document: WorkbenchDocument, permit: TypeScriptDocumentPermit) async -> LanguageServerSession? {
        guard let model, model.languageWorkspace === self,
              model.pluginPreferences.isEnabled(.typescript) else { return nil }
        foreignTypeScriptDemand.insert(permit.bindingId())
        refresh()
        if companions[.typescript]?.session == nil {
            typeScriptResolved = false
            startTypeScriptIfNeeded(document: document, languageID: document.documentLanguage.lspLanguageIdentifier,
                permitOverride: permit)
            await typeScriptStart?.value
        }
        guard self.model?.languageWorkspace === self,
              model.pluginPreferences.isEnabled(.typescript), typeScriptRevocation == nil else { return nil }
        return companions[.typescript]?.session
    }

    private func routeForeignTypeScript(_ document: WorkbenchDocument, owner: WorkbenchViewModel) {
        guard let permit = model?.typeScriptDocumentPermits[document.id],
              let destination = owner.languageWorkspace else { return }
        let bindingID = permit.bindingId()
        guard typeScriptBindings[document.id]?.bindingId() != bindingID,
              typeScriptBindingTasks[document.id] != bindingID else { return }
        typeScriptBindingTasks[document.id] = bindingID
        Task { [weak self, weak owner] in
            guard let self, let owner, self.model?.languageWorkspace === self,
                  self.model?.typeScriptOwner(for: document.id) === owner,
                  self.model?.typeScriptDocumentPermits[document.id]?.bindingId() == bindingID,
                  self.typeScriptBindingTasks[document.id] == bindingID else { return }
            // Install renewed demand before releasing the preceding binding's lease.
            destination.foreignTypeScriptDemand.insert(bindingID)
            self.model?.retainTypeScriptBorrowedDemand(for: document.id, bindingID: bindingID, owner: owner)
            let process = await destination.foreignProcess(document: document, permit: permit)
            guard owner.languageWorkspace === destination,
                  self.model?.languageWorkspace === self,
                  self.model?.typeScriptOwner(for: document.id) === owner,
                  self.model?.typeScriptDocumentPermits[document.id]?.bindingId() == bindingID,
                  self.typeScriptBindingTasks[document.id] == bindingID else {
                destination.releaseForeignDemand(bindingID)
                return
            }
            self.typeScriptBindingTasks[document.id] = nil
            guard let process else { return }
            self.bindTypeScript(document, process: process)
        }
    }

    private func bindTypeScript(_ document: WorkbenchDocument, process: LanguageServerSession) {
        guard let model, let permit = model.typeScriptDocumentPermits[document.id],
              let path = document.fileURL?.path, let text = document.editableText else { return }
        let bindingID = permit.bindingId()
        guard !typeScriptBindingFailures.contains(bindingID),
              typeScriptBindings[document.id]?.bindingId() != bindingID,
              typeScriptBindingTasks[document.id] != bindingID else { return }
        typeScriptBindingTasks[document.id] = bindingID
        typeScriptBindingProcesses[document.id] = process
        let contentRevision = document.recoveryRevision
        let wire = contentRevision + 1
        let binder = typeScriptDocumentBinder
        Task { [weak self] in
            let canonicalPath = await Task.detached { CompanionDocumentOwnership.canonicalPath(path) }.value
            guard let self, self.model?.languageWorkspace === self,
                  self.model?.typeScriptDocumentPermits[document.id]?.bindingId() == bindingID,
                  self.typeScriptBindingTasks[document.id] == bindingID else { return }
            guard let canonicalPath else {
                self.typeScriptBindingTasks[document.id] = nil
                self.typeScriptBindingFailures.insert(bindingID)
                self.refreshActiveLanguageStatus(matching: .typescript)
                return
            }
            // Capture both spellings before admission; never resolve authority when a callback arrives.
            let listener = BoundTypeScriptEvents(workspace: self, documentID: document.id,
                bindingID: bindingID, revision: contentRevision, processID: ObjectIdentifier(process),
                documentPath: path, canonicalPath: canonicalPath)
            let result = await Task.detached {
                Result {
                    let binding = try binder?(process, permit, listener)
                        ?? process.bindDocument(document: permit, listener: listener)
                    try binding.syncDocument(path: path, text: text, version: Int64(wire))
                    return binding
                }
            }.value
            guard self.model?.languageWorkspace === self,
                  self.typeScriptBindingProcesses[document.id] === process,
                  self.model?.typeScriptDocumentPermits[document.id]?.bindingId() == bindingID,
                  self.model?.documents[document.id]?.recoveryRevision == contentRevision,
                  self.typeScriptBindingTasks[document.id] == bindingID else {
                if case .success(let binding) = result {
                    Task.detached { try? binding.closeDocument(path: path) }
                }
                return
            }
            self.typeScriptBindingTasks[document.id] = nil
            guard case .success(let binding) = result else {
                self.typeScriptBindingFailures.insert(bindingID)
                self.typeScriptBindings[document.id] = nil
                self.refreshActiveLanguageStatus(matching: .typescript)
                return
            }
            self.typeScriptBindings[document.id] = binding
            self.typeScriptDocumentStatuses[document.id] = LanguageStatus(state: "ready", language: document.documentLanguage.displayName, providerName: "tsgo")
            if self.companions[.typescript]?.session === process {
                self.companions[.typescript]?.versions[self.versionKey(for: path)] =
                    (path: path, revision: contentRevision, wire: wire)
            }
            self.updateLspService(force: true)
            self.refreshActiveLanguageStatus(matching: .typescript)
        }
    }

    func receiveTypeScript(documentID: String, bindingID: String, revision: Int, processID: ObjectIdentifier,
        state: String? = nil, detail: String = "", path: String? = nil,
        version: Int64 = 0, items: [LanguageDiagnostic] = []) {
        guard model?.languageWorkspace === self,
              model?.typeScriptDocumentPermits[documentID]?.bindingId() == bindingID,
              let document = model?.documents[documentID], document.recoveryRevision == revision,
              typeScriptBindingProcesses[documentID].map(ObjectIdentifier.init) == processID else { return }
        if let state {
            if ["failed", "loadFailed", "closed"].contains(state) {
                typeScriptBindingFailures.insert(bindingID)
                typeScriptBindings[documentID] = nil
                companions[.typescript]?.versions.removeValue(forKey: versionKey(for: document.fileURL?.path ?? ""))
                updateLspService(force: true)
                refreshActiveLanguageStatus(matching: .typescript)
                return
            }
            typeScriptDocumentStatuses[documentID] = LanguageStatus(state: state == "ready" ? "ready" : "loading",
                detail: detail, language: document.documentLanguage.displayName, providerName: "tsgo")
            refreshActiveLanguageStatus(matching: .typescript)
        } else if let path, document.fileURL?.path == path,
                  version == Int64(revision + 1) {
            typeScriptDiagnosticReceivedForTesting?(bindingID, version, items)
            let reports = items.enumerated().map { index, item in
                WorkbenchDiagnostic(id: "typescript|\(bindingID)|\(index)", code: item.code, message: item.message,
                    fileName: document.fileName, line: Int(item.startLine) + 1,
                    severity: WorkbenchDiagnosticSeverity(rawValue: item.severity.lowercased()) ?? .info,
                    source: "TypeScript", column: Int(item.startColumn) + 1,
                    endLine: Int(item.endLine) + 1, endColumn: Int(item.endColumn) + 1, path: path, target: project)
            }
            replaceCompanionDiagnostics(family: .typescript, path: path, with: reports)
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
        if family == .typescript {
            let retiring = typeScriptBindingProcesses.filter { $0.value === state.session }.keys
            for id in retiring {
                typeScriptBindings[id] = nil
                typeScriptBindingProcesses[id] = nil
                typeScriptBindingTasks[id] = nil
                typeScriptDocumentStatuses[id] = nil
            }
            typeScriptBindingFailures.removeAll()
            typeScriptAccess.replace([:])
            invalidateTypeScriptStart()
            typeScriptSource = nil
        }
        if let closing = state.session {
            state.session = nil
            // Outstanding completion/reference handles must not keep the process alive.
            Task.detached { closing.shutdown() }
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
            Task.detached { closing.shutdown() }
        }
        refreshActiveLanguageStatus(matching: state.family)
    }

    private func containsTypeScriptDocument(_ document: WorkbenchDocument) -> Bool {
        let owner = model?.typeScriptOwner(for: document.id)
        let hasOtherOwner = owner != nil && owner !== model
        guard model?.languageWorkspace === self,
              model?.windowMode != .standalone || hasOtherOwner, document.editableText != nil,
              (model?.typeScriptOwner(for: document.id) ?? model)?.pluginPreferences.isEnabled(.typescript) == true,
              let path = document.fileURL?.path else { return false }
        return !path.isEmpty
    }

    private var hasTypeScriptDemand: Bool {
        guard let model, model.pluginPreferences.isEnabled(.typescript) else { return false }
        if !foreignTypeScriptDemand.isEmpty { return true }
        return model.openDocuments.contains { document in
            containsTypeScriptDocument(document)
                && (model.typeScriptOwner(for: document.id) == nil || model.typeScriptOwner(for: document.id) === model)
                && CompanionLanguageFamily.family(for: model.effectiveLanguage(for: document)) == .typescript
        }
    }

    private func companionBinaryAvailable(
        family: CompanionLanguageFamily,
        languageID: String
    ) -> Bool {
        // Built-in in-process providers need no external binary.
        if family.isInProcess { return true }
        if family == .typescript { return companions[.typescript] != nil }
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
        if languageID == "plaintext" || languageID.isEmpty {
            binaryAvailable = false
        } else if !pluginEnabled {
            binaryAvailable = false
        } else if family == .typescript, !hasTypeScriptDemand {
            binaryAvailable = false
        } else if let family {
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
        if CompanionLanguageFamily.family(for: language) == .typescript, let model,
           let owner = model.typeScriptOwner(for: document.id), owner !== model {
            if let binding = typeScriptBindings[document.id],
               model.typeScriptDocumentPermits[document.id]?.bindingId() == binding.bindingId() {
                return typeScriptDocumentStatuses[document.id] ?? LanguageStatus(state: "ready", language: language.displayName, providerName: "tsgo")
            }
            return LanguageStatus(state: "local", detail: "tsgo is unavailable for this document.", language: language.displayName, providerName: "tsgo", isCompanionUnavailable: true)
        }
        if CompanionLanguageFamily.family(for: language) == .typescript,
           let bindingID = model?.typeScriptDocumentPermits[document.id]?.bindingId(),
           typeScriptBindingFailures.contains(bindingID) {
            return LanguageStatus(state: "local", detail: "tsgo is unavailable for this document.",
                language: language.displayName, providerName: "tsgo", isCompanionUnavailable: true)
        }
        if document.fileURL != nil, CompanionLanguageFamily.family(for: language) == .typescript,
           plugins.isEnabled(.typescript), (!containsTypeScriptDocument(document) || (usesTypeScriptBindings
                && model?.typeScriptDocumentPermits[document.id] == nil)) {
            return LanguageStatus(state: "local", detail: "No verified owner is available for this document.",
                language: language.displayName, providerName: "tsgo", isCompanionUnavailable: true)
        }
        if document.fileURL == nil, CompanionLanguageFamily.family(for: language) == .typescript,
           plugins.isEnabled(.typescript) {
            return LanguageStatus(
                state: "local",
                detail: "Save this document to enable tsgo.",
                language: language.displayName
            )
        }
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
        let trusted = model.workspaceTools?.isTrusted == true && model.windowMode != .standalone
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
                workspaceRoot: root, roslynDir: RoslynLspService.runnableRoslynDirectory,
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
        let bindings = usesTypeScriptBindings ? [:] : (companions[.typescript]?.versions ?? [:])
        typeScriptAccess.replace(Dictionary(uniqueKeysWithValues: bindings.values.compactMap { binding in
            guard CompanionDocumentOwnership.contains(file: binding.path, root: root),
                  let canonical = CompanionDocumentOwnership.canonicalPath(binding.path) else { return nil }
            return (canonical, binding.wire)
        }))
        let activeCompanions = companions.filter { $0.value.session != nil }
        let signature = ServiceSignature(
            roslyn: session.map { ObjectIdentifier($0) },
            companions: Dictionary(
                uniqueKeysWithValues: activeCompanions.compactMap { family, state in
                    state.session.map { (family.rawValue, ObjectIdentifier($0)) }
                }
            )
        )
        guard force || signature != serviceSignature || !typeScriptBindings.isEmpty else { return }
        serviceSignature = signature
        if session == nil && activeCompanions.isEmpty && typeScriptBindings.isEmpty {
            model.setLspService(LocalLanguageService())
            return
        }
        var services: [String: any LspService] = [:]
        if let session {
            services["csharp"] = RoslynLspService(session: session, workspaceManaged: true)
        }
        for (family, state) in activeCompanions {
            guard let session = state.session else { continue }
            if family == .typescript, usesTypeScriptBindings { continue }
            var service = CompanionLspService(
                session: session,
                family: family,
                workspaceManaged: true
            )
            if family == .typescript { service.documentAccess = typeScriptAccess }
            for languageID in family.acceptedLanguageIDs {
                services[languageID] = service
            }
        }
        var documents: [String: any LspService] = [:]
        for (id, binding) in typeScriptBindings {
            guard let document = model.documents[id], let url = document.fileURL,
                  model.typeScriptDocumentPermits[id]?.bindingId() == binding.bindingId() else { continue }
            documents[url.absoluteString] = CompanionLspService(documentSession: binding, version: document.recoveryRevision + 1)
        }
        model.setLspService(MultiLanguageLspService(services: services, documents: documents))
    }

    // MARK: - Document sync

    func version(for path: String) -> Int? { versions[versionKey(for: path)]?.wire }

    func version(for path: String, language: DocumentLanguage) -> Int? {
        if language == .csharp { return version(for: path) }
        if CompanionLanguageFamily.family(for: language) == .typescript, usesTypeScriptBindings {
            guard let model, let document = model.openDocuments.first(where: { $0.fileURL?.path == path }),
                  let binding = typeScriptBindings[document.id],
                  model.typeScriptDocumentPermits[document.id]?.bindingId() == binding.bindingId() else { return nil }
            return document.recoveryRevision + 1
        }
        guard let family = CompanionLanguageFamily.family(for: language), let state = companions[family] else { return nil }
        return state.versions[versionKey(for: path)]?.wire
    }

    /// Returns the live session for `language` — Roslyn for C# and the
    /// family's `LanguageServerSession` for companion languages.
    func managedSession(for language: DocumentLanguage) -> (any ManagedLanguageSession)? {
        if language == .csharp { return session }
        if CompanionLanguageFamily.family(for: language) == .typescript, usesTypeScriptBindings {
            return typeScriptBindings.first { id, binding in
                model?.typeScriptDocumentPermits[id]?.bindingId() == binding.bindingId()
            }?.value
        }
        guard let family = CompanionLanguageFamily.family(for: language) else { return nil }
        return companions[family]?.session
    }

    func documentWillChangeLocation(_ document: WorkbenchDocument) {
        if typeScriptStartingDocument == document.id, typeScriptStart != nil {
            stopCompanion(.typescript, clearDiagnostics: true)
            invalidateTypeScriptStart()
        }
        guard CompanionLanguageFamily.family(for: document.documentLanguage) == .typescript,
              let path = document.fileURL?.path else { return }
        let retired = typeScriptBindings.removeValue(forKey: document.id)
        if let retired { Task.detached { try? retired.closeDocument(path: path) } }
        typeScriptBindingTasks.removeValue(forKey: document.id)
        typeScriptBindingProcesses.removeValue(forKey: document.id)
        typeScriptDocumentStatuses.removeValue(forKey: document.id)
        replaceCompanionDiagnostics(family: .typescript, path: path, with: [])
        guard let state = companions[.typescript] else { return }
        let key = versionKey(for: path)
        guard let entry = state.versions.removeValue(forKey: key) else { return }
        typeScriptAccess.replace(state.versions.mapValues { $0.wire })
        versionKeyCache.removeValue(forKey: path)
        replaceCompanionDiagnostics(family: .typescript, path: path, with: [])
        do {
            if typeScriptLaunchResolver != nil { try state.session?.closeDocument(path: entry.path) }
        }
        catch { state.status.detail = String(describing: error) }
    }

    func typeScriptPermitDidChange() {
        typeScriptResolved = false
        refresh()
    }

    func managedSession(for document: WorkbenchDocument) -> (any ManagedLanguageSession)? {
        let language = model?.effectiveLanguage(for: document) ?? document.documentLanguage
        if CompanionLanguageFamily.family(for: language) == .typescript {
            guard containsTypeScriptDocument(document) else { return nil }
        }
        if CompanionLanguageFamily.family(for: language) == .typescript, usesTypeScriptBindings {
            guard let binding = typeScriptBindings[document.id],
                  model?.typeScriptDocumentPermits[document.id]?.bindingId() == binding.bindingId() else { return nil }
            return binding
        }
        return managedSession(for: language)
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
        if CompanionLanguageFamily.family(for: language) == .typescript,
           !containsTypeScriptDocument(document) { return }
        if language == .csharp {
            syncCSharp(document, path: path, text: text, force: force)
            return
        }
        guard let family = CompanionLanguageFamily.family(for: language),
              let state = companions[family], let session = state.session else { return }
        if family == .typescript, usesTypeScriptBindings {
            bindTypeScript(document, process: session)
            return
        }
        let key = versionKey(for: path)
        guard force || state.versions[key]?.revision != document.recoveryRevision else { return }
        do {
            try session.syncDocument(path: path, text: text, version: Int64(state.nextVersion))
            state.versions[key] = (path: path, revision: document.recoveryRevision, wire: state.nextVersion)
            state.nextVersion += 1
            if family == .typescript {
                typeScriptAccess.replace(state.versions.mapValues { $0.wire })
            }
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
        typeScriptStopping = true
        typeScriptIntentEpoch += 1
        typeScriptHadDemand = false
        let invalidation = typeScriptPolicy.invalidate()
        observeTypeScriptRevocation(typeScriptPolicy.setTrusted(trusted: false) ?? invalidation)
        typeScriptTrusted = false
        invalidateTypeScriptStart()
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
            if family == .typescript {
                stopCompanion(family, clearDiagnostics: true)
                typeScriptResolved = true
                updateLspService()
                refreshActiveLanguageStatus(matching: family)
                return
            }
            companion.status.state = state
            companion.status.detail = detail
            companion.status.isCompanionUnavailable = true
            if let closing = companion.session {
                companion.session = nil
                Task.detached { closing.shutdown() }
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
        items: [LanguageDiagnostic],
        authorizedBinding: Bool = false
    ) {
        if family == .typescript, usesTypeScriptBindings, !authorizedBinding { return }
        guard let companion = companions[family], companion.events === sender else { return }
        if family == .typescript, !authorizedBinding,
           !typeScriptAccess.allows(path: path, version: version == 0 ? nil : Int(version)) { return }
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
