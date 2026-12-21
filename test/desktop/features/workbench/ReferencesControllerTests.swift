import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import MinkShell
import SwiftUI
import Testing

// MARK: - Controllable backend

enum TestReferenceBackendError: Error, Sendable {
    case unavailable
}

actor ControllableReferenceBackend: ReferenceSearchBackend {
    struct PageRequest: Sendable, Equatable {
        let searchId: String
        let offset: Int
        let pageSize: Int
    }

    private var startPages: [ReferenceBackendPage]
    private let pageResponses: [Int: ReferenceBackendPage]
    private let partial: ReferenceBackendPage?
    private let holdsStart: Bool
    private let holdsPages: Bool
    private let holdPageOffsets: Set<Int>
    private var startIndex = 0

    private(set) var startQueries: [ReferenceBackendQuery] = []
    private(set) var pageRequests: [PageRequest] = []
    private(set) var cancelledSearchIds: [String] = []
    private(set) var cancellationCount = 0

    private var startContinuations: [CheckedContinuation<ReferenceBackendPage, Error>] = []
    private var pageContinuations: [
        (searchId: String, offset: Int, continuation: CheckedContinuation<ReferenceBackendPage, Error>)
    ] = []

    init(
        startPages: [ReferenceBackendPage] = [],
        pageResponses: [Int: ReferenceBackendPage] = [:],
        partial: ReferenceBackendPage? = nil,
        holdsStart: Bool = false,
        holdsPages: Bool = false,
        holdPageOffsets: Set<Int> = []
    ) {
        self.startPages = startPages
        self.pageResponses = pageResponses
        self.partial = partial
        self.holdsStart = holdsStart
        self.holdsPages = holdsPages
        self.holdPageOffsets = holdPageOffsets
    }

    func start(
        _ query: ReferenceBackendQuery,
        onFirstPage: @escaping @MainActor @Sendable (ReferenceBackendPage) -> Void
    ) async throws -> ReferenceBackendPage {
        startQueries.append(query)
        if let partial { await onFirstPage(partial) }
        if holdsStart || startPages.isEmpty {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    startContinuations.append(continuation)
                }
            } onCancel: {
                Task { await self.recordCancellation() }
            }
        }
        let page = startPages[min(startIndex, startPages.count - 1)]
        startIndex += 1
        return page
    }

    func page(searchId: String, offset: Int, pageSize: Int) async throws -> ReferenceBackendPage {
        pageRequests.append(PageRequest(searchId: searchId, offset: offset, pageSize: pageSize))
        if holdsPages || holdPageOffsets.contains(offset) {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    pageContinuations.append((searchId, offset, continuation))
                }
            } onCancel: {
                Task { await self.recordCancellation() }
            }
        }
        if let response = pageResponses[offset] {
            return response
        }
        return Self.emptyPage(
            searchId: searchId,
            status: .cancelled,
            message: "Search cancelled"
        )
    }

    func cancel(searchId: String) async -> Bool {
        cancelledSearchIds.append(searchId)
        return true
    }

    func validate(searchId: String) async throws -> ReferenceBackendValidation {
        ReferenceBackendValidation(stale: false, staleDocumentIds: [])
    }

    func waitForCancelCount(_ count: Int) async {
        while cancelledSearchIds.count < count {
            await Task.yield()
        }
    }

    private func recordCancellation() {
        cancellationCount += 1
    }

    func waitForStartRequests(_ count: Int) async {
        while startQueries.count < count {
            await Task.yield()
        }
    }

    func waitForPageRequests(_ count: Int) async {
        while pageRequests.count < count {
            await Task.yield()
        }
    }

    func waitForCancellations(_ count: Int) async {
        while cancellationCount < count {
            await Task.yield()
        }
    }

    func waitForPendingPages(_ count: Int) async {
        while pageContinuations.count < count {
            await Task.yield()
        }
    }

    func waitForPendingStarts(_ count: Int) async {
        while startContinuations.count < count {
            await Task.yield()
        }
    }

    func pendingStartCount() -> Int { startContinuations.count }
    func pendingPageCount() -> Int { pageContinuations.count }

    func resumeStart(at index: Int = 0, with page: ReferenceBackendPage) {
        guard startContinuations.indices.contains(index) else { return }
        let continuation = startContinuations.remove(at: index)
        continuation.resume(returning: page)
    }

    func resumePage(at index: Int = 0, with page: ReferenceBackendPage) {
        guard pageContinuations.indices.contains(index) else { return }
        let continuation = pageContinuations.remove(at: index).continuation
        continuation.resume(returning: page)
    }

    static func emptyPage(
        searchId: String = "search-1",
        status: ReferenceBackendStatus = .empty,
        message: String = ""
    ) -> ReferenceBackendPage {
        ReferenceBackendPage(
            searchId: searchId,
            status: status,
            message: message,
            rows: [],
            groups: [],
            totalRows: 0,
            totalGroups: 0,
            hasMore: false,
            nextOffset: nil,
            truncated: false,
            querySymbol: nil,
            queryIncludeDeclaration: nil,
            queryScope: nil
        )
    }
}

// MARK: - Helpers

let orderServicePath = "/work/Harbor.Api/Services/OrderService.cs"
let orderRepositoryPath = "/work/Harbor.Core/Repositories/IOrderRepository.cs"

@MainActor
func makeWorkbenchDocument(
    id: String,
    fileName: String,
    source: String,
    path: String,
    recoveryRevision: Int = 0
) throws -> WorkbenchDocument {
    var document = WorkbenchDocument(
        id: id,
        fileName: fileName,
        iconKind: .csharp,
        lineEnding: "LF",
        recoveryRevision: recoveryRevision
    )
    document.fileURL = URL(fileURLWithPath: path)
    document.editableText = source
    document.baseline = try DocumentFile(data: Data(source.utf8))
    document.codeLines = SourceSyntaxTokenizer.tokenize(
        text: source,
        documentLanguage: .csharp
    )
    return document
}

@MainActor
func makeWorkbenchModel(
    documents: [WorkbenchDocument],
    active: String? = nil,
    lspService: any LspService = MockLspService()
) -> WorkbenchViewModel {
    let model = WorkbenchViewModel(lspService: lspService)
    let map = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
    model.configureWorkspace(solutionTree: [], fileTree: [], documents: map)
    if let active {
        model.openDocument(active)
    }
    return model
}

func makeReferenceRow(
    documentId: String? = nil,
    path: String,
    line: Int,
    start: Int,
    symbol: String,
    preview: String? = nil,
    version: Int = 1,
    stale: Bool = false
) -> ReferenceBackendRow {
    let documentId = documentId ?? path
    let end = start + (symbol as NSString).length
    return ReferenceBackendRow(
        id: "\(documentId)|\(line):\(start)-\(line):\(end)",
        documentId: documentId,
        uri: URL(fileURLWithPath: path).absoluteString,
        path: path,
        range: LspRange(line: line, startCharacter: start, endCharacter: end),
        preview: preview ?? "var order = await _repository.\(symbol)(id);",
        documentVersion: version,
        stale: stale
    )
}

func makeReferencePage(
    searchId: String = "search-1",
    status: ReferenceBackendStatus = .found,
    rows: [ReferenceBackendRow],
    totalRows: Int? = nil,
    totalGroups: Int? = nil,
    hasMore: Bool = false,
    nextOffset: Int? = nil,
    message: String = "",
    truncated: Bool = false,
    querySymbol: String? = "FindAsync",
    queryIncludeDeclaration: Bool? = false,
    staleGroupDocumentIds: Set<String> = []
) -> ReferenceBackendPage {
    var ordered: [String] = []
    var groups: [ReferenceBackendGroupInfo] = []
    var seen = Set<String>()
    for row in rows where seen.insert(row.documentId).inserted {
        ordered.append(row.documentId)
        groups.append(
            ReferenceBackendGroupInfo(
                documentId: row.documentId,
                uri: row.uri,
                path: row.path,
                documentVersion: row.documentVersion,
                currentVersion: row.documentVersion,
                stale: staleGroupDocumentIds.contains(row.documentId)
            )
        )
    }
    return ReferenceBackendPage(
        searchId: searchId,
        status: status,
        message: message,
        rows: rows,
        groups: groups,
        totalRows: totalRows ?? rows.count,
        totalGroups: totalGroups ?? ordered.count,
        hasMore: hasMore,
        nextOffset: nextOffset,
        truncated: truncated,
        querySymbol: querySymbol,
        queryIncludeDeclaration: queryIncludeDeclaration,
        queryScope: "solution"
    )
}

@MainActor
private func makeOrderServiceModel() throws -> (WorkbenchViewModel, WorkbenchDocument) {
    let source = """
    public sealed class OrderService : IOrderService
    {
        private readonly IOrderRepository _repository;

        public async Task<Order> GetOrderAsync(Guid id)
        {
            var order = await _repository.FindAsync(id);
            return order;
        }
    }
    """
    let document = try makeWorkbenchDocument(
        id: "OrderService.cs",
        fileName: "OrderService.cs",
        source: source,
        path: orderServicePath
    )
    let model = makeWorkbenchModel(documents: [document], active: document.id)
    return (model, document)
}

// MARK: - Preview metadata

@Suite("References models and previews (#76)")
@MainActor
struct ReferencesPreviewTests {
    @Test("Preview highlights the exact occurrence and keeps identical previews at distinct ranges")
    func previewHighlightsExactMatch() {
        let preview = ReferencePreview(
            lineText: "var order = await _repository.FindAsync(id);",
            range: LspRange(line: 23, startCharacter: 39, endCharacter: 48),
            symbol: "FindAsync"
        )
        #expect(preview.prefix == "var order = await _repository.")
        #expect(preview.match == "FindAsync")
        #expect(preview.suffix == "(id);")

        let first = makeReferenceRow(path: orderServicePath, line: 23, start: 38, symbol: "FindAsync")
        let second = makeReferenceRow(path: orderServicePath, line: 23, start: 60, symbol: "FindAsync")
        let locationA = ReferenceLocation(
            documentId: first.documentId,
            uri: first.uri,
            path: first.path,
            range: first.range,
            preview: preview
        )
        let locationB = ReferenceLocation(
            documentId: second.documentId,
            uri: second.uri,
            path: second.path,
            range: second.range,
            preview: preview
        )
        #expect(locationA.id != locationB.id)
        #expect(locationA.positionLabel == "24:39")
    }

    @Test("Preview matches a symbol on a trimmed line and falls back to the range length")
    func previewFallback() {
        let noSymbol = ReferencePreview(
            lineText: "var order = await _repository.FindAsync(id);",
            range: LspRange(line: 0, startCharacter: 30, endCharacter: 39),
            symbol: ""
        )
        #expect(noSymbol.match == "FindAsync")
        #expect(noSymbol.prefix.hasSuffix("."))

        let unknownSymbol = ReferencePreview(
            lineText: "_repository?.SaveAsync(order);",
            range: LspRange(line: 0, startCharacter: 13, endCharacter: 22),
            symbol: "Another"
        )
        #expect(unknownSymbol.match == "SaveAsync")
    }
}

// MARK: - References controller

@Suite("References controller (#76)")
@MainActor
struct ReferencesControllerTests {
    private func startSearch(
        controller: ReferencesController,
        model: WorkbenchViewModel,
        includeDeclaration: Bool = false
    ) async {
        controller.findReferences(
            in: model,
            documentId: "OrderService.cs",
            position: LspPosition(line: 6, character: 30),
            symbol: "FindAsync",
            includeDeclaration: includeDeclaration
        )
    }

    @Test("Three usages across two files produce two groups and three selectable rows; including the declaration counts it once")
    func groupsDeduplicateAndTotals() async throws {
        let (model, _) = try makeOrderServiceModel()
        let rows = [
            makeReferenceRow(path: orderServicePath, line: 6, start: 30, symbol: "FindAsync"),
            makeReferenceRow(path: orderServicePath, line: 23, start: 38, symbol: "FindAsync"),
            makeReferenceRow(path: orderRepositoryPath, line: 20, start: 12, symbol: "FindAsync"),
            // Exact duplicate range (e.g. repeated from an overlapping page) must not add a row.
            makeReferenceRow(path: orderServicePath, line: 23, start: 38, symbol: "FindAsync"),
        ]
        let declarationRange = LspRange(line: 4, startCharacter: 17, endCharacter: 17 + 9)
        let declarationRow = ReferenceBackendRow(
            id: "\(orderRepositoryPath)|declaration",
            documentId: orderRepositoryPath,
            uri: URL(fileURLWithPath: orderRepositoryPath).absoluteString,
            path: orderRepositoryPath,
            range: declarationRange,
            preview: "    Task<Order?> FindAsync(Guid id);",
            documentVersion: 1,
            stale: false
        )
        let backend = ControllableReferenceBackend(
            startPages: [
                makeReferencePage(rows: rows, totalRows: 3, totalGroups: 2),
                makeReferencePage(
                    rows: rows + [declarationRow, declarationRow],
                    totalRows: 4,
                    totalGroups: 2,
                    queryIncludeDeclaration: true
                ),
                makeReferencePage(rows: rows, totalRows: 3, totalGroups: 2),
            ]
        )
        let controller = model.referencesController
        controller.installBackend(backend)

        await startSearch(controller: controller, model: model)
        await waitUntil { controller.phase == .complete && !controller.rows.isEmpty }

        #expect(controller.isPresented)
        #expect(controller.rows.count == 3)
        #expect(controller.groups.count == 2)
        #expect(controller.groups[0].fileName == "OrderService.cs")
        #expect(controller.groups[0].rows.count == 2)
        #expect(controller.groups[1].fileName == "IOrderRepository.cs")
        #expect(controller.groups[1].rows.count == 1)
        #expect(controller.totalRows == 3)
        #expect(controller.totalGroups == 2)
        #expect(controller.footerText == "3 references in 2 files")
        #expect(controller.query?.symbolHeaderText == "FindAsync")
        #expect(controller.query?.scope == .entireSolution)
        #expect(controller.query?.includeDeclaration == false)
        #expect(controller.selectedLocationID == controller.rows.first?.id)
        #expect(controller.selectedLocation != nil)

        // Selecting works for every row.
        for row in controller.rows {
            controller.selectLocation(row.id)
            #expect(controller.selectedLocationID == row.id)
        }

        controller.setIncludeDeclaration(true, in: model)
        await waitUntil { controller.phase == .complete && controller.rows.count == 4 }
        #expect(controller.rows.count == 4)
        #expect(controller.totalRows == 4)
        #expect(controller.footerText == "4 references in 2 files")
        #expect(controller.query?.includeDeclaration == true)

        controller.setIncludeDeclaration(false, in: model)
        await waitUntil { controller.phase == .complete && controller.rows.count == 3 }
        #expect(controller.totalRows == 3)
        #expect(controller.footerText == "3 references in 2 files")

        let queries = await backend.startQueries
        #expect(queries.map(\.includeDeclaration) == [false, true, false])
        let allPathsMatch = queries.allSatisfy { $0.path == orderServicePath }
        let allPositionsMatch = queries.allSatisfy { $0.line == 6 && $0.character == 30 }
        #expect(allPathsMatch)
        #expect(allPositionsMatch)
    }

    @Test("A streamed page stays selectable while Roslyn finishes counting")
    func streamedPagePreservesSelection() async throws {
        let (model, _) = try makeOrderServiceModel()
        let rows = [6, 12].map {
            makeReferenceRow(path: orderServicePath, line: $0, start: 10, symbol: "FindAsync")
        }
        let backend = ControllableReferenceBackend(
            partial: makeReferencePage(searchId: "", rows: rows), holdsStart: true
        )
        let controller = model.referencesController
        controller.installBackend(backend)
        await startSearch(controller: controller, model: model)
        await backend.waitForPendingStarts(1)
        #expect(controller.phase == .searching)
        #expect(!controller.canLoadMore)
        let selected = try #require(controller.rows.last?.id)
        controller.selectLocation(selected)
        await backend.resumeStart(with: makeReferencePage(
            rows: rows, totalRows: 100, hasMore: true, nextOffset: 2
        ))
        await waitUntil { controller.phase == .complete }
        #expect(controller.totalRows == 100)
        #expect(controller.rows.count == 2)
        #expect(controller.selectedLocationID == selected)
        #expect(controller.canLoadMore)
    }

    @Test("Loading another page preserves selection and removes duplicate locations")
    func pagingPreservesSelectionAndDedups() async throws {
        let (model, _) = try makeOrderServiceModel()
        let rowA = makeReferenceRow(
            path: orderServicePath, line: 10, start: 12, symbol: "FindAsync",
            preview: "_repository.FindAsync(id);"
        )
        let rowB = makeReferenceRow(
            path: orderServicePath, line: 12, start: 14, symbol: "FindAsync",
            preview: "_repository.FindAsync(id);"
        )
        let rowC = makeReferenceRow(
            path: orderServicePath, line: 20, start: 8, symbol: "FindAsync",
            preview: "_repository.FindAsync(id);"
        )
        let rowD = makeReferenceRow(
            path: orderRepositoryPath, line: 24, start: 16, symbol: "FindAsync",
            preview: "_repository.FindAsync(id);"
        )
        let page1 = makeReferencePage(
            rows: [rowA, rowB],
            totalRows: 4,
            totalGroups: 2,
            hasMore: true,
            nextOffset: 2
        )
        let page2 = makeReferencePage(
            // rowB is repeated from an overlapping page; rowC has the same
            // preview but a different range and must stay selectable.
            rows: [rowB, rowC, rowD],
            totalRows: 4,
            totalGroups: 2,
            hasMore: false,
            nextOffset: nil
        )
        let backend = ControllableReferenceBackend(
            startPages: [page1],
            pageResponses: [2: page2]
        )
        let controller = model.referencesController
        controller.installBackend(backend)

        await startSearch(controller: controller, model: model)
        await waitUntil { controller.phase == .complete && controller.rows.count == 2 }
        let selectedID = try #require(controller.rows.last?.id)
        controller.selectLocation(selectedID)
        #expect(controller.selectedLocationID == selectedID)
        #expect(controller.hasMorePages)

        controller.loadNextPage()
        await waitUntil { controller.phase == .complete && controller.rows.count == 4 }
        #expect(controller.rows.count == 4)
        #expect(Set(controller.rows.map(\.id)).count == 4)
        #expect(controller.groups.count == 2)
        #expect(controller.groups[0].rows.count == 3)
        #expect(controller.groups[1].rows.count == 1)
        #expect(controller.selectedLocationID == selectedID)
        #expect(controller.selectedLocation?.id == selectedID)
        #expect(controller.totalRows == 4)
        #expect(!controller.hasMorePages)

        let calls = await backend.pageRequests
        #expect(calls == [.init(searchId: "search-1", offset: 2, pageSize: 50)])
        let matchingPreviewRows = controller.groups[0].rows.filter {
            $0.preview.lineText == "_repository.FindAsync(id);"
        }
        #expect(matchingPreviewRows.count == 3)
    }

    @Test("Cancelling stops further additions and resume restarts with the same query")
    func cancellingStopsFurtherAdditions() async throws {
        let (model, _) = try makeOrderServiceModel()
        let rowA = makeReferenceRow(path: orderServicePath, line: 10, start: 12, symbol: "FindAsync")
        let rowB = makeReferenceRow(path: orderServicePath, line: 12, start: 14, symbol: "FindAsync")
        let lateRow = makeReferenceRow(path: orderRepositoryPath, line: 5, start: 8, symbol: "FindAsync")
        let page1 = makeReferencePage(
            rows: [rowA, rowB],
            totalRows: 3,
            totalGroups: 2,
            hasMore: true,
            nextOffset: 2
        )
        let page2 = makeReferencePage(
            rows: [lateRow],
            totalRows: 3,
            totalGroups: 2,
            hasMore: false
        )
        let backend = ControllableReferenceBackend(
            startPages: [page1, page1],
            holdPageOffsets: [2]
        )
        let controller = model.referencesController
        controller.installBackend(backend)

        await startSearch(controller: controller, model: model)
        await waitUntil { controller.phase == .complete && controller.rows.count == 2 }
        controller.selectLocation(controller.rows.last?.id)

        controller.loadNextPage()
        await backend.waitForPageRequests(1)
        await backend.waitForPendingPages(1)
        #expect(controller.phase == .searching)

        controller.cancel()
        #expect(controller.phase == .cancelled)
        #expect(controller.rows.count == 2)
        #expect(!controller.hasMorePages)
        await backend.waitForCancelCount(1)
        let cancelled = await backend.cancelledSearchIds
        #expect(cancelled.contains("search-1"))

        // A late page response after cancellation must add nothing.
        await backend.resumePage(at: 0, with: page2)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(controller.rows.count == 2)
        #expect(controller.phase == .cancelled)
        #expect(!controller.rows.contains { $0.path == orderRepositoryPath })

        // Further load-page requests are ignored while cancelled.
        controller.loadNextPage()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(controller.rows.count == 2)
        let pageRequestsAfterCancel = await backend.pageRequests.count
        #expect(pageRequestsAfterCancel == 1)

        let preserved = controller.selectedLocationID
        controller.resume()
        await waitUntil { controller.phase == .complete && controller.rows.count == 2 }
        #expect(controller.selectedLocationID == preserved)
        #expect(controller.query?.symbol == "FindAsync")
        let starts = await backend.startQueries.count
        #expect(starts == 2)
    }

    @Test("Editing a searched document marks affected results stale, including later pages")
    func editingMarksAffectedResultsStale() async throws {
        let (model, _) = try makeOrderServiceModel()
        let orderRow1 = makeReferenceRow(path: orderServicePath, line: 10, start: 12, symbol: "FindAsync")
        let orderRow2 = makeReferenceRow(path: orderServicePath, line: 12, start: 14, symbol: "FindAsync")
        let repoRow = makeReferenceRow(path: orderRepositoryPath, line: 6, start: 28, symbol: "FindAsync")
        let page1 = makeReferencePage(
            rows: [orderRow1, orderRow2],
            totalRows: 3,
            totalGroups: 2,
            hasMore: true,
            nextOffset: 2
        )
        let page2 = makeReferencePage(
            rows: [repoRow],
            totalRows: 3,
            totalGroups: 2,
            hasMore: false
        )
        let backend = ControllableReferenceBackend(
            startPages: [page1],
            pageResponses: [2: page2]
        )
        let controller = model.referencesController
        controller.installBackend(backend)

        await startSearch(controller: controller, model: model)
        await waitUntil { controller.phase == .complete && controller.rows.count == 2 }
        #expect(!controller.isStale)

        controller.documentEdited(path: "/work/Harbor.Api/Unrelated.cs", revision: 1)
        #expect(!controller.isStale)

        let editedText = (model.documents["OrderService.cs"]?.editableText ?? "") + "\n// edited"
        model.editDocument("OrderService.cs", text: editedText)
        #expect(controller.isStale)
        #expect(controller.groups[0].isStale)
        let rowsStale = controller.groups[0].rows.allSatisfy { $0.stale }
        #expect(rowsStale)
        #expect(controller.selectedLocation != nil)

        controller.loadNextPage()
        await waitUntil { controller.phase == .complete && controller.rows.count == 3 }
        let group = try #require(controller.groups.first { $0.path == orderRepositoryPath })
        #expect(!group.isStale)
        #expect(!group.rows[0].stale)
        let orderGroup = try #require(controller.groups.first { $0.path == orderServicePath })
        #expect(orderGroup.isStale)
    }

    @Test("Switching the active document keeps the originating query and scope")
    func queryPersistsAcrossTabSwitch() async throws {
        let orderSource = "class OrderService { IOrderRepository _repository; }"
        let otherSource = "class Other { }"
        let order = try makeWorkbenchDocument(
            id: "OrderService.cs",
            fileName: "OrderService.cs",
            source: orderSource,
            path: orderServicePath
        )
        let other = try makeWorkbenchDocument(
            id: "Other.cs",
            fileName: "Other.cs",
            source: otherSource,
            path: "/work/Harbor.Api/Other.cs"
        )
        let model = makeWorkbenchModel(documents: [order, other], active: order.id)
        let backend = ControllableReferenceBackend(
            startPages: [
                makeReferencePage(
                    rows: [makeReferenceRow(path: orderRepositoryPath, line: 6, start: 28, symbol: "FindAsync")]
                )
            ]
        )
        let controller = model.referencesController
        controller.installBackend(backend)

        await startSearch(controller: controller, model: model)
        await waitUntil { controller.phase == .complete && controller.rows.count == 1 }
        let queryBefore = controller.query
        model.openDocument("Other.cs")
        #expect(model.activeDocumentId == "Other.cs")
        #expect(controller.isPresented)
        #expect(controller.query == queryBefore)
        #expect(controller.query?.symbolHeaderText == "FindAsync")
        #expect(controller.query?.scope == .entireSolution)
        #expect(controller.rows.count == 1)
    }

    @Test("Dismissing cancels and clears the panel")
    func dismissClearsState() async throws {
        let (model, _) = try makeOrderServiceModel()
        let backend = ControllableReferenceBackend(
            startPages: [
                makeReferencePage(
                    rows: [makeReferenceRow(path: orderServicePath, line: 10, start: 12, symbol: "FindAsync")]
                )
            ]
        )
        let controller = model.referencesController
        controller.installBackend(backend)
        await startSearch(controller: controller, model: model)
        await waitUntil { controller.phase == .complete && controller.rows.count == 1 }

        controller.dismiss()
        #expect(!controller.isPresented)
        #expect(controller.query == nil)
        #expect(controller.rows.isEmpty)
        #expect(controller.phase == .idle)
        #expect(controller.totalRows == 0)
        #expect(controller.totalGroups == 0)
        #expect(controller.selectedLocationID == nil)
    }
}

// MARK: - View states

@Suite("References view (#76)")
@MainActor
struct ReferencesViewTests {
    private func audit(_ view: some View) -> [AccessibleElementSnapshot] {
        AccessibilityAuditHelper.drainMainRunLoopStop()
        defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
        return AccessibilityAuditHelper.audit(
            view,
            size: CGSize(width: 1096, height: 329),
            appearance: .darkAqua
        )
    }

    private func combinedText(_ elements: [AccessibleElementSnapshot]) -> String {
        elements.flatMap { [$0.label, $0.title, $0.value].compactMap { $0 } }
            .joined(separator: " | ")
    }

    @Test("Results panel exposes the symbol, scope, grouped rows, footer and stale banner")
    func resultsPanelAccessibility() async throws {
        let source = """
        public sealed class OrderService : IOrderService
        {
            public async Task<Order> GetOrderAsync(Guid id) => null;
        }
        """
        let document = try makeWorkbenchDocument(
            id: "OrderService.cs",
            fileName: "OrderService.cs",
            source: source,
            path: orderServicePath
        )
        let model = makeWorkbenchModel(documents: [document], active: document.id)
        let rows = [
            makeReferenceRow(path: orderServicePath, line: 23, start: 38, symbol: "FindAsync"),
            makeReferenceRow(path: orderServicePath, line: 24, start: 20, symbol: "FindAsync"),
            makeReferenceRow(path: orderRepositoryPath, line: 6, start: 28, symbol: "FindAsync"),
        ]
        let backend = ControllableReferenceBackend(
            startPages: [makeReferencePage(rows: rows, totalRows: 3, totalGroups: 2)]
        )
        let controller = model.referencesController
        controller.installBackend(backend)
        controller.findReferences(
            in: model,
            documentId: document.id,
            position: LspPosition(line: 2, character: 30),
            symbol: "FindAsync"
        )
        await waitUntil { controller.phase == .complete && controller.rows.count == 3 }
        controller.selectLocation(controller.rows[0].id)

        let loaded = audit(ReferencesView(model: model, controller: controller))
        let loadedText = combinedText(loaded)
        #expect(loadedText.contains("FindAsync"))
        #expect(loadedText.contains("3 references in 2 files"))
        #expect(loaded.contains { $0.identifier == "workbench.references.panel" })
        #expect(loaded.contains { $0.identifier?.contains("workbench.references.row.") == true })
        #expect(loaded.contains { $0.identifier?.contains("workbench.references.group.") == true })
        #expect(loadedText.contains("OrderService.cs"))
        #expect(loadedText.contains("IOrderRepository.cs"))
        #expect(loadedText.contains("line 24, column 39"))

        // Collapsing a group hides its rows without changing totals.
        controller.toggleGroup(orderServicePath)
        #expect(controller.groups.first?.isExpanded == false)
        #expect(controller.totalRows == 3)
        controller.toggleGroup(orderServicePath)

        // Editing a searched document shows the stale banner and refresh link.
        controller.documentEdited(path: orderServicePath, revision: 2)
        let stale = audit(ReferencesView(model: model, controller: controller))
        let staleText = combinedText(stale)
        #expect(staleText.contains("Some results may be outdated because files have changed."))
        #expect(stale.contains { $0.identifier == "workbench.references.refresh" })
        #expect(staleText.contains("3 references in 2 files"))
    }

    @Test("Empty, searching and cancelled states are distinguishable")
    func emptyAndProgressStates() async throws {
        let (model, document) = try makeOrderServiceModel()
        let backend = ControllableReferenceBackend(
            startPages: [ControllableReferenceBackend.emptyPage(status: .empty, message: "")]
        )
        let controller = model.referencesController
        controller.installBackend(backend)
        controller.findReferences(
            in: model,
            documentId: document.id,
            position: LspPosition(line: 6, character: 30),
            symbol: "FindAsync"
        )
        await waitUntil { controller.phase == .complete && controller.isEmptyResult }
        let empty = audit(ReferencesView(model: model, controller: controller))
        let emptyText = combinedText(empty)
        #expect(emptyText.contains("No references found"))
        #expect(emptyText.contains("No usages of ‘FindAsync’ were found in this solution."))
        #expect(emptyText.contains("0 references in 0 files"))

        let progress = audit(
            ReferencesSearchProgressView(state: .searching)
                .frame(width: 270, height: 28)
                .background(MinkPalette.rail.color)
        )
        let progressText = combinedText(progress)
        #expect(progressText.contains("Searching solution…"))
        #expect(progressText.contains("Cancel"))

        let cancelled = audit(
            ReferencesSearchProgressView(state: .cancelled)
                .frame(width: 270, height: 28)
                .background(MinkPalette.rail.color)
        )
        let cancelledText = combinedText(cancelled)
        #expect(cancelledText.contains("Search cancelled"))
        #expect(cancelledText.contains("Resume"))
    }
}
