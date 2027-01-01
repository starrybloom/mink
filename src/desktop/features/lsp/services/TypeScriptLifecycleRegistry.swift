import Foundation
import MinkLsp

/// Scene accounting is independent of tools, preferences and running servers.
@MainActor public final class TypeScriptLifecycleRegistry {
    public struct Revision: Equatable, Sendable {
        public let window: UUID
        public let operation: UUID
        public let value: UInt64
    }
    public struct Owner: Equatable, Sendable {
        public let window: UUID
        public let incarnation: UUID
        public let root: String
    }
    public struct Entry: Sendable {
        public let incarnation: String
        public let root: String?
    }
    public struct View: Equatable, Sendable {
        public let id: UUID
        public let documentIncarnation: UUID
        public let window: UUID
        public let revision: UInt64
        public let rosterEpoch: UInt64
    }
    private struct ViewKey: Hashable { let window: UUID; let tab: String }
    private var views: [ViewKey: View] = [:]
    public var routingEpoch: UInt64?
    public var onRoutingInvalidated: [UUID: @MainActor () -> Void] = [:]
    public var onRoutingReady: [UUID: @MainActor () -> Void] = [:]
    private var authorityRevisions: [UUID: UInt64] = [:]
    private var nextViewRevision: UInt64 = 0
    private final class ModelReference {
        weak var model: WorkbenchViewModel?
        init(_ model: WorkbenchViewModel) { self.model = model }
    }
    private var models: [UUID: ModelReference] = [:]
    private var viewOwners: [UUID: UUID] = [:]

    public func registerModel(_ model: WorkbenchViewModel, window: UUID) { models[window] = ModelReference(model) }
    public func ownerModel(for view: View) -> WorkbenchViewModel? {
        guard isCurrent(view), let owner = viewOwners[view.id] else { return nil }
        return models[owner]?.model
    }
    public var onOwnerPolicyChanged: [UUID: @MainActor (Set<String>) -> Void] = [:]
    public func policyChanged(window: UUID) {
        var impacted: [UUID: Set<String>] = [:]
        for (key, view) in views where viewOwners[view.id] == window {
            impacted[key.window, default: []].insert(key.tab)
        }
        for (source, tabs) in impacted { onOwnerPolicyChanged[source]?(tabs) }
    }

    private struct Slot {
        var incarnation = UUID()
        var root: String?
        var accounted = false
        var pending: Revision?
        var committed: Revision?
    }
    private var slots: [UUID: Slot] = [:]
    public var onChange: (@MainActor (TypeScriptLifecycleRegistry) -> Void)?
    public private(set) var epoch: UInt64 = 0 { didSet { onChange?(self) } }
    public var entries: [Entry] {
        slots.values.map { Entry(incarnation: $0.incarnation.uuidString, root: $0.root) }
    }
    public var isComplete: Bool { slots.values.allSatisfy { $0.accounted && $0.pending == nil } }
    public var owners: [Owner] {
        slots.compactMap { window, slot in
            slot.root.map { Owner(window: window, incarnation: slot.incarnation, root: $0) }
        }
    }

    public init() {}

    public func reserveWindow() -> UUID {
        let id = UUID()
        slots[id] = Slot()
        epoch += 1
        return id
    }

    public func accountStandalone(_ window: UUID) {
        guard slots[window] != nil else { return }
        slots[window] = Slot(incarnation: UUID(), root: nil, accounted: true)
        views = views.filter { $0.key.window != window }
        epoch += 1
    }

    public func removeWindow(_ window: UUID) {
        guard slots.removeValue(forKey: window) != nil else { return }
        views = views.filter { $0.key.window != window }
        epoch += 1
    }

    public func beginShutdown() {
        for id in Array(slots.keys) { slots[id]?.accounted = false }
        views.removeAll()
        epoch += 1
    }

    /// Tab IDs are window-local; view and document incarnations are never reused.
    public func beginView(window: UUID, tab: String) -> View? {
        guard slots[window] != nil else { return nil }
        let key = ViewKey(window: window, tab: tab)
        let previous = views[key]
        nextViewRevision += 1
        let view = View(id: previous?.id ?? UUID(),
            documentIncarnation: previous?.documentIncarnation ?? UUID(), window: window,
            revision: nextViewRevision, rosterEpoch: epoch)
        views[key] = view
        viewOwners[view.id] = nil
        if routingEpoch != nil {
            authorityRevisions[view.id] = typeScriptRoutingAuthority().beginDocumentChange(
                viewId: view.id.uuidString, documentIncarnation: view.documentIncarnation.uuidString)
        }
        return view
    }

    public func retireView(window: UUID, tab: String) {
        if let view = views.removeValue(forKey: ViewKey(window: window, tab: tab)),
           authorityRevisions.removeValue(forKey: view.id) != nil {
            typeScriptRoutingAuthority().retireDocument(viewId: view.id.uuidString,
                documentIncarnation: view.documentIncarnation.uuidString)
        }
    }

    public func isCurrent(_ view: View) -> Bool {
        view.rosterEpoch == epoch && views.values.contains(view)
    }

    public func publishDocument(_ document: WorkbenchDocument, view: View) async -> TypeScriptDocumentPermit? {
        guard isComplete, isCurrent(view), let expectedEpoch = routingEpoch,
              let revision = authorityRevisions[view.id],
              let file = document.fileURL, document.editableText != nil else { return nil }
        let localEpoch = epoch
        let canonicalFile = await Task.detached { CompanionDocumentOwnership.canonicalPath(file.path) }.value
        guard isCurrent(view), let canonicalFile,
              let owner = uniqueOwner(canonicalFile: canonicalFile, expectedEpoch: localEpoch),
              let target = models[owner.window]?.model else { return nil }
        let enabled = target.pluginPreferences.isEnabled(.typescript)
        let authority = typeScriptRoutingAuthority()
        let incarnation = owner.incarnation.uuidString
        let path = document.fileURL?.path
        let language = document.documentLanguage.lspLanguageIdentifier
        let content = Int64(document.recoveryRevision) + 1
        let permit = await Task.detached {
            authority.publishDocument(expectedRosterEpoch: expectedEpoch, expectedDocumentRevision: revision,
                viewId: view.id.uuidString, documentIncarnation: view.documentIncarnation.uuidString,
                workspaceIncarnation: incarnation, path: path, language: language, editable: true,
                pluginEnabled: enabled, contentRevision: content)
        }.value
        guard isCurrent(view), routingEpoch == expectedEpoch,
              authorityRevisions[view.id] == revision,
              models[owner.window]?.model === target, target.pluginPreferences.isEnabled(.typescript) == enabled else { return nil }
        viewOwners[view.id] = owner.window
        return permit
    }

    @discardableResult public func begin(_ window: UUID, operation: UUID) -> Revision? {
        guard var slot = slots[window] else { return nil }
        let revision = Revision(window: window, operation: operation, value: epoch + 1)
        slot.pending = revision
        slots[window] = slot
        epoch += 1
        return revision
    }

    public func cancel(_ revision: Revision) {
        guard var slot = slots[revision.window], slot.pending == revision else { return }
        slot.pending = nil
        // The previously committed root/visit remains authoritative after a failed switch.
        slots[revision.window] = slot
        epoch += 1
    }

    public func didCommit(_ revision: Revision) -> Bool {
        slots[revision.window]?.pending == nil && slots[revision.window]?.committed == revision
    }

    public func commit(_ revision: Revision, root: String?) async {
        while slots[revision.window]?.pending == revision {
            let expectedEpoch = epoch
            let canonical = await Task.detached {
                root.flatMap { path -> String? in
                    guard let resolved = CompanionDocumentOwnership.canonicalPath(path),
                          (try? URL(fileURLWithPath: resolved).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
                    return resolved
                }
            }.value
            guard !Task.isCancelled else { return }
            guard epoch == expectedEpoch else { continue }
            publish(revision, requestedRoot: root, canonicalRoot: canonical)
            return
        }
    }

    /// Also used by barrier tests to reverse detached completion order.
    func publish(_ revision: Revision, requestedRoot: String?, canonicalRoot: String?) {
        guard var slot = slots[revision.window], slot.pending == revision else { return }
        slot.incarnation = UUID()
        slot.root = canonicalRoot
        slot.accounted = requestedRoot == nil || canonicalRoot != nil
        slot.pending = nil
        slot.committed = revision
        slots[revision.window] = slot
        views = views.filter { $0.key.window != revision.window }
        epoch += 1
    }

    func uniqueOwner(canonicalFile: String, expectedEpoch: UInt64) -> Owner? {
        guard epoch == expectedEpoch, isComplete else { return nil }
        let file = URL(fileURLWithPath: canonicalFile).pathComponents
        let matches = owners.filter { owner in
            let root = URL(fileURLWithPath: owner.root).pathComponents
            return file.count > root.count && file.starts(with: root)
        }
        return matches.count == 1 ? matches.first : nil
    }
}
