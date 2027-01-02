import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import MinkShell
import SwiftUI
import Testing

// MARK: - Fakes

actor ControllableCodeLensBackend: CodeLensBackend {
    typealias Provider = @Sendable ([CodeLensBackendSite]) -> [CodeLensBackendCount]

    private var provider: Provider
    private var holdsResponses: Bool
    private(set) var requests: [[CodeLensBackendSite]] = []
    private(set) var cancellationCount = 0
    private(set) var completedRequests = 0

    private var pendingSites: [[CodeLensBackendSite]] = []
    private var pendingContinuations: [CheckedContinuation<[CodeLensBackendCount], Error>] = []

    init(holdsResponses: Bool = false, provider: @escaping Provider) {
        self.holdsResponses = holdsResponses
        self.provider = provider
    }

    func usageCounts(
        declarations: [CodeLensBackendSite]
    ) async throws -> [CodeLensBackendCount] {
        requests.append(declarations)
        defer { completedRequests += 1 }
        if holdsResponses {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    pendingSites.append(declarations)
                    pendingContinuations.append(continuation)
                }
            } onCancel: {
                Task { await self.recordCancellation() }
            }
        }
        return provider(declarations)
    }

    private func recordCancellation() {
        cancellationCount += 1
    }

    func setHolds(_ holds: Bool) {
        holdsResponses = holds
    }

    func setProvider(_ provider: @escaping Provider) {
        self.provider = provider
    }

    func waitForRequests(_ count: Int) async {
        while requests.count < count {
            await Task.yield()
        }
    }

    func waitForPending(_ count: Int) async {
        while pendingContinuations.count < count {
            await Task.yield()
        }
    }

    func requestSites(at index: Int) -> [CodeLensBackendSite] {
        requests.indices.contains(index) ? requests[index] : []
    }

    func pendingRequestSites(at index: Int) -> [CodeLensBackendSite] {
        pendingSites.indices.contains(index) ? pendingSites[index] : []
    }

    func resumePending(at index: Int = 0) {
        guard pendingContinuations.indices.contains(index) else { return }
        let sites = pendingSites.remove(at: index)
        let continuation = pendingContinuations.remove(at: index)
        continuation.resume(returning: provider(sites))
    }

    func resumePending(at index: Int = 0, with counts: [CodeLensBackendCount]) {
        guard pendingContinuations.indices.contains(index) else { return }
        pendingSites.remove(at: index)
        let continuation = pendingContinuations.remove(at: index)
        continuation.resume(returning: counts)
    }

    func pendingCount() -> Int { pendingContinuations.count }

    func releaseResponses() {
        // Disable holding before draining so requests arriving after cleanup cannot get stuck.
        holdsResponses = false
        while !pendingContinuations.isEmpty { resumePending() }
    }
}

actor RecordingNavigationLspService: LspService {
    struct ImplementationCall: Sendable, Equatable {
        let line: Int
        let character: Int
        let documentText: String
    }

    private(set) var implementationCalls: [ImplementationCall] = []

    func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        CompletionPage([])
    }

    func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo? {
        nil
    }

    func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        implementationCalls.append(
            ImplementationCall(
                line: line,
                character: character,
                documentText: document.text
            )
        )
        return SymbolNavigationResult(targets: [], originSymbol: "")
    }

    func waitForImplementationCalls(_ count: Int) async {
        while implementationCalls.count < count {
            await Task.yield()
        }
    }
}

func makeCodeLensCounts(
    site: CodeLensBackendSite,
    references: CodeLensCountState,
    implementations: CodeLensCountState,
    requestedVersion: Int? = nil,
    currentVersion: Int? = nil,
    range: LspRange? = nil,
    path: String? = nil
) -> CodeLensBackendCount {
    let requested = requestedVersion ?? site.documentVersion
    return CodeLensBackendCount(
        id: site.id,
        path: path ?? site.path,
        range: range ?? site.range,
        requestedVersion: requested,
        currentVersion: currentVersion ?? requested,
        message: "",
        references: references,
        implementations: implementations
    )
}

func confirmedCodeLensProvider(
    _ transform: @escaping @Sendable (CodeLensBackendSite) -> (CodeLensCountState, CodeLensCountState)
) -> ControllableCodeLensBackend.Provider {
    { sites in
        sites.map { site in
            let (references, implementations) = transform(site)
            return makeCodeLensCounts(
                site: site,
                references: references,
                implementations: implementations
            )
        }
    }
}

private let repositorySource = """
namespace Harbor.Core.Repositories;
/// <summary>Provides asynchronous access to customer orders.</summary>
public interface IOrderRepository
{
    Task<Order?> FindAsync(Guid id);
    Task SaveAsync(Order order);
}
"""

@MainActor
private func makeRepositoryModel(
    lspService: any LspService = MockLspService(),
    recoveryRevision: Int = 3
) throws -> (WorkbenchViewModel, WorkbenchDocument) {
    let document = try makeWorkbenchDocument(
        id: "IOrderRepository.cs",
        fileName: "IOrderRepository.cs",
        source: repositorySource,
        path: orderRepositoryPath,
        recoveryRevision: recoveryRevision
    )
    let model = makeWorkbenchModel(
        documents: [document],
        active: document.id,
        lspService: lspService
    )
    return (model, document)
}

// MARK: - Declarations

@Suite("CodeLens declarations (#78)")
@MainActor
struct CodeLensDeclarationBuilderTests {
    @Test("Declarations attach to identifier ranges without changing source text or lines")
    func declarationsMatchOutline() {
        let declarations = CodeLensDeclarationBuilder.declarations(
            text: repositorySource,
            path: orderRepositoryPath,
            version: 1
        )
        #expect(declarations.map(\.name) == ["IOrderRepository", "FindAsync", "SaveAsync"])
        #expect(declarations.map(\.qualifiedName) == [
            "Harbor.Core.Repositories.IOrderRepository",
            "Harbor.Core.Repositories.IOrderRepository.FindAsync",
            "Harbor.Core.Repositories.IOrderRepository.SaveAsync",
        ])
        let interface = declarations[0]
        #expect(interface.range.start.line == 2)
        #expect(interface.range.start.character == 17)
        #expect(interface.range.end.character == 17 + "IOrderRepository".count)
        let findAsync = declarations[1]
        #expect(findAsync.range.start.line == 4)
        #expect(findAsync.range.start.character == 17)
        #expect(findAsync.range.end.character == 17 + "FindAsync".count)
        #expect(findAsync.anchorAfterLine == 4)
        #expect(declarations.map(\.documentVersion) == [1, 1, 1])

        // Parsing derives annotations only: the source text and line count are
        // untouched, and moving a declaration changes its anchor id/range.
        let moved = """
        namespace Harbor.Core.Repositories;
        /// <summary>Provides asynchronous access to customer orders.</summary>
        public interface IOrderRepository
        {
            Task SaveAsync(Order order);
            Task<Order?> FindAsync(Guid id);
        }
        """
        let movedDeclarations = CodeLensDeclarationBuilder.declarations(
            text: moved,
            path: orderRepositoryPath,
            version: 2
        )
        let movedFind = try! #require(movedDeclarations.first { $0.name == "FindAsync" })
        #expect(movedFind.range.start.line == 5)
        #expect(movedFind.id != findAsync.id)
        #expect(DocumentEditorText.lineStarts(in: moved).count == DocumentEditorText.lineStarts(in: repositorySource).count)
    }
}

// MARK: - Controller

private struct CodeLensOverlayHost: View {
    let model: WorkbenchViewModel
    let id: String

    var body: some View {
        if let document = model.documents[id] {
            CodeLensOverlayView(model: model, document: document)
        }
    }
}

@Suite("CodeLens controller (#78)")
@MainActor
struct CodeLensControllerTests {
    @Test("A reload from disk gives the new editor its CodeLens rows (#1010)")
    func reloadedEditorKeepsLensSpacing() async throws {
        let (model, document) = try makeRepositoryModel()
        model.codeLensController.installBackend(ControllableCodeLensBackend(
            provider: confirmedCodeLensProvider { _ in (.confirmed(1), .confirmed(0)) }
        ))
        let hosting = NSHostingView(rootView: CodeLensOverlayHost(model: model, id: document.id))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func spacing(_ session: DocumentEditorSession) -> Set<Int> {
            (session.textView.layoutManager as? DocumentEditorLayoutManager)?.lensStarts ?? []
        }
        func settle(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(60)
            while !condition(), ContinuousClock.now < deadline {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        let first = model.editorSession(for: document.id)
        try await settle { !spacing(first).isEmpty }
        let before = spacing(first)
        #expect(!before.isEmpty)

        // Added after the last declaration, so none of them moves.
        var changed = document
        changed.editableText = (document.editableText ?? repositorySource) + "\n// edited outside\n"
        model.updateFile(changed, reloaded: true)
        let reloaded = model.editorSession(for: document.id)
        #expect(reloaded !== first)
        try await settle { spacing(reloaded) == before }
        #expect(spacing(reloaded) == before)
    }

    @Test func annotationReservesSpaceWithoutEditingText() {
        let storage = NSTextStorage(string: "first\nsecond")
        let manager = DocumentEditorLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: 400))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)
        let before = manager.boundingRect(forGlyphRange: NSRange(location: 6, length: 1), in: container)
        manager.setLensSpacing(at: [6], height: 21)
        manager.ensureLayout(for: container)
        #expect(manager.boundingRect(forGlyphRange: NSRange(location: 6, length: 1), in: container).minY == before.minY + 21)
        manager.setLensSpacing(at: [], height: 0)
        manager.ensureLayout(for: container)
        #expect(manager.boundingRect(forGlyphRange: NSRange(location: 6, length: 1), in: container) == before)
        #expect(storage.string == "first\nsecond")
    }

    @Test("A declaration shows separate actionable reference and implementation counts that open matching lists")
    func separateActionableCountsRoute() async throws {
        let recording = RecordingNavigationLspService()
        let (model, _) = try makeRepositoryModel(lspService: recording)
        let backend = ControllableCodeLensBackend(
            provider: confirmedCodeLensProvider { site in
                if site.id.contains("FindAsync") {
                    return (.confirmed(2), .confirmed(1))
                }
                if site.id.contains("SaveAsync") {
                    return (.confirmed(0), .confirmed(2))
                }
                return (.confirmed(4), .confirmed(0))
            }
        )
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await waitUntil {
            controller.annotations.first { $0.name == "FindAsync" }?.references == .confirmed(2)
        }
        let findAsync = try #require(controller.annotations.first { $0.name == "FindAsync" })
        #expect(findAsync.references == .confirmed(2))
        #expect(findAsync.implementations == .confirmed(1))
        #expect(findAsync.referencesText == "2 references")
        #expect(findAsync.implementationsText == "1 implementation")
        #expect(findAsync.isCalculating == false)
        #expect(findAsync.segments == [.references(2), .implementations(1)])
        #expect(findAsync.segments.map(\.action) == [.references, .implementations])
        #expect(findAsync.segments.map(\.title) == ["2 references", "1 implementation"])

        // Zero is a confirmed count, not pending.
        let saveAsync = try #require(controller.annotations.first { $0.name == "SaveAsync" })
        #expect(saveAsync.references == .confirmed(0))
        #expect(saveAsync.referencesText == "0 references")
        #expect(saveAsync.implementations == .confirmed(2))

        // Reference count opens the References panel for that declaration.
        let referenceBackend = ControllableReferenceBackend(
            startPages: [makeReferencePage(status: .empty, rows: [], totalRows: 0, totalGroups: 0)]
        )
        model.referencesController.installBackend(referenceBackend)
        controller.activate(annotationId: findAsync.id, action: .references, in: model)
        await referenceBackend.waitForStartRequests(1)
        #expect(model.referencesController.isPresented)
        #expect(model.referencesController.query?.symbolHeaderText == "IOrderRepository.FindAsync(Guid)")
        let referenceQueries = await referenceBackend.startQueries
        let query = try #require(referenceQueries.first)
        #expect(query.path == orderRepositoryPath)
        #expect(query.line == findAsync.range.start.line)
        #expect(query.character == findAsync.range.start.character)
        #expect(!query.includeDeclaration)

        // Implementation count opens the implementation picker path.
        controller.activate(annotationId: findAsync.id, action: .implementations, in: model)
        await recording.waitForImplementationCalls(1)
        let call = try #require(await recording.implementationCalls.first)
        #expect(call.line == findAsync.range.start.line)
        #expect(call.character == findAsync.range.start.character)
        #expect(call.documentText == repositorySource)

        // Pending counts are not actionable.
        controller.activate(annotationId: "missing-id", action: .references, in: model)
        let starts = await referenceBackend.startQueries.count
        #expect(starts == 1)
    }

    @Test("Capped counts remain actionable without claiming an exact count")
    func cappedReferenceTitle() {
        #expect(CodeLensSegment.cappedReferences(99).title == "99+ references")
        #expect(CodeLensSegment.cappedReferences(99).action == .references)
    }

    @Test("Slow lenses stop spinning and accept a late result")
    func slowCount() async throws {
        let (model, _) = try makeRepositoryModel()
        let backend = ControllableCodeLensBackend(holdsResponses: true, provider: confirmedCodeLensProvider { _ in
            (.confirmed(6), .calculating)
        })
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await waitUntil { await backend.pendingCount() == 1 }
        let queued = await backend.pendingCount() == 1
        if !queued {
            controller.dismiss()
            await backend.releaseResponses()
        }
        try #require(queued, "Expected one held CodeLens request within 500 polling iterations")
        await waitUntil { !controller.annotations.contains(where: \.isCalculating) }
        #expect(controller.annotations.count == 3)
        #expect(controller.annotations.contains(where: \.isCalculating) == false)
        #expect(controller.annotations.allSatisfy { !$0.isVisible })
        #expect(controller.annotations.allSatisfy { $0.references == .calculating })
        #expect(await backend.pendingCount() == 1)
        // Keep the response held through every check; nonthrowing expectations allow cleanup on failure.
        await backend.releaseResponses()
        await waitUntil { controller.annotations.first?.references == .confirmed(6) }
        #expect(controller.annotations.first?.referencesText == "6 references")
    }

    @Test("CodeLens response cleanup drains queued requests and permits late arrivals", arguments: [false, true])
    func responseCleanup(requestQueued: Bool) async throws {
        let backend = ControllableCodeLensBackend(holdsResponses: true, provider: { _ in [] })
        let request = requestQueued ? Task { try await backend.usageCounts(declarations: []) } : nil
        await waitUntil(iterations: requestQueued ? 500 : 1) {
            await backend.pendingCount() == 1
        }
        let queued = await backend.pendingCount() == 1
        // Cleanup precedes assertions so even a failed setup drains a late queued request.
        await backend.releaseResponses()
        #expect(queued == requestQueued)
        if let request { #expect(try await request.value.isEmpty) }
        #expect(await backend.pendingCount() == 0)
        let lateRequest = Task { try await backend.usageCounts(declarations: []) }
        await waitUntil { await backend.requests.count == (requestQueued ? 2 : 1) }
        #expect(await backend.pendingCount() == 0)
        await backend.releaseResponses()
        #expect(try await lateRequest.value.isEmpty)
    }

    @Test("An unresolved response cannot leave visible declarations spinning")
    func completedPendingCounts() async throws {
        let (model, _) = try makeRepositoryModel()
        let backend = ControllableCodeLensBackend(provider: confirmedCodeLensProvider { _ in
            (.calculating, .calculating)
        })
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await backend.waitForRequests(1)
        await waitUntil { !controller.annotations.contains(where: \.isCalculating) }
        #expect(!controller.annotations.isEmpty)
        #expect(controller.annotations.allSatisfy { !$0.isVisible && !$0.hasConfirmedCounts })
        await backend.setProvider(confirmedCodeLensProvider { _ in (.confirmed(2), .calculating) })
        controller.refresh(in: model)
        await waitUntil { controller.annotations.first?.references == .confirmed(2) }
        #expect(controller.annotations.first?.referencesText == "2 references")
    }

    @Test("A pending count is distinguishable from a confirmed zero")
    func pendingIsDistinctFromZero() async throws {
        let (model, _) = try makeRepositoryModel()
        let backend = ControllableCodeLensBackend(
            holdsResponses: true,
            provider: confirmedCodeLensProvider { _ in (.confirmed(0), .confirmed(0)) }
        )
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await backend.waitForPending(1)
        let pending = try #require(controller.annotations.first { $0.name == "FindAsync" })
        #expect(pending.references == .calculating)
        #expect(pending.implementations == .calculating)
        #expect(pending.referencesText == nil)
        #expect(pending.implementationsText == nil)
        #expect(pending.segments.isEmpty)
        #expect(pending.isCalculating)
        #expect(pending.isVisible)
        #expect(pending.accessibilitySummary == "Calculating…")
        #expect(pending.references.isConfirmedZero == false)

        await backend.resumePending(at: 0)
        await waitUntil { controller.annotations.first { $0.name == "FindAsync" }?.references == .confirmed(0) }
        let zero = try #require(controller.annotations.first { $0.name == "FindAsync" })
        #expect(zero.references == .confirmed(0))
        #expect(zero.implementations == .confirmed(0))
        #expect(zero.referencesText == "0 references")
        #expect(zero.implementationsText == "0 implementations")
        #expect(zero.references.isConfirmedZero)
        #expect(zero.isCalculating == false)
        #expect(zero.references != .calculating)
    }

    @Test("A moved declaration never inherits a neighbor's count after an edit", arguments: [false, true])
    func movedDeclarationDoesNotInheritNeighborCount(expireProgress: Bool) async throws {
        let sourceV1 = """
        public class OrderService
        {
            public void Alpha() { }
            public void Bravo() { }
        }
        """
        let sourceV2 = """
        public class OrderService
        {
            public void Bravo() { }
            public void Alpha() { }
        }
        """
        let document = try makeWorkbenchDocument(
            id: "OrderService.cs",
            fileName: "OrderService.cs",
            source: sourceV1,
            path: orderServicePath,
            recoveryRevision: 3
        )
        // Fixed counts per declaration name and 1-based line. V1: Alpha line3
        // (2 refs), Bravo line4 (9 refs). V2 swaps them: Bravo line3 (3),
        // Alpha line4 (7). Old neighbor ranges overlap the new declarations.
        let provider: ControllableCodeLensBackend.Provider = { sites in
            sites.map { site in
                let isAlpha = site.id.contains("|OrderService.Alpha|")
                let isLine3 = site.id.hasSuffix("|3:17")
                let references: Int
                if isAlpha {
                    references = isLine3 ? 2 : 7
                } else {
                    references = isLine3 ? 3 : 9
                }
                return makeCodeLensCounts(
                    site: site,
                    references: .confirmed(references),
                    implementations: .confirmed(isAlpha ? 1 : 0)
                )
            }
        }
        let backend = ControllableCodeLensBackend(holdsResponses: true, provider: provider)
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let controller = model.codeLensController
        controller.installBackend(backend)
        do {
            controller.refresh(in: model)
            await waitUntil { await backend.pendingCount() == 1 }
            try #require(await backend.pendingCount() == 1)
            let expectedNames: Set<String> = ["OrderService", "Alpha", "Bravo"]
            try #require(controller.annotations.count == 3)
            try #require(Set(controller.annotations.map(\.name)) == expectedNames)
            let staleAlphaID = try #require(controller.annotations.first { $0.name == "Alpha" }?.id)
            let allCalculatingBeforeEdit = controller.annotations.allSatisfy {
                $0.references == .calculating && $0.implementations == .calculating
            }
            #expect(allCalculatingBeforeEdit)
            #expect(controller.annotations.first { $0.name == "Alpha" }?.anchorLine == 2)

            // Edit while the v1 response is still in flight: the declaration swaps
            // lines. The old response must not attach anywhere.
            model.editDocument(document.id, text: sourceV2)
            controller.refresh(in: model)
            await waitUntil { await backend.pendingCount() == 2 }
            try #require(await backend.pendingCount() == 2)
            let movedIDs = Set(controller.annotations.map(\.id))
            try #require(controller.annotations.count == 3)
            try #require(Set(controller.annotations.map(\.name)) == expectedNames)

            let oldAlphaID = try #require(controller.annotations.first { $0.name == "Alpha" }?.id)
            #expect(controller.annotations.first { $0.name == "Alpha" }?.anchorLine == 3)
            #expect(controller.annotations.first { $0.name == "Bravo" }?.anchorLine == 2)

            // Resume the stale v1 response (old sites were Alpha line3 / Bravo line4).
            await backend.resumePending(at: 0)
            await waitUntil { await backend.completedRequests == 1 }
            try #require(await backend.completedRequests == 1)
            if expireProgress {
                await waitUntil { controller.annotations.allSatisfy { $0.showsProgress == false } }
                #expect(controller.annotations.allSatisfy { $0.showsProgress == false })
            }
            #expect(await backend.pendingCount() == 1)
            #expect(controller.annotations.count == 3)
            #expect(Set(controller.annotations.map(\.name)) == expectedNames)
            #expect(Set(controller.annotations.map(\.id)) == movedIDs)
            #expect(controller.annotation(id: staleAlphaID) == nil)
            // Display progress expires independently of the held backend response.
            let allStillCalculating = controller.annotations.allSatisfy {
                $0.references == .calculating && $0.implementations == .calculating
            }
            #expect(allStillCalculating)
            #expect(controller.annotation(id: oldAlphaID)?.references == .calculating)

            // Resume the v2 response: counts attach to the moved declarations.
            await backend.resumePending(at: 0)
            await waitUntil {
                controller.annotations.first { $0.name == "Alpha" }?.references == .confirmed(7)
            }
            let alpha = try #require(controller.annotations.first { $0.name == "Alpha" })
            let bravo = try #require(controller.annotations.first { $0.name == "Bravo" })
            #expect(alpha.anchorLine == 3)
            #expect(alpha.range.start.line == 3)
            #expect(alpha.references == .confirmed(7))
            #expect(alpha.implementations == .confirmed(1))
            #expect(bravo.anchorLine == 2)
            #expect(bravo.range.start.line == 2)
            #expect(bravo.references == .confirmed(3))
            #expect(bravo.implementations == .confirmed(0))

            let requests = await backend.requests
            #expect(requests.count == 2)
            #expect(requests[0].first { $0.id.contains("Alpha") }?.range.start.line == 2)
            #expect(requests[1].first { $0.id.contains("Alpha") }?.range.start.line == 3)
        } catch {
            controller.dismiss()
            await backend.releaseResponses()
            throw error
        }
        controller.dismiss()
        await backend.releaseResponses()
    }

    @Test("Stale, version-mismatched and range-mismatched responses are discarded")
    func staleGuardsDiscardResponses() async throws {
        let (model, _) = try makeRepositoryModel(recoveryRevision: 3)
        let backend = ControllableCodeLensBackend(
            holdsResponses: false,
            provider: { sites in
                sites.map { site in
                    if site.id.contains(".FindAsync|") {
                        return makeCodeLensCounts(
                            site: site,
                            references: .stale,
                            implementations: .confirmed(1)
                        )
                    }
                    if site.id.contains(".SaveAsync|") {
                        return makeCodeLensCounts(
                            site: site,
                            references: .confirmed(5),
                            implementations: .confirmed(0),
                            requestedVersion: site.documentVersion + 1
                        )
                    }
                    return makeCodeLensCounts(
                        site: site,
                        references: .confirmed(2),
                        implementations: .confirmed(0),
                        range: LspRange(line: 99, startCharacter: 0, endCharacter: 1)
                    )
                }
            }
        )
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await backend.waitForRequests(1)
        try? await Task.sleep(for: .milliseconds(30))
        // Every response failed a guard. No count attached and no request remains.
        #expect(controller.annotations.allSatisfy { !$0.isVisible })
    }

    @Test("Refreshing counts preserves source text, line numbers, caret, selection and scroll offset")
    func refreshPreservesEditorState() async throws {
        let document = try makeWorkbenchDocument(
            id: "IOrderRepository.cs",
            fileName: "IOrderRepository.cs",
            source: repositorySource,
            path: orderRepositoryPath,
            recoveryRevision: 3
        )
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let session = model.editorSession(for: document.id)
        let initialSelection = DocumentEditorText.utf16Selection(
            line: 5,
            column: 12,
            in: repositorySource
        )
        _ = session.loadIfNeeded(
            documentId: document.id,
            text: repositorySource,
            lineEnding: "LF",
            initialLine: 5,
            initialColumn: 12,
            initialScrollOffset: 0,
            isEditable: true,
            zoomPercent: 100,
            initialSelection: initialSelection,
            language: .csharp
        )
        model.updateScrollOffset(42, for: document.id)
        let textBefore = session.textView.string
        let selectionBefore = session.textView.selectedRange()
        let scrollBefore = model.activeDocument?.scrollOffset
        let lineStartsBefore = DocumentEditorText.lineStarts(in: textBefore)
        let outlineLinesBefore = model.outline(for: document.id).entries.map(\.line)

        let backend = ControllableCodeLensBackend(
            provider: confirmedCodeLensProvider { site in
                if site.id.contains(".FindAsync|") {
                    return (.confirmed(2), .confirmed(1))
                }
                return (.confirmed(0), .confirmed(0))
            }
        )
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await waitUntil {
            controller.annotations.first { $0.name == "FindAsync" }?.references == .confirmed(2)
        }
        #expect(session.textView.string == textBefore)
        #expect(session.textView.selectedRange() == selectionBefore)
        #expect(model.activeDocument?.scrollOffset == scrollBefore)
        #expect(model.activeDocument?.editableText == repositorySource)
        #expect(DocumentEditorText.lineStarts(in: session.textView.string) == lineStartsBefore)
        #expect(model.outline(for: document.id).entries.map(\.line) == outlineLinesBefore)
        #expect(session.undoManager.canUndo == false)

        // Unchanged declarations should be available synchronously without a second query.
        controller.refresh(in: model)
        #expect(controller.annotations.first { $0.name == "FindAsync" }?.references == .confirmed(2))
        #expect(await backend.requests.count == 1)
        #expect(session.textView.string == textBefore)
        #expect(session.textView.selectedRange() == selectionBefore)
        #expect(model.activeDocument?.scrollOffset == scrollBefore)
        #expect(DocumentEditorText.lineStarts(in: session.textView.string) == lineStartsBefore)
    }

    @Test("Reference counts are actionable while implementations are deferred")
    func independentReferences() async throws {
        let (model, _) = try makeRepositoryModel()
        let backend = ControllableCodeLensBackend(provider: confirmedCodeLensProvider { _ in
            (.confirmed(7), .calculating)
        })
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await waitUntil { controller.annotations.first?.references == .confirmed(7) }
        #expect(controller.annotations.first?.segments == [.references(7)])
        controller.refresh(in: model)
        #expect(controller.annotations.first?.references == .confirmed(7))
        let declaration = try #require(controller.annotations.first)
        controller.implementationResolved(documentId: try #require(model.activeDocumentId), position: declaration.range.start, count: 2)
        controller.refresh(in: model)
        #expect(controller.annotations.first?.segments == [.references(7), .implementations(2)])
    }

    @Test("Returning to a tab reuses counts until a workspace change refreshes them")
    func cachedTabCounts() async throws {
        let (model, document) = try makeRepositoryModel()
        let other = try makeWorkbenchDocument(
            id: "Caller.cs", fileName: "Caller.cs", source: "class Caller {}",
            path: "/tmp/Caller.cs", recoveryRevision: 1
        )
        let backend = ControllableCodeLensBackend(provider: confirmedCodeLensProvider { _ in
            (.confirmed(2), .confirmed(0))
        })
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        await waitUntil { controller.annotations.first?.references == .confirmed(2) }
        model.presentDocument(other)
        controller.refresh(in: model, waitForViewport: true)
        model.activateDocument(document.id)
        controller.refresh(in: model)
        #expect(controller.annotations.first?.references == .confirmed(2))
        #expect(await backend.requests.count == 1)

        await backend.setProvider(confirmedCodeLensProvider { _ in (.confirmed(3), .confirmed(0)) })
        controller.workspaceDidChange()
        controller.workspaceDidChange()
        await waitUntil { controller.annotations.first?.references == .confirmed(3) }
        #expect(await backend.requests.count == 2)
    }

    @Test("Counts are requested in bounded batches for visible declarations only")
    func boundedVisibleCounts() async throws {
        let methodCount = 70
        let lines = (0..<methodCount).map { "    public void M\($0)() { }" }
        let source = "public class Many\n{\n" + lines.joined(separator: "\n") + "\n}"
        let document = try makeWorkbenchDocument(
            id: "Many.cs",
            fileName: "Many.cs",
            source: source,
            path: "/work/Harbor.Core/Many.cs",
            recoveryRevision: 5
        )
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let backend = ControllableCodeLensBackend(
            provider: confirmedCodeLensProvider { _ in (.confirmed(1), .confirmed(0)) }
        )
        let controller = model.codeLensController
        controller.installBackend(backend)
        controller.refresh(in: model)
        // Refresh without a viewport requests at most 64 declarations.
        await waitUntil {
            controller.annotations.filter { $0.references == .confirmed(1) }.count == 64
        }
        try #require(controller.annotations.filter { $0.references == .confirmed(1) }.count == 64)
        #expect(controller.annotations.count == methodCount + 1)
        let firstRequest = await backend.requestSites(at: 0)
        #expect(firstRequest.count == 64)
        let firstRequestCount = await backend.requests.count
        #expect(firstRequestCount == 1)
        #expect(controller.annotations.filter(\.isCalculating).count == methodCount + 1 - 64)

        // Scrolling reveals pending declarations near the end: only those are requested.
        controller.updateVisibleLines(65...72, in: model)
        let expectedNames = Set(["Many"] + (0..<methodCount).map { "M\($0)" })
        // Spinner expiry does not mean the backend has returned all counts.
        await waitUntil {
            Set(controller.annotations.map(\.name)) == expectedNames
                && controller.annotations.count == methodCount + 1
                && controller.annotations.allSatisfy { $0.references == .confirmed(1) }
        }
        try #require(Set(controller.annotations.map(\.name)) == expectedNames)
        try #require(controller.annotations.count == methodCount + 1)
        try #require(controller.annotations.allSatisfy { $0.references == .confirmed(1) })
        let secondRequest = await backend.requestSites(at: 1)
        #expect(secondRequest.count == 1)
        let requests = await backend.requests
        #expect(requests.dropFirst().count == methodCount + 1 - 64)
        #expect(requests.dropFirst().flatMap { $0 }.count == methodCount + 1 - 64)
        let allBounded = requests.allSatisfy { $0.count <= CodeLensController.maxDeclarationsPerRequest }
        #expect(allBounded)
        #expect(controller.visibleAnnotations(in: 65...72).count > 0)
        #expect(controller.visibleAnnotations(in: 500...510).isEmpty)
        #expect(controller.dismiss() == ())
        #expect(controller.annotations.isEmpty)
    }
}

// MARK: - Row view

@Suite("CodeLens annotation view (#78)")
@MainActor
struct CodeLensAnnotationViewTests {
    private func audit(_ view: some View) -> [AccessibleElementSnapshot] {
        AccessibilityAuditHelper.drainMainRunLoopStop()
        defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
        return AccessibilityAuditHelper.audit(
            view,
            size: CGSize(width: 320, height: 60),
            appearance: .darkAqua
        )
    }

    private func combinedText(_ elements: [AccessibleElementSnapshot]) -> String {
        elements.flatMap { [$0.label, $0.title, $0.value].compactMap { $0 } }
            .joined(separator: " | ")
    }

    private func annotation(
        id: String = "decl",
        references: CodeLensCountState,
        implementations: CodeLensCountState
    ) -> CodeLensAnnotation {
        CodeLensAnnotation(
            id: id,
            path: orderRepositoryPath,
            name: "FindAsync",
            qualifiedName: "IOrderRepository.FindAsync",
            kind: .method,
            range: LspRange(line: 9, startCharacter: 16, endCharacter: 25),
            documentVersion: 1,
            references: references,
            implementations: implementations
        )
    }

    @Test("Pending row shows Calculating… instead of a zero count")
    func pendingRow() {
        let row = CodeLensAnnotationRowView(
            annotation: annotation(references: .calculating, implementations: .calculating),
            scale: 1
        )
        let elements = audit(row.background(MinkPalette.canvas.color))
        let text = combinedText(elements)
        #expect(text.contains("Calculating…"))
        #expect(!text.contains("0 references"))
        #expect(elements.contains { $0.identifier == "workbench.codelens.pending.decl" })
    }

    @Test("Confirmed row exposes separate zero and populated counts as actionable segments")
    func confirmedRow() {
        let zeroRow = CodeLensAnnotationRowView(
            annotation: annotation(
                id: "zero-decl",
                references: .confirmed(0),
                implementations: .confirmed(1)
            ),
            scale: 1
        )
        let zeroElements = audit(zeroRow.background(MinkPalette.canvas.color))
        let zeroText = combinedText(zeroElements)
        #expect(zeroText.contains("0 references"))
        #expect(zeroText.contains("1 implementation"))
        #expect(!zeroText.contains("Calculating…"))
        #expect(zeroElements.contains { $0.identifier == "workbench.codelens.references.zero-decl" })
        #expect(zeroElements.contains { $0.identifier == "workbench.codelens.implementations.zero-decl" })

        let populated = CodeLensAnnotationRowView(
            annotation: annotation(
                id: "populated-decl",
                references: .confirmed(2),
                implementations: .confirmed(1)
            ),
            scale: 1
        )
        let populatedText = combinedText(audit(populated.background(MinkPalette.canvas.color)))
        #expect(populatedText.contains("2 references"))
        #expect(populatedText.contains("1 implementation"))
        #expect(populatedText.contains("·") || populatedText.contains("2 references"))
    }

    @Test("Overlay geometry culls declarations to the visible viewport without mutating text")
    func overlayGeometryCullsVisibleDeclarations() throws {
        var lines: [String] = ["public class Many", "{"]
        for index in 0..<120 {
            lines.append("    public void M\(index)() { }")
        }
        lines.append("}")
        let source = lines.joined(separator: "\n")
        let path = "/work/Harbor.Core/Many.cs"
        let document = try makeWorkbenchDocument(
            id: "Many.cs",
            fileName: "Many.cs",
            source: source,
            path: path
        )
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let session = model.editorSession(for: document.id)
        _ = session.loadIfNeeded(
            documentId: document.id,
            text: source,
            lineEnding: "LF",
            initialLine: 1,
            initialColumn: 1,
            initialScrollOffset: 0,
            isEditable: true,
            zoomPercent: 100,
            language: .csharp
        )
        session.textView.frame = NSRect(x: 0, y: 0, width: 600, height: 2_600)
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 180))
        scrollView.hasVerticalScroller = true
        scrollView.documentView = session.textView
        scrollView.layoutSubtreeIfNeeded()
        if let layoutManager = session.textView.layoutManager,
           let container = session.textView.textContainer {
            layoutManager.ensureLayout(for: container)
        }
        let declarations = CodeLensDeclarationBuilder.declarations(
            text: source,
            path: path,
            version: 1
        )
        #expect(declarations.count == 121)
        let annotations = declarations.map { declaration in
            CodeLensAnnotation(
                id: declaration.id,
                path: declaration.path,
                name: declaration.name,
                qualifiedName: declaration.qualifiedName,
                kind: declaration.kind,
                range: declaration.range,
                documentVersion: 1,
                references: .confirmed(2),
                implementations: .confirmed(0)
            )
        }
        let starts = DocumentEditorText.lineStarts(in: source)
        let geometry = CodeLensViewportGeometry.layout(
            annotations: annotations,
            documentId: document.id,
            snapshotDocumentId: document.id,
            lineStarts: starts,
            textView: session.textView,
            scale: 1
        )
        // Only the declarations near the top of the viewport are built; the
        // 100+ offscreen declarations are not rendered.
        #expect(!geometry.placements.isEmpty)
        #expect(geometry.placements.count < 30)
        let first = try #require(geometry.placements.first)
        #expect(first.annotation.anchorLine < 12)
        let maximumLine = geometry.placements.map(\.annotation.anchorLine).max() ?? 0
        #expect(maximumLine < 30)
        #expect(geometry.placements.allSatisfy { $0.x >= 0 && $0.y >= 0 })
        let visibleLines = try #require(geometry.visibleLines)
        #expect(visibleLines.lowerBound == 0)
        #expect(visibleLines.upperBound < 30)
        // Geometry reads the mounted text view; the document text is untouched.
        #expect(session.textView.string == source)
        #expect(DocumentEditorText.lineStarts(in: session.textView.string) == starts)
    }
}

@Suite("Execution line drawing (#1024)")
@MainActor
struct ExecutionLineDrawingTests {
    @Test("A partial repaint does not add a second accent bar")
    func partialRepaintKeepsOneBar() throws {
        let session = DocumentEditorSession()
        let textView = session.textView
        textView.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
        textView.string = "first\nreturn name;\nlast"
        textView.debugHighlights = [2: .nextStatement]
        let manager = try #require(textView.layoutManager)
        manager.ensureLayout(for: try #require(textView.textContainer))
        let line = manager.lineFragmentRect(forGlyphAt: 6, effectiveRange: nil)
        // A repaint that starts mid-line, past the text.
        let dirty = NSRect(x: 200, y: line.minY + textView.textContainerOrigin.y, width: 100, height: line.height)

        // `drawBackground` is called directly so it gets exactly this rect.
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 100, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let bitmap = try #require(NSGraphicsContext(bitmapImageRep: image))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        bitmap.cgContext.translateBy(x: 0, y: 100)
        bitmap.cgContext.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap.cgContext, flipped: true)
        textView.drawBackground(in: dirty)
        NSGraphicsContext.current?.flushGraphics()

        let row = Int(dirty.midY)
        let edge = try #require(image.colorAt(x: Int(dirty.minX) + 1, y: row))
        let wash = try #require(image.colorAt(x: Int(dirty.minX) + 40, y: row))
        #expect(edge == wash)
    }
}
