import Foundation
@testable import MinkFeatures
import MinkLsp
@testable import MinkShell
import Testing
import SwiftUI

private func makeCompanionRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mink-companion-lsp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

extension CompanionLspIntegrationTests {
@Suite(.serialized)
@MainActor
struct TypeScriptLifecycleRegistryTests {
    @Test("Conditional native publication rejects reversed same-path revisions")
    func conditionalDocumentPublication() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("same.ts")
        try Data("const value = 1;\n".utf8).write(to: file)
        let authority = typeScriptRoutingAuthority()
        let owner = UUID().uuidString
        let roster = authority.beginRosterChange()
        let published = await Task.detached {
            authority.publishWorkspaces(expectedEpoch: roster,
                workspaces: [TypeScriptWorkspaceIdentity(incarnation: owner, root: root.path)], complete: true)
        }.value
        try #require(published)
        defer { _ = authority.beginRosterChange() }
        let view = UUID().uuidString
        let document = UUID().uuidString
        let old = authority.beginDocumentChange(viewId: view, documentIncarnation: document)
        let current = authority.beginDocumentChange(viewId: view, documentIncarnation: document)
        let stale = await Task.detached {
            authority.publishDocument(expectedRosterEpoch: roster, expectedDocumentRevision: old,
                viewId: view, documentIncarnation: document, workspaceIncarnation: owner,
                path: file.path, language: "typescript", editable: true,
                pluginEnabled: true, contentRevision: 1)
        }.value
        #expect(stale == nil)
        let permit = await Task.detached {
            authority.publishDocument(expectedRosterEpoch: roster, expectedDocumentRevision: current,
                viewId: view, documentIncarnation: document, workspaceIncarnation: owner,
                path: file.path, language: "typescript", editable: true,
                pluginEnabled: true, contentRevision: 2)
        }.value
        let original = try #require(permit)
        authority.retireDocument(viewId: view, documentIncarnation: document)
        let reopened = authority.beginDocumentChange(viewId: view, documentIncarnation: UUID().uuidString)
        #expect(reopened != current)
        let late = await Task.detached {
            authority.publishDocument(expectedRosterEpoch: roster, expectedDocumentRevision: current,
                viewId: view, documentIncarnation: document, workspaceIncarnation: owner,
                path: file.path, language: "typescript", editable: true,
                pluginEnabled: true, contentRevision: 2)
        }.value
        #expect(late == nil)
        #expect(original.bindingId().isEmpty == false)
    }
    @Test("View incarnations disambiguate windows and fence reversed same-path changes")
    func viewIdentityAndRebind() throws {
        let registry = TypeScriptLifecycleRegistry()
        let first = registry.reserveWindow()
        let second = registry.reserveWindow()
        registry.accountStandalone(first)
        registry.accountStandalone(second)
        let a = try #require(registry.beginView(window: first, tab: "untitled.1"))
        let otherWindow = try #require(registry.beginView(window: second, tab: "untitled.1"))
        #expect(a.id != otherWindow.id)
        #expect(a.documentIncarnation != otherWindow.documentIncarnation)
        let b = try #require(registry.beginView(window: first, tab: "untitled.1"))
        let returnToA = try #require(registry.beginView(window: first, tab: "untitled.1"))
        #expect(a.id == returnToA.id)
        #expect(a.documentIncarnation == returnToA.documentIncarnation)
        #expect(registry.isCurrent(a) == false)
        #expect(registry.isCurrent(b) == false)
        #expect(registry.isCurrent(returnToA))
        #expect(registry.isCurrent(otherWindow))
        registry.retireView(window: first, tab: "untitled.1")
        let reopened = try #require(registry.beginView(window: first, tab: "untitled.1"))
        #expect(reopened.id != returnToA.id)
        #expect(reopened.documentIncarnation != returnToA.documentIncarnation)
        #expect(registry.isCurrent(returnToA) == false)
        registry.beginShutdown()
        #expect(registry.isComplete == false)
        #expect(registry.isCurrent(reopened) == false)
    }
    @Test("Startup and pending no-tools nested roots deny unique ownership")
    func startupAndOverlap() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("app.ts")
        try Data().write(to: file)
        let registry = TypeScriptLifecycleRegistry()
        let first = registry.reserveWindow()
        #expect(registry.isComplete == false)
        let firstOpen = try #require(registry.begin(first, operation: UUID()))
        await registry.commit(firstOpen, root: root.path)
        let canonical = try #require(CompanionDocumentOwnership.canonicalPath(file.path))
        #expect(registry.uniqueOwner(canonicalFile: canonical, expectedEpoch: registry.epoch)?.window == first)
        let second = registry.reserveWindow()
        #expect(registry.isComplete == false)
        #expect(registry.uniqueOwner(canonicalFile: canonical, expectedEpoch: registry.epoch) == nil)
        registry.accountStandalone(second)
        let nestedOpen = try #require(registry.begin(second, operation: UUID()))
        #expect(registry.isComplete == false)
        await registry.commit(nestedOpen, root: nested.path)
        #expect(registry.isComplete)
        #expect(registry.uniqueOwner(canonicalFile: canonical, expectedEpoch: registry.epoch) == nil)
        registry.removeWindow(second)
        #expect(registry.uniqueOwner(canonicalFile: canonical, expectedEpoch: registry.epoch)?.window == first)
    }

    @Test("Reversed publication and failed switch preserve visit identity")
    func reversePublicationAndReopen() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = TypeScriptLifecycleRegistry()
        let window = registry.reserveWindow()
        registry.accountStandalone(window)
        let old = try #require(registry.begin(window, operation: UUID()))
        let current = try #require(registry.begin(window, operation: UUID()))
        let canonical = try #require(CompanionDocumentOwnership.canonicalPath(root.path))
        // Releasing the old completion first must not account the current pending visit.
        registry.publish(old, requestedRoot: root.path, canonicalRoot: canonical)
        #expect(registry.isComplete == false)
        registry.publish(current, requestedRoot: root.path, canonicalRoot: canonical)
        let owner = try #require(registry.owners.first)
        registry.publish(old, requestedRoot: root.path, canonicalRoot: canonical)
        #expect(registry.owners.first == owner)
        let failed = try #require(registry.begin(window, operation: UUID()))
        registry.cancel(failed)
        #expect(registry.isComplete)
        #expect(registry.owners.first == owner)
        let reopen = try #require(registry.begin(window, operation: UUID()))
        await registry.commit(reopen, root: root.path)
        #expect(registry.owners.first?.incarnation != owner.incarnation)
        registry.accountStandalone(window)
        #expect(registry.isComplete)
        #expect(registry.owners.isEmpty)
    }

    @Test("Broken committed roots remain unaccounted")
    func unresolvedRoot() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = TypeScriptLifecycleRegistry()
        let window = registry.reserveWindow()
        let revision = try #require(registry.begin(window, operation: UUID()))
        await registry.commit(revision, root: root.appendingPathComponent("missing").path)
        #expect(registry.isComplete == false)
        #expect(registry.owners.isEmpty)
    }
}

}

// Every gate access is protected by the condition; only the detached opener waits.
private final class CompanionLaunchGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var entered = false
    private var released = false
    var hasEntered: Bool {
        condition.lock()
        defer { condition.unlock() }
        return entered
    }
    func wait() {
        condition.lock()
        defer { condition.unlock() }
        entered = true
        while !released { condition.wait() }
    }
    func release() {
        condition.lock()
        defer { condition.unlock() }
        released = true
        condition.broadcast()
    }
}

private final class RecordedTypeScriptBinding: TypeScriptDocumentSession, @unchecked Sendable {
    let gate: CompanionLaunchGate?
    private let beforeAdmission: Bool
    private let identity: String
    private let listener: TypeScriptDocumentListener?
    private let lock = NSLock()
    private var valid = true
    private var admittedPaths: [String] = []

    init(gate: CompanionLaunchGate? = nil, beforeAdmission: Bool = true, bindingID: String = UUID().uuidString, listener: TypeScriptDocumentListener? = nil) {
        self.identity = bindingID
        self.listener = listener
        self.gate = gate
        self.beforeAdmission = beforeAdmission
        super.init(noHandle: .init())
    }
    required init(unsafeFromHandle handle: UInt64) {
        identity = UUID().uuidString
        listener = nil
        gate = nil
        beforeAdmission = true
        super.init(unsafeFromHandle: handle)
    }
    override func bindingId() -> String { identity }
    func revoke() { lock.lock(); defer { lock.unlock() }; valid = false }
    var traffic: [String] { lock.lock(); defer { lock.unlock() }; return admittedPaths }
    private func admit(_ path: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard valid else { throw LspError.Unavailable(message: "Retired binding") }
        admittedPaths.append(path)
    }
    private func validateReply() throws {
        lock.lock()
        defer { lock.unlock() }
        guard valid else { throw LspError.Unavailable(message: "Retired reply") }
    }
    override func syncDocument(path: String, text: String, version: Int64) throws {
        try admit(path)
        listener?.status(bindingId: identity, state: "ready", detail: "", attempt: 0, delaySeconds: 0)
        guard let canonicalPath = CompanionDocumentOwnership.canonicalPath(path) else { throw DocumentFileError.readFailed }
        listener?.diagnostics(bindingId: identity, path: canonicalPath, version: version, items: [
            LanguageDiagnostic(code: "2322", message: "Type string is not assignable to type number.",
                severity: "error", startLine: 0, startColumn: 6, endLine: 0, endColumn: 11)
        ])
    }
    override func closeDocument(path: String) throws { revoke() }

    override func completion(path: String, line: UInt32, character: UInt32,
        reason: CompletionReason) async throws -> CompletionResult {
        if beforeAdmission { gate?.wait() }
        try admit(path)
        if !beforeAdmission { gate?.wait() }
        try validateReply()
        return CompletionResult(items: [], isIncomplete: false)
    }
}

// Test process and callback identities are shared only under this lock.
private final class TypeScriptOwnerTraffic: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: String] = [:]
    private var opens: [String: Int] = [:]
    private var sources: [String: Bool] = [:]
    private var bindings: [String: (String, RecordedTypeScriptBinding, TypeScriptDocumentListener)] = [:]
    func process(owner: String, trusted: Bool, root: String, listener: LanguageListener) throws -> LanguageServerSession {
        let process = try LanguageServerSession.open(language: "html", workspaceRoot: root,
            filePath: nil, toolsDir: nil, listener: listener)
        lock.lock()
        defer { lock.unlock() }
        processes[ObjectIdentifier(process)] = owner
        opens[owner, default: 0] += 1
        sources[owner] = trusted
        return process
    }
    func bind(process: LanguageServerSession, permit: TypeScriptDocumentPermit,
        listener: TypeScriptDocumentListener) throws -> TypeScriptDocumentSession {
        lock.lock()
        defer { lock.unlock() }
        guard let owner = processes[ObjectIdentifier(process)] else { throw DocumentFileError.readFailed }
        let id = permit.bindingId()
        let binding = RecordedTypeScriptBinding(bindingID: id, listener: listener)
        bindings[id] = (owner, binding, listener)
        return binding
    }
    func traffic(owner: String) -> [String] {
        lock.lock()
        let selected = bindings.values.filter { $0.0 == owner }.map { $0.1 }
        lock.unlock()
        return selected.flatMap(\.traffic)
    }
    func openCount(owner: String) -> Int { lock.lock(); defer { lock.unlock() }; return opens[owner, default: 0] }
    func trusted(owner: String) -> Bool? { lock.lock(); defer { lock.unlock() }; return sources[owner] }
    func emit(bindingID: String, path: String, version: Int64, items: [LanguageDiagnostic]) {
        lock.lock()
        let listener = bindings[bindingID]?.2
        lock.unlock()
        listener?.diagnostics(bindingId: bindingID, path: path, version: version, items: items)
    }
}

// The denied selection is a fixed fixture input, not a production resolver prediction.
// Mutable counters use the lock; the gate protects its own state.
private final class MissingBundleTypeScriptFixture: @unchecked Sendable {
    let gate = CompanionLaunchGate()
    let homeCandidate: URL
    let pathCandidate: URL
    private let lock = NSLock()
    private var finishedValue = false
    private var opensValue = 0
    private var resolutionsValue = 0
    private var trustedValue: Bool?

    init(root: URL) throws {
        homeCandidate = root.appendingPathComponent("home/.mink/tools/tsgo/tsgo")
        pathCandidate = root.appendingPathComponent("path/tsgo")
        for candidate in [homeCandidate, pathCandidate] {
            try FileManager.default.createDirectory(at: candidate.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 99\n".utf8).write(to: candidate)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: candidate.path)
        }
    }

    func resolve(trusted: Bool) {
        lock.lock()
        trustedValue = trusted
        lock.unlock()
        gate.wait()
    }
    func finish() { lock.lock(); defer { lock.unlock() }; finishedValue = true }
    func recordResolution() { lock.lock(); defer { lock.unlock() }; resolutionsValue += 1 }
    var resolutions: Int { lock.lock(); defer { lock.unlock() }; return resolutionsValue }
    func recordOpen() { lock.lock(); defer { lock.unlock() }; opensValue += 1 }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return finishedValue }
    var opens: Int { lock.lock(); defer { lock.unlock() }; return opensValue }
    var trusted: Bool? { lock.lock(); defer { lock.unlock() }; return trustedValue }

    @MainActor func install(on workspace: LanguageWorkspace) {
        workspace.typeScriptStartScheduledForTesting = { [self] in recordResolution() }
        workspace.typeScriptLaunchResolver = { [self] trusted in
            resolve(trusted: trusted)
            return nil
        }
        workspace.typeScriptOpenStartedForTesting = { [self] in recordOpen() }
        workspace.typeScriptStartFinishedForTesting = { [self] in finish() }
    }
}

@MainActor private func makeTypeScriptRegistry() -> TypeScriptLifecycleRegistry {
    let registry = TypeScriptLifecycleRegistry()
    registry.onChange = { registry in
        let authority = typeScriptRoutingAuthority()
        let expected = authority.beginRosterChange()
        registry.routingEpoch = expected
        for callback in registry.onRoutingInvalidated.values { callback() }
        let workspaces = registry.entries.map {
            TypeScriptWorkspaceIdentity(incarnation: $0.incarnation, root: $0.root)
        }
        let complete = registry.isComplete
        Task.detached {
            let success = authority.publishWorkspaces(expectedEpoch: expected, workspaces: workspaces, complete: complete)
            await MainActor.run {
                guard success, registry.routingEpoch == expected else { return }
                for callback in registry.onRoutingReady.values { callback() }
            }
        }
    }
    return registry
}

@MainActor private func configureLiveTypeScriptOwnership(model: WorkbenchViewModel, root: URL) async -> DesktopShellState {
    let registry = makeTypeScriptRegistry()
    let window = registry.reserveWindow()
    let shell = DesktopShellState(workbenchViewModel: model)
    shell.attachTypeScriptLifecycle(registry, window: window)
    if let revision = registry.begin(window, operation: UUID()) {
        await registry.commit(revision, root: root.path)
    }
    return shell
}

@MainActor private func waitForCondition(
    timeout: Duration = .seconds(20),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor private func makePluginStore() -> (store: LanguagePluginPreferencesStore, suiteName: String) {
    let suiteName = "mink.tests.companion-lsp.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (LanguagePluginPreferencesStore(defaults: defaults), suiteName)
}

private func makeSavedDocument(
    id: String,
    fileName: String,
    path: URL,
    text: String
) throws -> WorkbenchDocument {
    if !FileManager.default.fileExists(atPath: path.path) {
        try Data(text.utf8).write(to: path)
    }
    var document = WorkbenchDocument(id: id, fileName: fileName, iconKind: .fileCode)
    document.fileURL = path
    document.baseline = try DocumentFile(data: Data(text.utf8))
    document.editableText = text
    return document
}

@Suite("Companion LSP integration (#815–#818)", .serialized)
@MainActor
struct CompanionLspIntegrationTests {
    @Test("Live trusted tsgo reports and clears a correctly bound current error")
    func liveTrustedTypeScriptDiagnosticClearing() async throws {
        let traceID = "mink-893-8c1ea975-ui01"
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let shell = await configureLiveTypeScriptOwnership(model: model, root: root)
        defer { withExtendedLifetime(shell) {} }
        let workspace = try #require(model.languageWorkspace)
        var callbacks: [(String, Int64, [String])] = []
        workspace.typeScriptDiagnosticReceivedForTesting = { binding, version, items in
            callbacks.append((binding, version, items.map(\.code)))
        }
        let file = root.appendingPathComponent("current.ts")
        var uiEvidence: [String: Any] = [:]
        defer {
            let evidence: [String: Any] = [
                "traceId": traceID, "documentURI": file.absoluteString,
                "typedCallbacks": callbacks.map { ["bindingId": $0.0, "contentVersion": $0.1, "codes": $0.2] as [String: Any] },
                "transportEvidence": "Swift observed typed callbacks only; push/pull request correlation comes from the native trace.",
                "ui": uiEvidence, "finalStatus": model.languageStatus.state,
            ]
            do {
                try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: "/tmp/" + traceID + "-swift.json"), options: .atomic)
            } catch { Issue.record("Cannot save correlated Swift evidence: \(error)") }
        }
        print("MINK893_TRACE \(traceID) uri=\(file.absoluteString)")

        model.presentDocument(try makeSavedDocument(id: "current", fileName: "current.ts", path: file,
            text: "const value: number = 'wrong';\n"))
        try #require(await waitForCondition {
            model.issues.contains { $0.path == file.path && $0.code == "2322" }
        }, "Live tsgo error was not observed; initialization/status: \(model.languageStatus), callbacks: \(callbacks)")
        model.clearIssueFilters()
        let currentError = try #require(model.issues.first { $0.path == file.path && $0.code == "2322" })
        let renderedError = AccessibilityAuditHelper.audit(
            WorkbenchIssuesBySourceBodyView(viewModel: model, width: 1200, height: 360, topInset: 38),
            size: CGSize(width: 1200, height: 360))
        let row = try #require(renderedError.first { $0.identifier == "workbench.issues.row.\(currentError.id)" })
        #expect(row.frame.width > 0 && row.frame.height > 0)
        #expect((row.label ?? "").contains("2322"))
        uiEvidence["errorRowIdentifier"] = row.identifier
        uiEvidence["errorRowLabel"] = row.label
        uiEvidence["errorRowWidth"] = Double(row.frame.width)
        uiEvidence["errorRowHeight"] = Double(row.frame.height)
        let oldID = try #require(model.typeScriptDocumentPermits["current"]).bindingId()
        model.editDocument("current", text: "const value: number = 42;\n")
        try #require(await waitForCondition {
            guard let permit = model.typeScriptDocumentPermits["current"], permit.bindingId() != oldID,
                  let document = model.documents["current"] else { return false }
            return callbacks.contains {
                $0.0 == permit.bindingId() && $0.1 == Int64(document.recoveryRevision + 1) && $0.2.isEmpty
            }
        }, "No explicit empty callback for the corrected current binding; callbacks: \(callbacks)")
        #expect(model.issues.contains { $0.path == file.path && $0.source == "TypeScript" } == false)
        let renderedClear = AccessibilityAuditHelper.audit(
            WorkbenchIssuesBySourceBodyView(viewModel: model, width: 1200, height: 360, topInset: 38),
            size: CGSize(width: 1200, height: 360))
        let visibleRows = renderedClear.filter { $0.identifier?.hasPrefix("workbench.issues.row.") == true }
        #expect(visibleRows.isEmpty)
        uiEvidence["visibleRowsAfterExplicitEmptyCallback"] = visibleRows.count
        uiEvidence["freshBindingId"] = model.typeScriptDocumentPermits["current"]?.bindingId()

    }

    @Test("Save As borrows the destination owner without leaking source traffic", arguments: ["trusted", "restricted", "disabled"])
    func differentOwnerRoute(context: String) async throws {
        let parent = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let a = parent.appendingPathComponent("A")
        let b = parent.appendingPathComponent("B")
        for root in [a, b] { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        let (sourcePlugins, sourceSuite) = makePluginStore()
        let (targetPlugins, targetSuite) = makePluginStore()
        defer {
            UserDefaults(suiteName: sourceSuite)?.removePersistentDomain(forName: sourceSuite)
            UserDefaults(suiteName: targetSuite)?.removePersistentDomain(forName: targetSuite)
        }
        sourcePlugins.setEnabled(true, for: .typescript)
        targetPlugins.setEnabled(context != "disabled", for: .typescript)
        let source = await makeTrustedModel(root: a, plugins: sourcePlugins)
        let target = await makeTrustedModel(root: b, plugins: targetPlugins)
        defer { source.closeWorkspaceTools(); target.closeWorkspaceTools() }
        if context == "restricted" { await target.workspaceTools?.revokeTrust() }
        let sourceWorkspace = try #require(source.languageWorkspace)
        let targetWorkspace = try #require(target.languageWorkspace)
        let traffic = TypeScriptOwnerTraffic()
        let aPath = a.path
        let bPath = b.path
        sourceWorkspace.typeScriptLaunchResolver = { trusted in
            (.home, { _, events in try traffic.process(owner: "A", trusted: trusted, root: aPath, listener: events) })
        }
        targetWorkspace.typeScriptLaunchResolver = { trusted in
            (trusted ? .home : .bundled, { _, events in try traffic.process(owner: "B", trusted: trusted, root: bPath, listener: events) })
        }
        sourceWorkspace.typeScriptDocumentBinder = { process, permit, listener in
            try traffic.bind(process: process, permit: permit, listener: listener)
        }
        let registry = makeTypeScriptRegistry()
        let sourceWindow = registry.reserveWindow()
        let targetWindow = registry.reserveWindow()
        let sourceShell = DesktopShellState(workbenchViewModel: source, openingMode: .asynchronous)
        let targetShell = DesktopShellState(workbenchViewModel: target)
        defer { withExtendedLifetime((sourceShell, targetShell)) {} }
        sourceShell.attachTypeScriptLifecycle(registry, window: sourceWindow)
        targetShell.attachTypeScriptLifecycle(registry, window: targetWindow)
        await registry.commit(try #require(registry.begin(sourceWindow, operation: UUID())), root: a.path)
        await registry.commit(try #require(registry.begin(targetWindow, operation: UUID())), root: b.path)
        let siblingURL = a.appendingPathComponent("sibling.ts")
        source.presentDocument(try makeSavedDocument(id: "sibling", fileName: "sibling.ts", path: siblingURL,
            text: "const sibling: number = 'bad';\n"))
        try #require(await waitForCondition { source.issues.contains { $0.path == siblingURL.path && $0.code == "2322" } })
        let originalURL = a.appendingPathComponent("moving.ts")
        source.presentDocument(try makeSavedDocument(id: "moving", fileName: "moving.ts", path: originalURL,
            text: "const value: number = 'bad';\n"))
        try #require(await waitForCondition { source.documents["moving"].flatMap { sourceWorkspace.managedSession(for: $0) } != nil })
        let migratedURL = b.appendingPathComponent("moving.ts")
        // A failed Save As must keep the source document, its session and the destination untouched.
        let writer = sourceShell.writeBytes
        sourceShell.chooseDestination = { _, _ in migratedURL }
        sourceShell.writeBytes = { _, _, _ in throw DocumentFileError.writeFailed }
        #expect(sourceShell.saveActiveDocumentAs())
        await sourceShell.savingTask?.value
        sourceShell.writeBytes = writer
        #expect(sourceShell.saveFailure != nil)
        #expect(source.documents["moving"]?.fileURL == originalURL)
        #expect(FileManager.default.fileExists(atPath: migratedURL.path) == false)
        try #require(await waitForCondition { source.documents["moving"].flatMap { sourceWorkspace.managedSession(for: $0) } != nil })
        #expect(traffic.openCount(owner: "A") == 1)
        #expect(traffic.openCount(owner: "B") == 0)
        #expect(traffic.traffic(owner: "A").contains(migratedURL.path) == false)
        var migrated = try #require(source.documents["moving"])
        try Data(try #require(migrated.editableText).utf8).write(to: migratedURL)
        migrated.fileURL = migratedURL
        source.updateFile(migrated)
        try #require(await waitForCondition { source.typeScriptOwner(for: "moving") === target })
        if context == "disabled" {
            #expect(source.languageStatus.state == "local")
            #expect(traffic.openCount(owner: "B") == 0)
            #expect(sourceWorkspace.managedSession(for: migrated) == nil)
        } else {
            try #require(await waitForCondition { source.issues.contains { $0.path == migratedURL.path && $0.code == "2322" } })
            #expect(traffic.trusted(owner: "B") == (context == "trusted"))
            _ = try await source.lspService.completion(at: 0, character: 0,
                in: source.lspDocument(for: "moving", text: try #require(migrated.editableText)), reason: .explicit)
            #expect(traffic.traffic(owner: "B").contains(migratedURL.path))
            let oldBindingID = try #require(source.typeScriptDocumentPermits["moving"]).bindingId()
            let oldVersion = try #require(sourceWorkspace.version(for: migratedURL.path, language: .typescript))
            source.editDocument("moving", text: "const value: number = 1;\n")
            try #require(await waitForCondition {
                guard let permit = source.typeScriptDocumentPermits["moving"], permit.bindingId() != oldBindingID,
                      let current = source.documents["moving"] else { return false }
                return sourceWorkspace.managedSession(for: current) != nil
            })
            let currentID = try #require(source.typeScriptDocumentPermits["moving"]).bindingId()
            let currentVersion = try #require(sourceWorkspace.version(for: migratedURL.path, language: .typescript))
            let stale = LanguageDiagnostic(code: "stale", message: "obsolete", severity: "error",
                startLine: 0, startColumn: 0, endLine: 0, endColumn: 1)
            traffic.emit(bindingID: oldBindingID, path: migratedURL.path, version: Int64(oldVersion), items: [stale])
            traffic.emit(bindingID: currentID, path: migratedURL.path, version: 0, items: [stale])
            traffic.emit(bindingID: currentID, path: migratedURL.path, version: Int64(oldVersion), items: [stale])
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            #expect(source.issues.contains { $0.code == "stale" } == false)
            var acceptedEmpty = false
            sourceWorkspace.typeScriptDiagnosticReceivedForTesting = { id, version, items in
                if id == currentID && version == Int64(currentVersion) && items.isEmpty { acceptedEmpty = true }
            }
            let canonicalPath = try #require(CompanionDocumentOwnership.canonicalPath(migratedURL.path))
            traffic.emit(bindingID: currentID, path: canonicalPath, version: Int64(currentVersion), items: [])
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            #expect(acceptedEmpty)
            #expect(traffic.openCount(owner: "B") == 1)
            #expect(source.issues.contains { $0.path == migratedURL.path && $0.source == "TypeScript" } == false)

        }
        #expect(traffic.traffic(owner: "A").contains(migratedURL.path) == false)
        #expect(source.languageWorkspace === sourceWorkspace)
        #expect(traffic.openCount(owner: "A") == 1)
        #expect(source.issues.contains { $0.path == siblingURL.path && $0.code == "2322" })
        if context != "disabled" {
            let siblingBinding = try #require(source.typeScriptDocumentPermits["sibling"]).bindingId()
            let beforeRevoke = source.typeScriptDocumentPermits["moving"]?.bindingId()
            await target.workspaceTools?.revokeTrust()
            await target.workspaceTools?.revokeTrust()
            target.workspaceTools?.requestWorkspaceTrust()
            await target.workspaceTools?.grantPendingTrust()
            try #require(await waitForCondition {
                guard let permit = source.typeScriptDocumentPermits["moving"], permit.bindingId() != beforeRevoke,
                      let current = source.documents["moving"] else { return false }
                return sourceWorkspace.managedSession(for: current) != nil
            })
            #expect(target.workspaceTools?.isTrusted == true)
            // A verified bundled process may survive trust regrant.
            #expect(traffic.trusted(owner: "B") == (context == "trusted"))
            #expect(source.typeScriptDocumentPermits["sibling"]?.bindingId() == siblingBinding)
            #expect(traffic.traffic(owner: "A").contains(migratedURL.path) == false)
            #expect(traffic.openCount(owner: "A") == 1)
            #expect(source.issues.contains { $0.path == siblingURL.path && $0.code == "2322" })
        }
    }

    @Test("Document mutations fence routing before Save As, edits and close")
    func documentMutationFence() throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = WorkbenchViewModel(pluginPreferences: plugins)
        let a = root.appendingPathComponent("a.ts")
        let b = root.appendingPathComponent("b.ts")
        let first = try makeSavedDocument(id: "first", fileName: "a.ts", path: a, text: "const a = 1;\n")
        let sibling = try makeSavedDocument(id: "sibling", fileName: "sibling.ts",
            path: root.appendingPathComponent("sibling.ts"), text: "const sibling = 1;\n")
        model.presentDocument(sibling)
        model.presentDocument(first)
        var changes: [(id: String, previous: URL?, next: URL?)] = []
        model.onTypeScriptDocumentChange = { document in
            changes.append((document.id, model.documents[document.id]?.fileURL, document.fileURL))
        }
        var migrated = first
        migrated.fileURL = b
        migrated.fileName = "b.ts"
        model.updateFile(migrated)
        #expect(changes.contains { $0.id == first.id && $0.previous == a && $0.next == b })
        #expect(model.documents[sibling.id]?.editableText == sibling.editableText)
        changes.removeAll()
        model.editDocument(first.id, text: "const latest = 2;\n")
        #expect(changes.isEmpty == false)
        #expect(changes.allSatisfy { $0.id == first.id })
        var retiredWhilePresent = false
        model.onTypeScriptDocumentClose = { id in
            if id == first.id { retiredWhilePresent = model.documents[id] != nil }
        }
        model.closeTab(first.id)
        #expect(retiredWhilePresent)
        #expect(model.documents[sibling.id]?.editableText == sibling.editableText)
    }

    @Test("Captured routes reject stale same-path work and preserve sibling traffic", arguments: [true, false])
    func capturedTypeScriptRoute(beforeAdmission: Bool) async throws {
        let gate = CompanionLaunchGate()
        defer { gate.release() }
        let old = RecordedTypeScriptBinding(gate: gate, beforeAdmission: beforeAdmission)
        let sibling = RecordedTypeScriptBinding()
        let original = MultiLanguageLspService(services: [:], documents: [
            "file:///captured.ts": CompanionLspService(documentSession: old, version: 1),
            "file:///sibling.ts": CompanionLspService(documentSession: sibling, version: 1),
        ])
        let document = LspDocument(uri: "file:///captured.ts", languageId: "typescript", version: 1, text: "const a = 1;")
        let delayed = Task.detached {
            do {
                _ = try await original.completion(at: 0, character: 0, in: document, reason: .explicit)
                return true
            } catch { return false }
        }
        try #require(await waitForCondition { gate.hasEntered })
        old.revoke()
        // A -> B -> A never reuses the first A binding, even at the identical URI.
        let intermediate = RecordedTypeScriptBinding()
        intermediate.revoke()
        let fresh = RecordedTypeScriptBinding()
        let current = MultiLanguageLspService(services: [:], documents: [
            document.uri: CompanionLspService(documentSession: fresh, version: 2),
            "file:///sibling.ts": CompanionLspService(documentSession: sibling, version: 1),
        ])
        gate.release()
        #expect(await delayed.value == false)
        #expect(old.traffic == (beforeAdmission ? [] : ["/captured.ts"]))
        #expect(intermediate.traffic.isEmpty)
        _ = try await current.completion(at: 0, character: 0, in: document, reason: .explicit)
        #expect(fresh.traffic.isEmpty)
        let updated = LspDocument(uri: document.uri, languageId: "typescript", version: 2, text: "const a = 2;")
        _ = try await current.completion(at: 0, character: 0, in: updated, reason: .explicit)
        let other = LspDocument(uri: "file:///sibling.ts", languageId: "typescript", version: 1, text: "const b = 2;")
        _ = try await original.completion(at: 0, character: 0, in: other, reason: .explicit)
        #expect(fresh.traffic == ["/captured.ts"])
        #expect(sibling.traffic == ["/sibling.ts"])
        #expect(fresh.bindingId() != old.bindingId())
    }

    private func makeTrustedModel(
        root: URL,
        plugins: LanguagePluginPreferencesStore? = nil
    ) async -> WorkbenchViewModel {
        let model = plugins.map { WorkbenchViewModel(pluginPreferences: $0) } ?? WorkbenchViewModel()
        let trustStore = FakeWorkspaceTrustStore(trustedPaths: [root.path])
        let provider = FakeWorkspaceToolsProvider(trustStore: trustStore)
        model.configureWorkspaceTools(
            path: root.path,
            selectedPath: root.path,
            storageDir: root.path,
            provider: provider,
            workspaceName: "Workspace"
        )
        _ = await model.workspaceTools?.ensureTrustLoaded()
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)
        return model
    }

    // MARK: - Live in-process HTML

    @Test("Live in-process HTML session delivers diagnostics, completion, hover, format, rename and definition")
    func htmlSessionThroughWorkspaceAndMultiLanguageService() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let indexURL = root.appendingPathComponent("index.html")
        let invalid = "<div id=\"hero\"><a href=\"#hero\">go</a><p>open</div>\n"
        let valid = "<div><section id=\"hero\"><span>hi</span></section><a href=\"#hero\">go</a></div>"
        model.presentDocument(try makeSavedDocument(
            id: "index",
            fileName: "index.html",
            path: indexURL,
            text: invalid
        ))

        #expect(model.languageWorkspace?.managedSession(for: .html) != nil)
        #expect(model.lspService is MultiLanguageLspService)
        #expect(model.languageWorkspace?.session == nil)

        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == indexURL.path }
        }
        try #require(reported, "Status \(model.languageStatus), issues \(model.issues)")

        let ready = await waitForCondition {
            model.languageStatus.state == "ready" && model.languageStatus.providerName == "Built-in"
        }
        #expect(ready, "Status \(model.languageStatus)")

        model.editDocument("index", text: valid)
        let cleared = await waitForCondition {
            !model.issues.contains { $0.source == "HTML" && $0.path == indexURL.path }
        }
        #expect(cleared)

        let lspDocument = model.lspDocument(for: "index", text: valid)
        let completion = try await model.lspService.completion(
            at: 0, character: 1, in: lspDocument, reason: .explicit
        )
        #expect(!completion.items.isEmpty)

        let hover = try await model.lspService.hover(at: 0, character: 2, in: lspDocument)
        let info = try #require(hover)
        #expect(!info.signature.isEmpty)

        let session = try #require(model.languageWorkspace?.managedSession(for: .html))
        let format = try session.reviewFormat(path: indexURL.path)
        #expect(!format.isEmpty)
        try session.validateReview(changes: format)

        #expect(try session.renamePlaceholder(path: indexURL.path, line: 0, character: 2) == "div")
        let rename = try session.reviewRename(path: indexURL.path, line: 0, character: 2, newName: "main")
        #expect(!rename.isEmpty)
        #expect(rename[0].after.hasPrefix("<main>"))
        #expect(rename[0].after.hasSuffix("</main>"))

        #expect(model.canUseSourceCommands)

        let hrefColumn = (valid as NSString).range(of: "#hero").location + 1
        let definition = try await model.lspService.definition(
            at: 0, character: hrefColumn, in: lspDocument
        )
        #expect(!definition.isUnsupported)
        #expect(definition.targets.count == 1)
        #expect(definition.targets.first?.path == indexURL.path)
    }

    // MARK: - Live in-process CSS / SCSS / Less

    @Test("Live in-process CSS session reports Biome diagnostics and supports completion, hover, format, quick actions and multi-file rename")
    func cssScssLessSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let tokensURL = root.appendingPathComponent("tokens.css")
        let appURL = root.appendingPathComponent("app.css")
        let lessURL = root.appendingPathComponent("theme.less")
        let scssURL = root.appendingPathComponent("main.scss")
        let escapeURL = root.appendingPathComponent("escape.css")

        let tokensText = ":root { --brand: #112233; }\n"
        let appText = ".btn{color:var(--brand);padding:0px;}\n"
        let lessText = "@brand: #336699;\n.mixin(@x) { color: @x; }\n.card { .mixin(@brand); }\n"
        let scssText = "$fg:#222;\n.nav{a{color:$fg;}}\n"
        let escapeText = "a::after { content: \"\\z\"; }\n.b { color: red; }"

        model.presentDocument(try makeSavedDocument(
            id: "tokens", fileName: "tokens.css", path: tokensURL, text: tokensText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "theme", fileName: "theme.less", path: lessURL, text: lessText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "scss", fileName: "main.scss", path: scssURL, text: scssText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "escape", fileName: "escape.css", path: escapeURL, text: escapeText
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: appURL, text: appText
        ))

        let session = try #require(model.languageWorkspace?.managedSession(for: .css))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "CSS" && $0.path == appURL.path }
        }
        try #require(reported, "Status \(model.languageStatus), issues \(model.issues)")

        // The app.css diagnostics are queued after Less and SCSS, so their
        // absence confirms valid Less/SCSS never produced false parse errors.
        #expect(!model.issues.contains { $0.path == lessURL.path })
        #expect(!model.issues.contains { $0.path == scssURL.path })

        let ready = await waitForCondition {
            model.languageStatus.state == "ready" && model.languageStatus.providerName == "Biome"
        }
        #expect(ready, "Status \(model.languageStatus)")

        let appDocument = model.lspDocument(for: "app", text: appText)
        let completion = try await model.lspService.completion(
            at: 0, character: 17, in: appDocument, reason: .explicit
        )
        #expect(completion.items.contains { $0.label.contains("--brand") })

        let hover = try await model.lspService.hover(at: 0, character: 7, in: appDocument)
        let info = try #require(hover)
        #expect(info.signature.lowercased().contains("color"))
        #expect(info.documentation?.isEmpty == false)

        let scssDocument = model.lspDocument(for: "scss", text: scssText)
        let scssFormat = try session.reviewFormat(path: scssURL.path)
        #expect(!scssFormat.isEmpty)
        try session.validateReview(changes: scssFormat)

        let lessDocument = model.lspDocument(for: "theme", text: lessText)
        let lessHover = try await model.lspService.hover(at: 1, character: 15, in: lessDocument)
        #expect(lessHover != nil)
        _ = scssDocument

        let definition = try await model.lspService.definition(
            at: 0, character: 18, in: appDocument
        )
        #expect(!definition.isUnsupported)
        #expect(definition.targets.contains { $0.path == tokensURL.path })

        #expect(try session.renamePlaceholder(path: appURL.path, line: 0, character: 18) == "--brand")
        let rename = try session.reviewRename(
            path: appURL.path, line: 0, character: 18, newName: "--accent"
        )
        #expect(rename.count == 2)
        #expect(rename.allSatisfy { $0.after.contains("--accent") })
        try session.validateReview(changes: rename)

        let format = try session.reviewFormat(path: appURL.path)
        #expect(!format.isEmpty)
        try session.validateReview(changes: format)

        let actions = try session.quickActions(
            path: escapeURL.path, line: 0, character: 22, diagnostics: []
        )
        let action = try #require(actions.first { $0.title.localizedCaseInsensitiveContains("unescape") })
        let reviewed = try session.reviewAction(path: escapeURL.path, payload: action.payload)
        #expect(!reviewed.isEmpty)
    }

    // MARK: - Lifecycle

    @Test("Companion sessions lazy-start on saved documents, stay warm and close only the closed document")
    func lazyStartKeepWarmAndCloseDocument() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        // Unsaved documents never start a companion session.
        var unsaved = WorkbenchDocument(id: "draft", fileName: "draft.html")
        unsaved.editableText = "<div>draft</div>"
        model.presentDocument(unsaved)
        #expect(model.languageWorkspace?.managedSession(for: .html) == nil)

        let aURL = root.appendingPathComponent("a.html")
        let bURL = root.appendingPathComponent("b.html")
        model.presentDocument(try makeSavedDocument(
            id: "a", fileName: "a.html", path: aURL,
            text: "<div><p>open</div>\n"
        ))
        let first = try #require(model.languageWorkspace?.managedSession(for: .html))
        let firstID = ObjectIdentifier(first as AnyObject)
        let firstReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == aURL.path }
        }
        try #require(firstReported)

        model.presentDocument(try makeSavedDocument(
            id: "b", fileName: "b.html", path: bURL,
            text: "<div><span>open</div>\n"
        ))
        let second = try #require(model.languageWorkspace?.managedSession(for: .html))
        #expect(ObjectIdentifier(second as AnyObject) == firstID)
        let bothReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == aURL.path }
                && model.issues.contains { $0.source == "HTML" && $0.path == bURL.path }
        }
        try #require(bothReported)

        model.closeTab("a")
        let cleared = await waitForCondition {
            !model.issues.contains { $0.source == "HTML" && $0.path == aURL.path }
        }
        #expect(cleared)
        #expect(model.issues.contains { $0.source == "HTML" && $0.path == bURL.path })

        let warm = try #require(model.languageWorkspace?.managedSession(for: .html))
        #expect(ObjectIdentifier(warm as AnyObject) == firstID)
        #expect(model.languageWorkspace?.version(for: aURL.path, language: .html) == nil)
        #expect(model.languageWorkspace?.version(for: bURL.path, language: .html) != nil)
    }

    // MARK: - Trust, plugin isolation and teardown

    @Test("Same-root reopen ignores stale drain success and error", arguments: [true, false])
    func sameRootStaleTypeScriptDrain(fail: Bool) async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }
        let old = try #require(model.languageWorkspace)
        let gate = CompanionLaunchGate()
        defer { gate.release() }
        var completions = 0
        old.typeScriptDrainFinishedForTesting = { completions += 1 }
        old.typeScriptRevocationWaiter = { _ in
            gate.wait()
            if fail { throw DocumentFileError.readFailed }
        }
        old.stop()
        try #require(await waitForCondition { gate.hasEntered })
        model.configureWorkspaceLsp(workspaceRoot: root.path)
        let current = try #require(model.languageWorkspace)
        #expect(current !== old)
        let status = model.languageStatus
        gate.release()
        try #require(await waitForCondition { completions == 2 })
        #expect(model.languageWorkspace === current)
        #expect(model.languageStatus == status)
        #expect(current.typeScriptDrainPendingForTesting == false)
        #expect(current.typeScriptDrainFailedForTesting == false)
    }

    @Test("Document access rejects escapes and broken paths without revoking eligible traffic")
    func typeScriptPathIsolation() throws {
        let parent = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("root")
        let sibling = parent.appendingPathComponent("root-sibling")
        for directory in [root, sibling] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let inside = root.appendingPathComponent("inside.ts")
        let outside = sibling.appendingPathComponent("outside.ts")
        for file in [inside, outside] { try Data("const value = 1;".utf8).write(to: file) }
        let escape = root.appendingPathComponent("escape.ts")
        try FileManager.default.createSymbolicLink(at: escape, withDestinationURL: outside)
        let alias = root.appendingPathComponent("alias.ts")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: inside)
        let linkedRoot = parent.appendingPathComponent("linked-root")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        let access = CompanionDocumentAccess(root: linkedRoot.path)
        let canonical = try #require(CompanionDocumentOwnership.canonicalPath(inside.path))
        access.replace([canonical: 1])
        #expect(access.allows(path: inside.path, version: 1))
        #expect(access.allows(path: alias.path, version: 1))
        #expect(access.allows(path: outside.path) == false)
        #expect(access.allows(path: escape.path) == false)
        #expect(access.allows(path: root.appendingPathComponent("missing.ts").path) == false)
        #expect(access.allows(path: inside.path, version: 2) == false)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        #expect(access.allows(path: alias.path) == false)
        #expect(access.allows(path: inside.path, version: 1))
        access.replace([canonical: 2])
        #expect(access.allows(path: inside.path, version: 1) == false)
        #expect(access.allows(path: inside.path, version: 2))
        access.replace([:])
        access.replace([canonical: 3])
        #expect(access.allows(path: inside.path, version: 1) == false)
        #expect(access.allows(path: inside.path, version: 2) == false)
        #expect(access.allows(path: inside.path, version: 3))
        access.replace([:])
        #expect(access.allows(path: inside.path) == false)
    }

    @Test("Revocation waits keep the UI responsive and errors retry the same receipt", arguments: [true, false])
    func typeScriptDrainWait(fail: Bool) async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let workspace = try #require(model.languageWorkspace)
        let fixture = try MissingBundleTypeScriptFixture(root: root)
        let gate = CompanionLaunchGate()
        defer { gate.release() }
        workspace.typeScriptLaunchResolver = { _ in nil }
        workspace.typeScriptOpenStartedForTesting = { fixture.recordOpen() }
        workspace.typeScriptRevocationWaiter = { receipt in
            fixture.recordResolution()
            gate.wait()
            if fail { throw DocumentFileError.readFailed }
            try await receipt.waitForCompletion()
        }
        let url = root.appendingPathComponent("responsive.ts")
        model.presentDocument(try makeSavedDocument(id: "responsive", fileName: "responsive.ts",
            path: url, text: "const value = 1;\n"))
        workspace.stop()
        try #require(await waitForCondition { gate.hasEntered })
        let generation = try #require(workspace.typeScriptRevocationGenerationForTesting)
        model.editDocument("responsive", text: "const responsive = 2;\n")
        #expect(model.activeDocument?.editableText == "const responsive = 2;\n")
        #expect(workspace.typeScriptDrainPendingForTesting)
        #expect(workspace.managedSession(for: .typescript) == nil)
        #expect(fixture.opens == 0)
        gate.release()
        if fail {
            try #require(await waitForCondition { workspace.typeScriptDrainFailedForTesting })
            #expect(workspace.typeScriptRevocationGenerationForTesting == generation)
            let waits = fixture.resolutions
            #expect(workspace.retryTypeScriptRevocation())
            try #require(await waitForCondition {
                fixture.resolutions > waits && workspace.typeScriptDrainFailedForTesting
            })
            #expect(workspace.typeScriptRevocationGenerationForTesting == generation)
            #expect(fixture.opens == 0)
        } else {
            try #require(await waitForCondition { workspace.typeScriptDrainPendingForTesting == false })
            #expect(fixture.opens == 0)
        }
    }

    @Test("Detached first-save completion respects cancellation and newer edits", arguments: [true, false])
    func firstSaveDuringWrite(cancel: Bool) async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let shell = DesktopShellState(workbenchViewModel: model, openingMode: .asynchronous)
        let workspace = try #require(model.languageWorkspace)
        let fixture = try MissingBundleTypeScriptFixture(root: root)
        fixture.gate.release()
        fixture.install(on: workspace)
        var draft = WorkbenchDocument(id: "during-write", fileName: "draft.ts")
        draft.baseline = try DocumentFile(data: Data())
        draft.editableText = "const snapshot = 1;\n"
        draft.isDirty = true
        model.presentDocument(draft)
        let initialStatus = model.languageStatus
        let target = root.appendingPathComponent("saved.ts")
        shell.chooseDestination = { _, _ in target }
        let gate = CompanionLaunchGate()
        defer { gate.release() }
        let writer = shell.writeBytes
        shell.writeBytes = { data, url, expected in
            gate.wait()
            try writer(data, url, expected)
        }
        #expect(shell.saveActiveDocument())
        try #require(await waitForCondition { gate.hasEntered })
        if cancel { shell.savingTask?.cancel() }
        else { model.editDocument(draft.id, text: "const latest = 2;\n") }
        gate.release()
        await shell.savingTask?.value
        #expect(model.activeDocumentId == draft.id)
        if cancel {
            #expect(model.activeDocument?.fileURL == nil)
            #expect(model.languageStatus == initialStatus)
            #expect(fixture.gate.hasEntered == false)
            #expect(fixture.opens == 0)
        } else {
            #expect(model.activeDocument?.fileURL == target)
            #expect(model.activeDocument?.isDirty == true)
            #expect(model.activeDocument?.editableText == "const latest = 2;\n")
            try #require(await waitForCondition { fixture.finished })
            #expect(fixture.trusted == true)
            #expect(fixture.opens == 0)
        }
        // Cancellation cannot roll back a write that already reached the filesystem.
        #expect(try String(contentsOf: target, encoding: .utf8) == "const snapshot = 1;\n")
    }

    @Test("Failed TypeScript retry resolves afresh and overlapping demand shares one open")
    func typeScriptSingleUseRetry() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let workspace = try #require(model.languageWorkspace)
        let fixture = try MissingBundleTypeScriptFixture(root: root)
        let path = root.path
        var completions = 0
        workspace.typeScriptStartFinishedForTesting = { completions += 1 }
        workspace.typeScriptLaunchResolver = { _ in
            fixture.recordResolution()
            let attempt = fixture.resolutions
            return (.bundled, { _, events in
                fixture.recordOpen()
                if attempt == 1 { throw DocumentFileError.readFailed }
                return try LanguageServerSession.open(language: "html", workspaceRoot: path,
                    filePath: nil, toolsDir: nil, listener: events)
            })
        }
        for name in ["first.ts", "second.jsx"] {
            model.presentDocument(try makeSavedDocument(id: name, fileName: name,
                path: root.appendingPathComponent(name), text: "const value = 1;\n"))
        }
        try #require(await waitForCondition { completions == 1 })
        #expect(fixture.resolutions == 1)
        #expect(fixture.opens == 1)
        #expect(model.languageStatus.state == "local")
        model.retryLanguageService()
        try #require(await waitForCondition { completions == 2 })
        #expect(fixture.resolutions == 2)
        #expect(fixture.opens == 2)
        try #require(workspace.managedSession(for: .typescript) != nil)
        let savedPath = root.appendingPathComponent("second.jsx").path
        let version = try #require(workspace.version(for: savedPath, language: .jsx))
        model.editDocument("second.jsx", text: "const latest = 2;\n")
        #expect(try #require(workspace.version(for: savedPath, language: .jsx)) > version)
        var draft = WorkbenchDocument(id: "url-less", fileName: "draft.tsx")
        draft.editableText = "const draft = 3;\n"
        model.presentDocument(draft)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.detail.contains("Save"))
        #expect(model.canUseSourceCommands == false)
        let document = model.lspDocument(for: draft.id, text: try #require(draft.editableText))
        #expect(try await model.lspService.completion(at: 0, character: 0,
            in: document, reason: .explicit).items.isEmpty)
        #expect(workspace.version(for: savedPath, language: .jsx) == version + 1)
        #expect(fixture.resolutions == 2)
        #expect(fixture.opens == 2)
    }

    @Test("First save reevaluates TypeScript without reopening", arguments: ["ts", "tsx", "js", "jsx"])
    func firstTypeScriptSave(extensionName: String) async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let shell = DesktopShellState(workbenchViewModel: model, openingMode: .asynchronous)
        let workspace = try #require(model.languageWorkspace)
        let fixture = try MissingBundleTypeScriptFixture(root: root)
        defer { fixture.gate.release() }
        fixture.install(on: workspace)
        var draft = WorkbenchDocument(id: "first-save", fileName: "draft.\(extensionName)")
        draft.baseline = try DocumentFile(data: Data())
        draft.editableText = "const value = 1;\n"
        draft.isDirty = true
        model.presentDocument(draft)
        let initialStatus = model.languageStatus
        #expect(initialStatus.state == "local")
        #expect(initialStatus.detail.contains("Save"))
        #expect(fixture.gate.hasEntered == false)
        #expect(fixture.opens == 0)
        shell.chooseDestination = { _, _ in nil }
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(model.activeDocument?.fileURL == nil)
        #expect(model.languageStatus == initialStatus)
        let target = root.appendingPathComponent("saved.\(extensionName)")
        shell.chooseDestination = { _, _ in target }
        let writer = shell.writeBytes
        shell.writeBytes = { _, _, _ in throw DocumentFileError.writeFailed }
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(shell.saveFailure != nil)
        #expect(model.activeDocument?.fileURL == nil)
        #expect(model.languageStatus == initialStatus)
        #expect(fixture.gate.hasEntered == false)
        shell.writeBytes = writer
        await model.workspaceTools?.revokeTrust()
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(model.activeDocumentId == draft.id)
        #expect(model.activeDocument?.fileURL == target)
        try #require(await waitForCondition { fixture.gate.hasEntered })
        fixture.gate.release()
        try #require(await waitForCondition { fixture.finished })
        #expect(fixture.trusted == false)
        #expect(fixture.opens == 0)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.isCompanionUnavailable)
    }

    @Test("First standalone save creates its missing language workspace")
    func standaloneFirstTypeScriptSave() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FakeWorkspaceToolsProvider(trustStore: FakeWorkspaceTrustStore(trustedPaths: []))
        let shell = DesktopShellState(openingMode: .asynchronous, workspaceToolsProvider: provider)
        let model = shell.workbenchViewModel
        defer { model.closeWorkspaceTools() }
        shell.newFile()
        let id = try #require(model.activeDocumentId)
        model.editDocument(id, text: "const value = 1;\n")
        #expect(model.hasWorkspaceLsp == false)
        let target = root.appendingPathComponent("first.ts")
        shell.chooseDestination = { _, _ in target }
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(model.activeDocumentId == id)
        #expect(model.activeDocument?.fileURL == target)
        #expect(model.hasWorkspaceLsp)
        #expect(model.languageStatus.state == "local")
    }

    @Test("A late bundled open cannot restore withdrawn demand", arguments: [true, false])
    func lateTypeScriptOpen(disablePlugin: Bool) async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let workspace = try #require(model.languageWorkspace)
        let gate = CompanionLaunchGate()
        defer { gate.release() }
        let path = root.path
        var finished = false
        workspace.typeScriptStartFinishedForTesting = { finished = true }
        workspace.typeScriptLaunchResolver = { _ in
            (.bundled, { _, events in
                gate.wait()
                return try LanguageServerSession.open(language: "html", workspaceRoot: path,
                    filePath: nil, toolsDir: nil, listener: events)
            })
        }
        model.presentDocument(try makeSavedDocument(id: "pending", fileName: "pending.ts",
            path: root.appendingPathComponent("pending.ts"), text: "const value = 1;\n"))
        try #require(await waitForCondition { gate.hasEntered })
        if disablePlugin { plugins.setEnabled(false, for: .typescript) }
        else { model.closeTab("pending") }
        workspace.refresh()
        gate.release()
        try #require(await waitForCondition { finished })
        #expect(workspace.managedSession(for: .typescript) == nil)
        #expect(model.languageStatus.state != "loading")
    }

    @Test("Bundled TypeScript follows demand and plugin transitions")
    func bundledTypeScriptDemandTransitions() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let workspace = try #require(model.languageWorkspace)
        let path = root.path
        workspace.typeScriptLaunchResolver = { _ in
            (.bundled, { _, events in
                try LanguageServerSession.open(language: "html", workspaceRoot: path,
                    filePath: nil, toolsDir: nil, listener: events)
            })
        }
        for name in ["first.ts", "second.jsx"] {
            model.presentDocument(try makeSavedDocument(id: name, fileName: name,
                path: root.appendingPathComponent(name), text: "const value = 1;\n"))
        }
        try #require(await waitForCondition { workspace.managedSession(for: .typescript) != nil })
        let retained = try #require(workspace.managedSession(for: .typescript))
        await model.workspaceTools?.revokeTrust()
        #expect(workspace.managedSession(for: .typescript) === retained)
        model.closeTab("first.ts")
        #expect(workspace.managedSession(for: .typescript) === retained)
        plugins.setEnabled(false, for: .typescript)
        workspace.refresh()
        #expect(workspace.managedSession(for: .typescript) == nil)
        #expect(model.languageStatus.state == "local")
        plugins.setEnabled(true, for: .typescript)
        workspace.refresh()
        try #require(await waitForCondition { workspace.managedSession(for: .typescript) != nil })
        #expect(workspace.managedSession(for: .typescript) !== retained)
        model.closeTab("second.jsx")
        #expect(workspace.managedSession(for: .typescript) == nil)
    }

    @Test("Revocation and retry discard external TypeScript sessions", arguments: ["ts", "tsx", "js", "jsx"])
    func externalTypeScriptRevocation(extensionName: String) async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let workspace = try #require(model.languageWorkspace)
        let path = root.path
        // An in-process HTML session supplies callbacks without executing a tool.
        workspace.typeScriptLaunchResolver = { trusted in
            guard trusted else { return nil }
            return (.home, { _, events in
                try LanguageServerSession.open(language: "html", workspaceRoot: path,
                    filePath: nil, toolsDir: nil, listener: events)
            })
        }
        let name = "demand.\(extensionName)"
        model.presentDocument(try makeSavedDocument(id: name, fileName: name,
            path: root.appendingPathComponent(name), text: "const value = 1;\n"))
        try #require(await waitForCondition { workspace.managedSession(for: .typescript) != nil })
        let retained = try #require(workspace.managedSession(for: .typescript))
        let oldEvents = try #require(workspace.companionEventsForTesting(family: .typescript))
        await model.workspaceTools?.revokeTrust()
        #expect(workspace.managedSession(for: .typescript) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.isCompanionUnavailable)
        oldEvents.status(state: "ready", detail: "late", attempt: 0, delaySeconds: 0)
        await Task.yield()
        #expect(model.languageStatus.state == "local")
        model.retryLanguageService()
        #expect(await waitForCondition { model.languageStatus.state == "local" })
        #expect(workspace.managedSession(for: .typescript) == nil)
        withExtendedLifetime(retained) {}
    }

    @Test("TypeScript tools are not probed without saved enabled demand", arguments: ["ts", "tsx", "js", "jsx"])
    func typeScriptRequiresSavedEnabledDemand(extensionName: String) async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let workspace = try #require(model.languageWorkspace)
        var probes: [String] = []
        workspace.companionBinaryProbe = { language in
            probes.append(language)
            return false
        }

        let name = "demand.\(extensionName)"
        let saved = try makeSavedDocument(
            id: name, fileName: name, path: root.appendingPathComponent(name),
            text: "const value = 1;\n"
        )
        model.presentDocument(saved)
        #expect(probes.isEmpty)
        #expect(workspace.managedSession(for: saved.documentLanguage) == nil)
        #expect(model.languageStatus.state == "local")
        model.closeTab(name)

        plugins.setEnabled(true, for: .typescript)
        var draft = WorkbenchDocument(id: "draft", fileName: name)
        draft.editableText = "const value = 1;\n"
        model.presentDocument(draft)
        #expect(probes.isEmpty)
        #expect(workspace.managedSession(for: draft.documentLanguage) == nil)
        #expect(model.languageStatus.state == "local")

        model.presentDocument(saved)
        #expect(probes.isEmpty)
        #expect(workspace.managedSession(for: saved.documentLanguage) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.isCompanionUnavailable)
    }

    @Test("HTML and CSS alone never probe TypeScript tools")
    func markupDoesNotDemandTypeScript() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        let workspace = try #require(model.languageWorkspace)
        var probes: [String] = []
        workspace.companionBinaryProbe = { language in
            probes.append(language)
            return false
        }
        for name in ["index.html", "app.css"] {
            model.presentDocument(try makeSavedDocument(
                id: name, fileName: name, path: root.appendingPathComponent(name), text: ""
            ))
        }
        #expect(probes.isEmpty)
        #expect(workspace.managedSession(for: .typescript) == nil)
        #expect(workspace.managedSession(for: .html) != nil)
        #expect(workspace.managedSession(for: .css) != nil)
    }

    @Test("Untrusted workspaces without a bundle remain local despite fallback candidates")
    func untrustedWorkspaceAllowsInProcessOnly() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)

        let model = WorkbenchViewModel(pluginPreferences: plugins)
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)

        let htmlURL = root.appendingPathComponent("index.html")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        #expect(reported, "In-process HTML/CSS diagnostics should work without trust")
        #expect(model.languageWorkspace?.managedSession(for: .html) != nil)
        #expect(model.languageWorkspace?.managedSession(for: .css) != nil)
        #expect(model.languageStatus.state == "ready")

        let workspace = try #require(model.languageWorkspace)
        let fixture = try MissingBundleTypeScriptFixture(root: root)
        defer { fixture.gate.release() }
        fixture.install(on: workspace)

        let tsURL = root.appendingPathComponent("app.ts")
        let tsSource = "const value: number = 'x';\nconst chain = \"abc\"\n  .trim()\n  .toUpperCase()\n  .\n"
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL,
            text: tsSource
        ))
        #expect(model.languageWorkspace?.session == nil)
        #expect(!model.languageStatus.requiresWorkspaceTrust)
        try #require(await waitForCondition { fixture.gate.hasEntered })
        #expect(FileManager.default.isExecutableFile(atPath: fixture.homeCandidate.path))
        #expect(FileManager.default.isExecutableFile(atPath: fixture.pathCandidate.path))
        fixture.gate.release()
        try #require(await waitForCondition { fixture.finished })
        #expect(fixture.trusted == false)
        #expect(fixture.opens == 0)
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.isCompanionUnavailable)

        let sqlURL = root.appendingPathComponent("query.sql")
        model.presentDocument(try makeSavedDocument(
            id: "query.sql", fileName: "query.sql", path: sqlURL,
            text: "SELECT * FROM\n"
        ))
        #expect(model.languageWorkspace?.managedSession(for: .sql) == nil)
        #expect(!model.issues.contains { $0.source == "SQL" })
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)
        #expect(model.languageStatus.detail.hasPrefix("Trust this workspace to use "))
        #expect(!model.languageStatus.isCompanionUnavailable)
    }

    @Test("Disabling the TypeScript plugin leaves HTML and CSS sessions untouched")
    func typescriptPluginIsolation() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        // Keep the TypeScript tool unavailable deterministically.
        model.languageWorkspace?.companionBinaryProbe = { _ in false }

        let htmlURL = root.appendingPathComponent("index.html")
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(reported)

        let htmlSession = try #require(model.languageWorkspace?.managedSession(for: .html))
        let cssSession = try #require(model.languageWorkspace?.managedSession(for: .css))
        let htmlID = ObjectIdentifier(htmlSession as AnyObject)
        let cssID = ObjectIdentifier(cssSession as AnyObject)

        let tsURL = root.appendingPathComponent("app.ts")
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL,
            text: "const value: number = 'x';\n"
        ))

        // TypeScript ships disabled: no session and the disabled local status.
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.detail == "The TypeScript plugin is disabled.")
        #expect(model.languageStatus.providerName.isEmpty)
        #expect(!model.languageStatus.isCompanionUnavailable)

        // Enabling refreshes status; tsgo is unavailable so local highlighting stays.
        plugins.setEnabled(true, for: .typescript)
        let unavailable = await waitForCondition {
            model.languageStatus.isCompanionUnavailable && model.languageStatus.providerName == "tsgo"
        }
        #expect(unavailable, "Status \(model.languageStatus)")
        #expect(model.languageStatus.state == "local")
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        #expect(model.effectiveLanguage(for: DocumentLanguage.typescript) == .typescript)

        // HTML and CSS sessions and diagnostics are unaffected by the toggle.
        let htmlAfter = try #require(model.languageWorkspace?.managedSession(for: .html))
        let cssAfter = try #require(model.languageWorkspace?.managedSession(for: .css))
        #expect(ObjectIdentifier(htmlAfter as AnyObject) == htmlID)
        #expect(ObjectIdentifier(cssAfter as AnyObject) == cssID)
        #expect(model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path })
        #expect(model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path })

        // Disabling restores the disabled local status without touching sessions.
        plugins.setEnabled(false, for: .typescript)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.detail == "The TypeScript plugin is disabled.")
        #expect(!model.languageStatus.isCompanionUnavailable)
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        let htmlFinal = try #require(model.languageWorkspace?.managedSession(for: .html))
        #expect(ObjectIdentifier(htmlFinal as AnyObject) == htmlID)
    }

    @Test("Revoking trust keeps HTML/CSS and bundled tsgo active and revokes SQL")
    func trustRevocationStopsExternalCompanionServers() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        model.languageWorkspace?.companionBinaryProbe = { _ in false }

        let htmlURL = root.appendingPathComponent("index.html")
        let cssURL = root.appendingPathComponent("app.css")
        let sqlURL = root.appendingPathComponent("query.sql")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(reported)

        model.presentDocument(try makeSavedDocument(
            id: "query.sql", fileName: "query.sql", path: sqlURL,
            text: "SELECT * FROM\n"
        ))
        let unavailable = await waitForCondition {
            model.languageStatus.isCompanionUnavailable
                && ["SQL", "PostgreSQL", "sqls"].contains(model.languageStatus.providerName)
        }
        try #require(unavailable)
        let workspace = try #require(model.languageWorkspace)

        await model.workspaceTools?.revokeTrust()
        #expect(workspace.managedSession(for: .html) != nil)
        #expect(workspace.managedSession(for: .css) != nil)

        #expect(workspace.managedSession(for: .sql) == nil)
        #expect(model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path })
        #expect(model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path })
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)
        #expect(model.languageStatus.detail.hasPrefix("Trust this workspace to use "))
        #expect(!model.languageStatus.isCompanionUnavailable)
    }

    @Test("Stopping the workspace tears down every companion session and clears diagnostics")
    func workspaceStopTearsDownCompanionSessions() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        let workspace = try #require(model.languageWorkspace)

        let htmlURL = root.appendingPathComponent("index.html")
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL,
            text: "<div><p>open</div>\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL,
            text: ".btn{color:var(--brand);padding:0px;}\n"
        ))
        let reported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
                && model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(reported)

        workspace.stop()
        #expect(workspace.managedSession(for: .html) == nil)
        #expect(workspace.managedSession(for: .css) == nil)
        #expect(workspace.session == nil)
        #expect(!model.issues.contains { $0.source == "HTML" || $0.source == "CSS" })
        #expect(model.languageStatus.state == "idle")
        #expect(model.lspService is LocalLanguageService)

        model.closeWorkspaceTools()
    }

    // MARK: - Unavailable external tools

    @Test("Unavailable tsgo and SQL fall back to local highlighting without crashing")
    func unavailableExternalToolsFallback() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        defer { model.closeWorkspaceTools() }
        model.languageWorkspace?.companionBinaryProbe = { _ in false }

        let tsURL = root.appendingPathComponent("app.ts")
        let tsText = "const value: number = 'x';\n"
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL, text: tsText
        ))

        let tsStatus = await waitForCondition {
            model.languageStatus.isCompanionUnavailable && model.languageStatus.providerName == "tsgo"
        }
        #expect(tsStatus, "Status \(model.languageStatus)")
        #expect(model.languageStatus.state == "local")
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        let tsDocument = try #require(model.documents["app.ts"])
        #expect(model.effectiveLanguage(for: tsDocument) == .typescript)
        #expect(tsDocument.codeLines.flatMap(\.tokens).contains { $0.kind != .plain })
        let tsLsp = model.lspDocument(for: "app.ts", text: tsText)
        #expect(try await model.lspService.completion(at: 0, character: 0, in: tsLsp, reason: .automatic).items.isEmpty)

        let sqlURL = root.appendingPathComponent("report.sql")
        model.presentDocument(try makeSavedDocument(
            id: "report.sql", fileName: "report.sql", path: sqlURL,
            text: "SELECT * FROM\n"
        ))
        let sqlStatus = await waitForCondition {
            model.languageStatus.isCompanionUnavailable
                && ["SQL", "PostgreSQL", "sqls"].contains(model.languageStatus.providerName)
        }
        #expect(sqlStatus, "Status \(model.languageStatus)")
        #expect(model.languageStatus.state == "local")
        #expect(model.languageWorkspace?.managedSession(for: .sql) == nil)
        #expect(!model.issues.contains { $0.source == "TypeScript" || $0.source == "SQL" })
    }

    // MARK: - Companion diagnostics isolation

    @Test("Local companion validation never overwrites live session diagnostics")
    func companionDiagnosticsPreserveLiveSessionReports() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }
        model.companionDiagnostics.debounce = .milliseconds(10)
        model.projectXML.debounce = .milliseconds(10)

        let htmlURL = root.appendingPathComponent("index.html")
        let htmlText = "<div id=\"hero\"><a href=\"#hero\">go</a><p>open</div>\n"
        model.presentDocument(try makeSavedDocument(
            id: "index", fileName: "index.html", path: htmlURL, text: htmlText
        ))
        let htmlReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
        }
        try #require(htmlReported)
        let liveHTML = try #require(model.issues.first { $0.source == "HTML" && $0.path == htmlURL.path })
        let htmlDocument = try #require(model.documents["index"])

        // Re-running the local validator must not clear the live HTML report.
        model.companionDiagnostics.documentChanged(htmlDocument)
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.issues.contains { $0.id == liveHTML.id && $0.message == liveHTML.message })

        let cssURL = root.appendingPathComponent("app.css")
        let cssText = ".btn{color:var(--brand);padding:0px;}\n"
        model.presentDocument(try makeSavedDocument(
            id: "app", fileName: "app.css", path: cssURL, text: cssText
        ))
        let cssReported = await waitForCondition {
            model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        try #require(cssReported)
        let liveCSS = try #require(model.issues.first { $0.source == "CSS" && $0.path == cssURL.path })
        let cssDocument = try #require(model.documents["app"])

        model.companionDiagnostics.documentChanged(cssDocument)
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.issues.contains { $0.id == liveCSS.id && $0.message == liveCSS.message })

        // Synthetic live TypeScript and SQL reports must survive document changes
        // and closure handling from the local companion service.
        let tsURL = root.appendingPathComponent("app.ts")
        let sqlURL = root.appendingPathComponent("report.sql")
        let liveTS = WorkbenchDiagnostic(
            id: "lsp|typescript|\(tsURL.path)|1|0",
            code: "TS2322",
            message: "Type 'string' is not assignable to type 'number'.",
            fileName: "app.ts",
            line: 1,
            source: "TypeScript",
            path: tsURL.path
        )
        let liveSQL = WorkbenchDiagnostic(
            id: "lsp|sql|\(sqlURL.path)|1|0",
            code: "SQL001",
            message: "Relation does not exist.",
            fileName: "report.sql",
            line: 1,
            source: "SQL",
            path: sqlURL.path
        )
        model.issues.append(contentsOf: [liveTS, liveSQL])
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL, text: "const value: number = 'x';\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "report.sql", fileName: "report.sql", path: sqlURL, text: "SELECT * FROM\n"
        ))
        try? await Task.sleep(for: .milliseconds(120))
        #expect(model.issues.contains { $0.id == liveTS.id })
        #expect(model.issues.contains { $0.id == liveSQL.id })
        #expect(model.issues.contains { $0.id == liveHTML.id })
        #expect(model.issues.contains { $0.id == liveCSS.id })

        // Closing the CSS document through the local service must preserve the
        // live session report (LanguageWorkspace owns closing that document).
        model.companionDiagnostics.documentClosed("app", document: cssDocument)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.issues.contains { $0.id == liveCSS.id })
    }

    // MARK: - Routing

    @Test("MultiLanguageLspService routes normalized language identifiers")
    func multiLanguageRoutingNormalizesLanguageIDs() async throws {
        let cssService = RecordingLanguageService(label: "css")
        let csharpService = RecordingLanguageService(label: "csharp")
        let router = MultiLanguageLspService(services: [
            "css": cssService,
            "csharp": csharpService,
        ])

        func items(_ languageId: String) async throws -> [String] {
            let document = LspDocument(
                uri: "file:///tmp/sample",
                languageId: languageId,
                version: 1,
                text: ""
            )
            return try await router.completion(at: 0, character: 0, in: document, reason: .explicit)
                .items.map(\.label)
        }

        #expect(try await items("scss") == ["css"])
        #expect(try await items("C#") == ["csharp"])
        #expect(try await items("rust").isEmpty)
        let unknown = LspDocument(uri: "file:///tmp/sample", languageId: "rust", version: 1, text: "")
        #expect(try await router.hover(at: 0, character: 0, in: unknown) == nil)
        #expect(try await router.definition(at: 0, character: 0, in: unknown).isUnsupported)
    }

    // MARK: - Review regressions

    @Test("In-process HTML and CSS sessions start immediately in ready state without loading flash")
    func inProcessSessionsStartReadyWithoutLoadingFlash() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let htmlURL = root.appendingPathComponent("page.html")
        model.presentDocument(try makeSavedDocument(
            id: "page.html", fileName: "page.html", path: htmlURL, text: "<div>hi</div>\n"
        ))
        #expect(model.languageStatus.state == "ready")
        #expect(model.languageStatus.providerName == "Built-in")

        let cssURL = root.appendingPathComponent("site.css")
        model.presentDocument(try makeSavedDocument(
            id: "site.css", fileName: "site.css", path: cssURL, text: ".a { color: red; }\n"
        ))
        #expect(model.languageStatus.state == "ready")
        #expect(model.languageStatus.providerName == "Biome")
    }

    @Test("SQL providerName matches Rust routing priority across sqls and postgres configs")
    func sqlProviderNameFollowsConfigRouting() throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = root.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)

        func installStub(_ name: String) throws {
            let dir = tools.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let bin = dir.appendingPathComponent(name)
            try Data("#!/bin/sh\n".utf8).write(to: bin)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }
        try installStub("postgres-language-server")
        try installStub("sqls")

        let wsDefault = root.appendingPathComponent("ws-default", isDirectory: true)
        try FileManager.default.createDirectory(at: wsDefault, withIntermediateDirectories: true)
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsDefault.path,
            filePath: wsDefault.appendingPathComponent("query.sql").path,
            toolsDirectory: tools.path
        ) == "PostgreSQL")

        let wsSqls = root.appendingPathComponent("ws-sqls", isDirectory: true)
        try FileManager.default.createDirectory(at: wsSqls, withIntermediateDirectories: true)
        try Data("connections: []\n".utf8).write(to: wsSqls.appendingPathComponent("sqls.yml"))
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsSqls.path,
            filePath: wsSqls.appendingPathComponent("query.sql").path,
            toolsDirectory: tools.path
        ) == "sqls")
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsSqls.path,
            filePath: wsSqls.appendingPathComponent("query.pgsql").path,
            toolsDirectory: tools.path
        ) == "PostgreSQL")

        let wsPg = root.appendingPathComponent("ws-pg", isDirectory: true)
        try FileManager.default.createDirectory(at: wsPg, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: wsPg.appendingPathComponent("postgres-language-server.jsonc"))
        try Data("connections: []\n".utf8).write(to: wsPg.appendingPathComponent("sqls.yml"))
        #expect(CompanionLspService.providerName(
            for: .sql,
            workspaceRoot: wsPg.path,
            filePath: wsPg.appendingPathComponent("query.sql").path,
            toolsDirectory: tools.path
        ) == "PostgreSQL")
    }

    @Test("Async failed status detaches dead companion session")
    func asyncFailureDetachesDeadCompanionSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let htmlURL = root.appendingPathComponent("fail.html")
        model.presentDocument(try makeSavedDocument(
            id: "fail.html", fileName: "fail.html", path: htmlURL, text: "<div>hi</div>\n"
        ))
        let workspace = try #require(model.languageWorkspace)
        let events = try #require(workspace.companionEventsForTesting(family: .html))
        #expect(workspace.managedSession(for: .html) != nil)

        workspace.receiveCompanion(
            events,
            family: .html,
            state: "failed",
            detail: "boom",
            attempt: 0,
            delay: 0
        )
        #expect(workspace.managedSession(for: .html) == nil)
        #expect(model.languageStatus.state == "failed")
        #expect(model.languageStatus.detail == "boom")
    }

    @Test("CompletionController and QuickInfoController drive live HTML and CSS sessions end-to-end")
    func liveCompletionAndQuickInfoForHtmlAndCss() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkbenchViewModel()
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)

        let htmlURL = root.appendingPathComponent("page.html")
        model.presentDocument(try makeSavedDocument(
            id: "page.html", fileName: "page.html", path: htmlURL,
            text: "<div aria-label=\"hi\"></div>"
        ))
        let completion = CompletionController(service: model.lspService, debounce: .zero)
        let quickInfo = QuickInfoController(service: model.lspService, hoverDebounce: .zero)

        let htmlTag = "<di"
        model.editDocument("page.html", text: htmlTag)
        completion.update(document: model.lspDocument(for: "page.html", text: htmlTag), caretUTF16Location: htmlTag.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "div" })

        let htmlAttr = "<div "
        completion.dismiss()
        model.editDocument("page.html", text: htmlAttr)
        completion.update(document: model.lspDocument(for: "page.html", text: htmlAttr), caretUTF16Location: htmlAttr.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "class" })

        let htmlClose = "<div></"
        completion.dismiss()
        model.editDocument("page.html", text: htmlClose)
        completion.update(document: model.lspDocument(for: "page.html", text: htmlClose), caretUTF16Location: htmlClose.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label.contains("/div") })

        let htmlHoverText = "<div aria-label=\"hi\"></div>"
        model.editDocument("page.html", text: htmlHoverText)
        let ariaHyphen = (htmlHoverText as NSString).range(of: "-").location
        quickInfo.pointerDidHover(
            characterOffset: ariaHyphen,
            document: model.lspDocument(for: "page.html", text: htmlHoverText)
        )
        #expect(await waitForCondition { quickInfo.anchor?.symbol == "aria-label" })

        let tokensURL = root.appendingPathComponent("tokens.css")
        let cssURL = root.appendingPathComponent("app.css")
        model.presentDocument(try makeSavedDocument(
            id: "tokens.css", fileName: "tokens.css", path: tokensURL,
            text: ":root { --brand: #112233; }\n"
        ))
        model.presentDocument(try makeSavedDocument(
            id: "app.css", fileName: "app.css", path: cssURL,
            text: ".btn { background-color: var(--brand); }"
        ))
        completion.setService(model.lspService)
        quickInfo.setService(model.lspService)

        let bgText = ".btn { background-c"
        model.editDocument("app.css", text: bgText)
        completion.update(document: model.lspDocument(for: "app.css", text: bgText), caretUTF16Location: bgText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "background-color" })

        let varText = ".btn { color: var(--br"
        completion.dismiss()
        model.editDocument("app.css", text: varText)
        completion.update(document: model.lspDocument(for: "app.css", text: varText), caretUTF16Location: varText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "--brand" })

        let atText = "@me"
        completion.dismiss()
        model.editDocument("app.css", text: atText)
        completion.update(document: model.lspDocument(for: "app.css", text: atText), caretUTF16Location: atText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "@media" })
        if let mediaIndex = completion.items.firstIndex(where: { $0.label == "@media" }) {
            completion.select(index: mediaIndex)
            #expect(completion.accept()?.resultingText == "@media")
        }

        let pseudoText = "a:hov"
        completion.dismiss()
        model.editDocument("app.css", text: pseudoText)
        completion.update(document: model.lspDocument(for: "app.css", text: pseudoText), caretUTF16Location: pseudoText.utf16.count)
        #expect(await waitForCondition { completion.isPresented })
        #expect(completion.items.contains { $0.label == "hover" })

        let cssHoverText = ".btn { background-color: var(--brand); }"
        model.editDocument("app.css", text: cssHoverText)
        let bgHyphen = (cssHoverText as NSString).range(of: "background-color").location + 10
        quickInfo.pointerDidHover(
            characterOffset: bgHyphen,
            document: model.lspDocument(for: "app.css", text: cssHoverText)
        )
        #expect(await waitForCondition { quickInfo.isPresented && quickInfo.anchor?.symbol == "background-color" })

        let brandPos = (cssHoverText as NSString).range(of: "--brand").location
        quickInfo.pointerDidHover(
            characterOffset: brandPos,
            document: model.lspDocument(for: "app.css", text: cssHoverText)
        )
        #expect(await waitForCondition { quickInfo.isPresented && quickInfo.anchor?.symbol == "--brand" })
    }

    @Test("Standalone HTML and CSS files start in-process LSP without enabling Roslyn or SQL")
    func standaloneFilesEnableInProcessOnly() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)

        let htmlURL = root.appendingPathComponent("standalone.html")
        let cssURL = root.appendingPathComponent("standalone.css")
        let tsURL = root.appendingPathComponent("standalone.ts")
        let sqlURL = root.appendingPathComponent("standalone.sql")
        let csURL = root.appendingPathComponent("Standalone.cs")
        try Data("<div><p>open</div>\n".utf8).write(to: htmlURL)
        try Data(".a { padding: 0px; }\n".utf8).write(to: cssURL)
        try Data("const n: number = 'x';\n".utf8).write(to: tsURL)
        try Data("SELECT * FROM\n".utf8).write(to: sqlURL)
        try Data("class Standalone {}\n".utf8).write(to: csURL)

        let model = WorkbenchViewModel(pluginPreferences: plugins)
        let provider = FakeWorkspaceToolsProvider(trustStore: FakeWorkspaceTrustStore(trustedPaths: []))
        let shell = DesktopShellState(
            workbenchViewModel: model,
            workspaceToolsProvider: provider,
            workspaceToolsStorageDirectory: root.path
        )
        defer { model.closeWorkspaceTools() }

        shell.openStandaloneDocument(at: htmlURL)
        let htmlReported = await waitForCondition {
            model.issues.contains { $0.source == "HTML" && $0.path == htmlURL.path }
        }
        #expect(htmlReported, "Standalone HTML should emit live diagnostics")
        let htmlCompletion = try await model.lspService.completion(
            at: 0, character: 1, in: model.lspDocument(for: "standalone.\(htmlURL.path)", text: "<di"), reason: .explicit
        )
        #expect(!htmlCompletion.items.isEmpty)

        shell.openStandaloneDocument(at: cssURL)
        let cssReported = await waitForCondition {
            model.issues.contains { $0.source == "CSS" && $0.path == cssURL.path }
        }
        #expect(cssReported, "Standalone CSS should emit live diagnostics")

        let workspace = try #require(model.languageWorkspace)
        let fixture = try MissingBundleTypeScriptFixture(root: root)
        defer { fixture.gate.release() }
        fixture.install(on: workspace)

        shell.openStandaloneDocument(at: tsURL)
        #expect(fixture.resolutions == 0)
        #expect(fixture.gate.hasEntered == false)
        #expect(fixture.opens == 0)
        #expect(model.languageWorkspace?.managedSession(for: .typescript) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.isCompanionUnavailable)
        #expect(!model.languageStatus.requiresWorkspaceTrust)

        shell.openStandaloneDocument(at: sqlURL)
        #expect(model.languageWorkspace?.managedSession(for: .sql) == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)

        shell.openStandaloneDocument(at: csURL)
        #expect(model.languageWorkspace?.session == nil)
        #expect(model.languageStatus.state == "local")
        #expect(model.languageStatus.requiresWorkspaceTrust)
    }

    @Test(
        "Live bundled tsgo delivers pull diagnostics, completion, hover and clean shutdown",
        .enabled(if: CompanionLspService.isTypeScriptAvailable)
    )
    func liveBundledTypeScriptSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)
        let model = await makeTrustedModel(root: root, plugins: plugins)
        let shell = await configureLiveTypeScriptOwnership(model: model, root: root)
        defer { withExtendedLifetime(shell) {} }
        defer { model.closeWorkspaceTools() }

        let tsURL = root.appendingPathComponent("app.ts")
        let source = "const x: number = \"oops\";\nconst arr = [1, 2];\narr.\n"
        model.presentDocument(try makeSavedDocument(
            id: "app.ts", fileName: "app.ts", path: tsURL, text: source
        ))

        try #require(await waitForCondition { model.languageWorkspace?.managedSession(for: .typescript) != nil })
        let session = model.languageWorkspace?.managedSession(for: .typescript)
        #expect(session != nil, "Expected bundled tsgo session; status: \(model.languageStatus)")

        let diagnosed = await waitForCondition(timeout: .seconds(15)) {
            model.issues.contains {
                $0.source == "TypeScript"
                    && $0.path == tsURL.path
                    && ($0.code == "2322" || $0.message.localizedCaseInsensitiveContains("not assignable"))
            }
        }
        #expect(diagnosed, "Expected TS2322 pull diagnostic; issues: \(model.issues)")

        let lspDoc = model.lspDocument(for: "app.ts", text: source)
        let completion = try await model.lspService.completion(
            at: 2, character: 4, in: lspDoc, reason: .memberAccess
        )
        let labels = Set(completion.items.map(\.label))
        #expect(labels.contains("push") && labels.contains("length"), "Got completion labels: \(labels.prefix(20))")

        let hover = try await model.lspService.hover(at: 0, character: 6, in: lspDoc)
        #expect(hover != nil, "Expected hover info for `x`")
    }

    @Test(
        "Live bundled tsgo quick actions resolve numeric codes, source actions and filter no-ops",
        .enabled(if: CompanionLspService.isTypeScriptAvailable)
    )
    func liveBundledTypeScriptQuickActions() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let tsconfigURL = root.appendingPathComponent("tsconfig.json")
        let bURL = root.appendingPathComponent("b.ts")
        let aURL = root.appendingPathComponent("a.ts")
        let cleanURL = root.appendingPathComponent("clean.ts")
        let aSource = "import { foo } from './b';\nconst x = bar;\nconsole.log(x);\n"
        let cleanSource = "export const ok = 1;\n"
        try Data("{\"compilerOptions\":{\"noUnusedLocals\":true,\"strict\":true}}".utf8).write(to: tsconfigURL)
        try Data("export const foo = 1;\nexport const bar = 2;\n".utf8).write(to: bURL)
        try Data(aSource.utf8).write(to: aURL)
        try Data(cleanSource.utf8).write(to: cleanURL)

        let (plugins, suiteName) = makePluginStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        plugins.setEnabled(true, for: .typescript)

        // Open as an untrusted folder workspace (real user path).
        let model = WorkbenchViewModel(pluginPreferences: plugins)
        defer { model.closeWorkspaceTools() }
        model.configureWorkspaceLsp(workspaceRoot: root.path, selectedPath: nil)
        let shell = await configureLiveTypeScriptOwnership(model: model, root: root)
        defer { withExtendedLifetime(shell) {} }

        model.presentDocument(try makeSavedDocument(
            id: "a.ts", fileName: "a.ts", path: aURL, text: aSource
        ))
        try #require(await waitForCondition { model.languageWorkspace?.managedSession(for: .typescript) != nil })
        let session = try #require(model.languageWorkspace?.managedSession(for: .typescript))

        let diagnosed = await waitForCondition(timeout: .seconds(15)) {
            let tsIssues = model.issues.filter { $0.source == "TypeScript" && $0.path == aURL.path }
            return tsIssues.contains { $0.code == "6133" } && tsIssues.contains { $0.code == "2304" }
        }
        try #require(diagnosed, "Expected TS6133 and TS2304 diagnostics; got \(model.issues)")

        let barDiags = SourceActions.diagnostics(model.issues, path: aURL.path, at: LspPosition(line: 1, character: 10))
        let barActions = try session.quickActions(path: aURL.path, line: 1, character: 10, diagnostics: barDiags)
        let firstBar = try #require(barActions.first, "Expected quickfix for missing bar")
        #expect(firstBar.title.localizedCaseInsensitiveContains("Update import"), "Got \(barActions)")
        #expect(firstBar.description == "quickfix")
        let barChanges = try session.reviewAction(path: aURL.path, payload: firstBar.payload)
        try session.validateReview(changes: barChanges)
        #expect(barChanges.first?.after.contains("bar") == true)
        #expect(barChanges.first?.after.contains("import {") == true)

        let fooDiags = SourceActions.diagnostics(model.issues, path: aURL.path, at: LspPosition(line: 0, character: 9))
        let fooActions = try session.quickActions(path: aURL.path, line: 0, character: 9, diagnostics: fooDiags)
        #expect(
            fooActions.contains { $0.title == "Remove Unused Imports" || $0.title == "Organize Imports" },
            "Expected source actions for unused import; got \(fooActions)"
        )
        let removeUnused = try #require(fooActions.first { $0.title == "Remove Unused Imports" })
        let removeChanges = try session.reviewAction(path: aURL.path, payload: removeUnused.payload)
        try session.validateReview(changes: removeChanges)
        #expect(removeChanges.first?.after.contains("foo") == false)

        model.presentDocument(try makeSavedDocument(
            id: "clean.ts", fileName: "clean.ts", path: cleanURL, text: cleanSource
        ))
        let syncedClean = await waitForCondition {
            model.languageWorkspace?.version(for: cleanURL.path, language: .typescript) != nil
        }
        try #require(syncedClean)
        let cleanDocument = try #require(model.documents["clean.ts"])
        let cleanSession = try #require(model.languageWorkspace?.managedSession(for: cleanDocument))
        let cleanActions = try cleanSession.quickActions(path: cleanURL.path, line: 0, character: 0, diagnostics: [])
        #expect(cleanActions.isEmpty, "Expected no-op source actions filtered on clean.ts; got \(cleanActions)")
    }

    @Test(
        "Live bundled SQL server delivers diagnostics and shuts down cleanly",
        .enabled(if: CompanionLspService.bundledCompanionToolsDirectory != nil)
    )
    func liveBundledSqlSession() async throws {
        let root = try makeCompanionRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = await makeTrustedModel(root: root)
        defer { model.closeWorkspaceTools() }

        let sqlURL = root.appendingPathComponent("query.sql")
        model.presentDocument(try makeSavedDocument(
            id: "query.sql", fileName: "query.sql", path: sqlURL,
            text: "SELECT * FORM users;\n"
        ))

        let session = model.languageWorkspace?.managedSession(for: .sql)
        #expect(session != nil, "Expected bundled SQL session; status: \(model.languageStatus)")

        let diagnosed = await waitForCondition(timeout: .seconds(15)) {
            model.issues.contains { $0.source == "SQL" && $0.path == sqlURL.path }
        }
        #expect(diagnosed, "Expected SQL diagnostic; status: \(model.languageStatus), issues: \(model.issues)")
    }
}

private struct RecordingLanguageService: LspService {
    let label: String

    func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        CompletionPage([CompletionItem(label: label, kind: .other)])
    }

    func hover(at line: Int, character: Int, in document: LspDocument) async throws -> QuickInfo? {
        nil
    }
}
