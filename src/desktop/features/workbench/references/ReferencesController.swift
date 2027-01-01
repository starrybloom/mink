import Foundation
import MinkLsp
import Observation

/// Owns the References search lifecycle for #76: starting a search from the
/// originating editor, paging large result sets, grouping by canonical
/// document identity, deduplicating exact ranges, preserving the selection
/// while more pages load, cancelling, and marking affected rows stale after
/// edits. The originating query stays attached across editor tab switches.
@Observable
@MainActor
public final class ReferencesController {
    public static let defaultPageSize = 50

    public private(set) var query: ReferenceQuery?
    public private(set) var rows: [ReferenceLocation] = []
    public private(set) var selectedLocationID: String?
    public private(set) var phase: ReferenceSearchPhase = .idle
    public private(set) var totalRows: Int = 0
    public private(set) var totalGroups: Int = 0
    public private(set) var hasMorePages: Bool = false
    public private(set) var statusMessage: String = ""
    public private(set) var isTruncated: Bool = false
    public private(set) var isPresented: Bool = false

    private var collapsedGroupIds: Set<String> = []
    @ObservationIgnored private var searchId: String?
    @ObservationIgnored private var nextOffset: Int?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var activeBackend: (any ReferenceSearchBackend)?
    @ObservationIgnored private var backendOverride: (any ReferenceSearchBackend)?
    @ObservationIgnored private weak var lastModel: WorkbenchViewModel?
    @ObservationIgnored private let pageSize: Int

    // Exact-range dedup index + stale tracking.
    @ObservationIgnored private var rowIndexByID: [String: Int] = [:]
    @ObservationIgnored private var rowIndicesByDocumentId: [String: [Int]] = [:]
    @ObservationIgnored private var canonicalPathByDocumentId: [String: String] = [:]
    @ObservationIgnored private var canonicalPathCache: [String: String] = [:]
    @ObservationIgnored private var staleCanonicalPaths: Set<String> = []
    @ObservationIgnored private var staleDocumentIds: Set<String> = []

    public init(pageSize: Int = ReferencesController.defaultPageSize) {
        self.pageSize = max(1, pageSize)
    }

    /// Test seam: supply a deterministic backend without a Roslyn session.
    func installBackend(_ backend: any ReferenceSearchBackend) {
        backendOverride = backend
    }

    func removeBackendOverride() {
        backendOverride = nil
    }

    // MARK: - Derived state

    /// Groups are built in first-seen document order and stay fresh for the
    /// current page/selection/stale state.
    public var groups: [ReferenceGroup] {
        var order: [String] = []
        var grouped: [String: [ReferenceLocation]] = [:]
        for row in rows {
            if grouped[row.documentId] == nil {
                order.append(row.documentId)
                grouped[row.documentId] = []
            }
            grouped[row.documentId]?.append(row)
        }
        return order.compactMap { documentId in
            guard let groupRows = grouped[documentId], let first = groupRows.first else {
                return nil
            }
            let isStale = groupRows.contains(where: \.stale)
                || staleDocumentIds.contains(documentId)
            return ReferenceGroup(
                documentId: documentId,
                uri: first.uri,
                path: first.path,
                fileName: first.fileName,
                languageLabel: first.languageLabel,
                projectLabel: first.projectLabel,
                rows: groupRows,
                isExpanded: !collapsedGroupIds.contains(documentId),
                isStale: isStale
            )
        }
    }

    public var selectedLocation: ReferenceLocation? {
        guard let selectedLocationID, let index = rowIndexByID[selectedLocationID] else {
            return nil
        }
        return rows.indices.contains(index) ? rows[index] : nil
    }

    public var isStale: Bool {
        rows.contains(where: \.stale)
    }

    public var hasResults: Bool {
        !rows.isEmpty
    }

    public var isEmptyResult: Bool {
        phase == .complete && rows.isEmpty
    }

    public var canLoadMore: Bool {
        hasMorePages && phase == .complete
    }

    public var statusDetailText: String {
        switch phase {
        case .searching:
            return "Searching solution…"
        case .cancelled:
            return "Search cancelled"
        case .complete:
            return rows.isEmpty ? "No references found" : "Search complete"
        case .failed(let message):
            return message
        case .idle:
            return ""
        }
    }

    public var footerText: String {
        let references = totalRows
        let files = totalGroups
        let referenceWord = references == 1 ? "reference" : "references"
        let fileWord = files == 1 ? "file" : "files"
        return "\(references) \(referenceWord) in \(files) \(fileWord)"
    }

    public var tabTitle: String {
        "References   \(totalRows)"
    }

    public var emptyDetailText: String {
        let name = query?.symbol.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let display = name.isEmpty ? "this symbol" : "‘\(name)’"
        return "No usages of \(display) were found in this solution."
    }

    public func isStale(_ location: ReferenceLocation) -> Bool {
        location.stale || staleDocumentIds.contains(location.documentId)
    }

    public func isStale(_ group: ReferenceGroup) -> Bool {
        group.isStale || staleDocumentIds.contains(group.documentId)
    }

    // MARK: - Starting searches

    /// Starts a reference search for the symbol at the active editor caret or
    /// selection.
    public func findReferences(in model: WorkbenchViewModel, includeDeclaration: Bool = false) {
        guard let documentId = model.activeDocumentId,
              let document = model.documents[documentId] else {
            return
        }
        let text = DocumentEditorText.resolvedText(for: document).text
        let ns = text as NSString
        let caretOffset: Int
        if let selection = document.selection, selection.location != NSNotFound {
            caretOffset = min(max(0, selection.location), ns.length)
        } else {
            caretOffset = DocumentEditorText.utf16Location(
                line: document.cursorLine,
                column: document.cursorColumn,
                in: text
            )
        }
        guard let anchor = SymbolAnchorResolver.anchor(
            forCaretUTF16Offset: caretOffset,
            in: text,
            languageId: model.effectiveLanguage(for: document).lspLanguageIdentifier
        ) else {
            return
        }
        let starts = DocumentEditorText.lineStarts(in: text)
        let position = Self.lspPosition(forUTF16Offset: anchor.range.location, in: text, lineStarts: starts)
        let endPosition = Self.lspPosition(forUTF16Offset: anchor.range.end, in: text, lineStarts: starts)
        let originRange = LspRange(start: position, end: endPosition)
        let displaySymbol = Self.displaySymbol(
            identifier: anchor.symbol,
            line: position.line + 1,
            column: position.character + 1,
            model: model,
            documentId: documentId
        )
        let path = document.fileURL?.path ?? ""
        let uri = document.fileURL?.absoluteString ?? "untitled:\(documentId)"
        let query = ReferenceQuery(
            path: path,
            uri: uri,
            position: position,
            originRange: originRange,
            symbol: anchor.symbol,
            displaySymbol: displaySymbol,
            includeDeclaration: includeDeclaration,
            scope: .entireSolution,
            originDocumentId: canonicalPath(path)
        )
        guard !path.isEmpty else {
            queryWithFailedSearch(
                query,
                message: "Save this document before searching for references."
            )
            return
        }
        lastModel = model
        if document.editableText != nil {
            model.languageWorkspace?.sync(document)
        }
        startSearch(
            query: query,
            in: model,
            preserveSelection: nil,
            preserveCollapsed: false
        )
    }

    /// Starts a search at an explicit declaration position. CodeLens reference
    /// counts use this with `includeDeclaration: false`.
    public func findReferences(
        in model: WorkbenchViewModel,
        documentId: String,
        position: LspPosition,
        symbol: String,
        includeDeclaration: Bool = false
    ) {
        guard let document = model.documents[documentId] else { return }
        let identifier = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { return }
        let path = document.fileURL?.path ?? ""
        let uri = document.fileURL?.absoluteString ?? "untitled:\(documentId)"
        let displaySymbol = Self.displaySymbol(
            identifier: identifier,
            line: position.line + 1,
            column: position.character + 1,
            model: model,
            documentId: documentId
        )
        let identifierLength = (identifier as NSString).length
        let originRange = LspRange(
            start: position,
            end: LspPosition(line: position.line, character: position.character + identifierLength)
        )
        let query = ReferenceQuery(
            path: path,
            uri: uri,
            position: position,
            originRange: originRange,
            symbol: identifier,
            displaySymbol: displaySymbol,
            includeDeclaration: includeDeclaration,
            scope: .entireSolution,
            originDocumentId: canonicalPath(path)
        )
        guard !path.isEmpty else {
            queryWithFailedSearch(
                query,
                message: "Save this document before searching for references."
            )
            return
        }
        lastModel = model
        if document.editableText != nil {
            model.languageWorkspace?.sync(document)
        }
        startSearch(
            query: query,
            in: model,
            preserveSelection: nil,
            preserveCollapsed: false
        )
    }

    private func queryWithFailedSearch(_ query: ReferenceQuery, message: String) {
        dismiss()
        self.query = query
        statusMessage = message
        phase = .failed(message)
        isPresented = true
    }

    private func startSearch(
        query: ReferenceQuery,
        in model: WorkbenchViewModel,
        preserveSelection: String?,
        preserveCollapsed: Bool
    ) {
        generation += 1
        let requestGeneration = generation
        searchTask?.cancel()
        searchTask = nil
        if let oldSearchId = searchId, !oldSearchId.isEmpty, let oldBackend = activeBackend {
            Task { _ = await oldBackend.cancel(searchId: oldSearchId) }
        }
        searchId = nil
        nextOffset = nil
        lastModel = model
        backendOverrideOrActive(for: model, query: query)

        self.query = query
        rows = []
        rowIndexByID.removeAll()
        rowIndicesByDocumentId.removeAll()
        canonicalPathByDocumentId.removeAll()
        staleCanonicalPaths.removeAll()
        staleDocumentIds.removeAll()
        selectedLocationID = preserveSelection
        totalRows = 0
        totalGroups = 0
        hasMorePages = false
        isTruncated = false
        statusMessage = ""
        if !preserveCollapsed { collapsedGroupIds.removeAll() }
        phase = .searching
        isPresented = true

        guard let backend = activeBackend else {
            statusMessage = "Language service is unavailable."
            phase = .failed(statusMessage)
            return
        }
        let backendQuery = ReferenceBackendQuery(
            path: query.path,
            line: query.position.line,
            character: query.position.character,
            includeDeclaration: query.includeDeclaration,
            pageSize: pageSize
        )
        searchTask = Task { @MainActor [weak self] in
            do {
                let page = try await backend.start(backendQuery) { [weak self] partial in
                    guard let self, self.generation == requestGeneration,
                          self.phase == .searching, self.rows.isEmpty else { return }
                    self.applyPage(partial, generation: requestGeneration, isFirstPage: true,
                                   preservedSelection: preserveSelection, isPartial: true)
                }
                guard let self, !Task.isCancelled, requestGeneration == self.generation else {
                    if !page.searchId.isEmpty { _ = await backend.cancel(searchId: page.searchId) }
                    return
                }
                self.applyPage(
                    page,
                    generation: requestGeneration,
                    isFirstPage: self.rows.isEmpty,
                    preservedSelection: preserveSelection
                )
            } catch is CancellationError {
                guard let self, requestGeneration == self.generation else { return }
                if self.phase == .searching {
                    self.phase = .cancelled
                }
            } catch {
                guard let self, !Task.isCancelled, requestGeneration == self.generation else { return }
                let message = Self.errorMessage(error)
                self.statusMessage = message
                self.phase = .failed(message)
            }
        }
    }

    // MARK: - Paging

    public func loadNextPage() {
        guard phase != .searching, phase != .cancelled,
              hasMorePages,
              let searchId, !searchId.isEmpty,
              let offset = nextOffset,
              let backend = activeBackend else {
            return
        }
        generation += 1
        let requestGeneration = generation
        searchTask?.cancel()
        phase = .searching
        statusMessage = ""
        let preservedSelection = selectedLocationID
        let pageSize = self.pageSize
        searchTask = Task { @MainActor [weak self] in
            do {
                let page = try await backend.page(searchId: searchId, offset: offset, pageSize: pageSize)
                guard let self, !Task.isCancelled, requestGeneration == self.generation else { return }
                self.applyPage(
                    page,
                    generation: requestGeneration,
                    isFirstPage: false,
                    preservedSelection: preservedSelection
                )
            } catch is CancellationError {
                guard let self, requestGeneration == self.generation else { return }
                if self.phase == .searching {
                    self.phase = .cancelled
                }
            } catch {
                guard let self, !Task.isCancelled, requestGeneration == self.generation else { return }
                let message = Self.errorMessage(error)
                self.statusMessage = message
                self.phase = self.rows.isEmpty ? .failed(message) : .complete
                self.hasMorePages = !self.rows.isEmpty && self.nextOffset != nil
            }
        }
    }

    public func cancel() {
        guard phase == .searching || searchTask != nil else { return }
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        if let searchId, !searchId.isEmpty, let backend = activeBackend {
            Task { _ = await backend.cancel(searchId: searchId) }
        }
        hasMorePages = false
        phase = .cancelled
    }

    public func resume() {
        guard phase == .cancelled, let query, let model = lastModel else { return }
        let preservedSelection = selectedLocationID
        startSearch(
            query: query,
            in: model,
            preserveSelection: preservedSelection,
            preserveCollapsed: true
        )
    }

    private func applyPage(
        _ page: ReferenceBackendPage,
        generation requestGeneration: Int,
        isFirstPage: Bool,
        preservedSelection: String?,
        isPartial: Bool = false
    ) {
        guard requestGeneration == generation else { return }
        switch page.status {
        case .cancelled:
            hasMorePages = false
            phase = .cancelled
            return
        case .unsupported:
            let message = page.message.isEmpty
                ? "The active language service doesn’t support references."
                : page.message
            statusMessage = message
            phase = .failed(message)
            return
        case .found, .empty:
            break
        }
        if !page.searchId.isEmpty {
            searchId = page.searchId
        }
        isTruncated = page.truncated
        let backendStaleDocumentIds = Set(page.groups.filter(\.stale).map(\.documentId))
        if !backendStaleDocumentIds.isEmpty {
            staleDocumentIds.formUnion(backendStaleDocumentIds)
        }
        let originCanonical = query.map { canonicalPath($0.path) } ?? ""
        let originRange = query?.originRange
        for backendRow in page.rows {
            let canonicalRowPath = canonicalPath(backendRow.path)
            let dedupID = ReferenceLocation.deduplicationKey(
                documentId: backendRow.documentId,
                range: backendRow.range
            )
            let isDeclaration = originRange != nil
                && backendRow.range == originRange
                && (backendRow.documentId == originCanonical || canonicalRowPath == originCanonical)
            let rowStale = backendRow.stale
                || backendStaleDocumentIds.contains(backendRow.documentId)
                || staleDocumentIds.contains(backendRow.documentId)
                || staleCanonicalPaths.contains(canonicalRowPath)
            let preview = ReferencePreview(
                lineText: backendRow.preview,
                range: backendRow.range,
                symbol: query?.symbol ?? ""
            )
            let location = ReferenceLocation(
                id: dedupID,
                documentId: backendRow.documentId,
                uri: backendRow.uri,
                path: backendRow.path,
                range: backendRow.range,
                preview: preview,
                isDeclaration: isDeclaration,
                documentVersion: backendRow.documentVersion,
                stale: rowStale
            )
            if let existingIndex = rowIndexByID[dedupID], rows.indices.contains(existingIndex) {
                let merged = rows[existingIndex].merging(with: location)
                if merged != rows[existingIndex] {
                    rows[existingIndex] = merged
                }
                continue
            }
            let newIndex = rows.count
            rows.append(location)
            rowIndexByID[dedupID] = newIndex
            rowIndicesByDocumentId[backendRow.documentId, default: []].append(newIndex)
            if canonicalPathByDocumentId[backendRow.documentId] == nil {
                canonicalPathByDocumentId[backendRow.documentId] = canonicalRowPath
            }
        }

        for groupInfo in page.groups {
            if groupInfo.stale || (groupInfo.currentVersion != 0 && groupInfo.currentVersion != groupInfo.documentVersion) {
                staleDocumentIds.insert(groupInfo.documentId)
                if !groupInfo.path.isEmpty {
                    staleCanonicalPaths.insert(canonicalPath(groupInfo.path))
                }
            }
            if canonicalPathByDocumentId[groupInfo.documentId] == nil, !groupInfo.path.isEmpty {
                canonicalPathByDocumentId[groupInfo.documentId] = canonicalPath(groupInfo.path)
            }
        }
        if !staleDocumentIds.isEmpty {
            markRowsStale(inDocumentIds: staleDocumentIds)
        }

        totalRows = max(page.totalRows, rows.count)
        totalGroups = max(page.totalGroups, rowIndicesByDocumentId.count)
        nextOffset = page.nextOffset
        hasMorePages = page.hasMore && page.nextOffset != nil
        statusMessage = page.message
        phase = isPartial ? .searching : .complete

        if isFirstPage {
            if let preservedSelection, rowIndexByID[preservedSelection] != nil {
                selectedLocationID = preservedSelection
            } else if let first = firstRowID() {
                selectedLocationID = first
            } else {
                selectedLocationID = nil
            }
        } else if selectedLocationID == nil {
            selectedLocationID = firstRowID()
        }
    }

    private func firstRowID() -> String? {
        for group in groups where group.isExpanded {
            if let first = group.rows.first { return first.id }
        }
        return rows.first?.id
    }

    private func markRowsStale(inDocumentIds documentIds: Set<String>) {
        for documentId in documentIds {
            guard let indices = rowIndicesByDocumentId[documentId] else { continue }
            for index in indices where rows.indices.contains(index) && !rows[index].stale {
                rows[index].stale = true
            }
        }
    }

    // MARK: - Refresh and query controls

    public func refresh(in model: WorkbenchViewModel) {
        guard let query else { return }
        lastModel = model
        if let document = model.documents.values.first(where: {
            DiagnosticTargetIdentity.pathsMatch($0.fileURL?.path, query.path)
        }), document.editableText != nil {
            model.languageWorkspace?.sync(document)
        }
        startSearch(
            query: query,
            in: model,
            preserveSelection: selectedLocationID,
            preserveCollapsed: true
        )
    }

    public func setIncludeDeclaration(_ include: Bool, in model: WorkbenchViewModel) {
        guard let query, query.includeDeclaration != include else { return }
        let updated = ReferenceQuery(
            path: query.path,
            uri: query.uri,
            position: query.position,
            originRange: query.originRange,
            symbol: query.symbol,
            displaySymbol: query.displaySymbol,
            includeDeclaration: include,
            scope: query.scope,
            originDocumentId: query.originDocumentId
        )
        lastModel = model
        startSearch(
            query: updated,
            in: model,
            preserveSelection: selectedLocationID,
            preserveCollapsed: true
        )
    }

    public func setScope(_ scope: ReferenceScope, in model: WorkbenchViewModel) {
        guard let query, query.scope != scope else { return }
        let updated = ReferenceQuery(
            path: query.path,
            uri: query.uri,
            position: query.position,
            originRange: query.originRange,
            symbol: query.symbol,
            displaySymbol: query.displaySymbol,
            includeDeclaration: query.includeDeclaration,
            scope: scope,
            originDocumentId: query.originDocumentId
        )
        lastModel = model
        startSearch(
            query: updated,
            in: model,
            preserveSelection: selectedLocationID,
            preserveCollapsed: true
        )
    }

    // MARK: - Selection, grouping and stale marking

    public func selectLocation(_ id: String?) {
        guard let id else {
            selectedLocationID = nil
            return
        }
        guard rowIndexByID[id] != nil else { return }
        selectedLocationID = id
    }

    public func toggleGroup(_ documentId: String) {
        if collapsedGroupIds.contains(documentId) {
            collapsedGroupIds.remove(documentId)
        } else {
            collapsedGroupIds.insert(documentId)
        }
    }

    public func toggleAllGroups() {
        let ids = groups.map(\.documentId)
        guard !ids.isEmpty else { return }
        if collapsedGroupIds.isSuperset(of: ids) {
            collapsedGroupIds.subtract(ids)
        } else {
            collapsedGroupIds.formUnion(ids)
        }
    }

    /// Marks the results belonging to an edited document stale immediately.
    /// The mark survives across page loads so an in-flight page cannot add
    /// seemingly fresh rows for the edited document.
    public func documentEdited(path: String, revision: Int) {
        guard query != nil else { return }
        let canonical = canonicalPath(path)
        staleCanonicalPaths.insert(canonical)
        let matchingIds = canonicalPathByDocumentId
            .filter { $0.value == canonical }
            .map(\.key)
        if !matchingIds.isEmpty {
            staleDocumentIds.formUnion(matchingIds)
            markRowsStale(inDocumentIds: Set(matchingIds))
        }
    }

    public func navigationTarget(for location: ReferenceLocation) -> NavigationTarget {
        let matched = location.preview.match.trimmingCharacters(in: .whitespacesAndNewlines)
        let symbol = matched.isEmpty ? (query?.symbol ?? "reference") : matched
        return NavigationTarget(
            uri: location.uri,
            path: location.path,
            fileName: location.fileName,
            project: location.projectLabel,
            folder: nil,
            line: location.range.start.line,
            character: location.range.start.character,
            symbol: symbol,
            detail: location.preview.lineText,
            range: location.range
        )
    }

    public func activate(_ location: ReferenceLocation, in model: WorkbenchViewModel) {
        selectedLocationID = location.id
        activate(navigationTarget(for: location), in: model)
    }

    public func activate(_ target: NavigationTarget, in model: WorkbenchViewModel) {
        if let match = rows.first(where: { row in
            row.range.start.line == target.line
                && row.range.start.character == target.character
                && (row.uri == target.uri || DiagnosticTargetIdentity.pathsMatch(row.path, target.path))
        }) {
            selectedLocationID = match.id
        }
        Task { @MainActor [weak model] in
            guard let model else { return }
            _ = await model.openLocation(target)
        }
    }

    public func dismiss() {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        if let searchId, !searchId.isEmpty, let backend = activeBackend {
            Task { _ = await backend.cancel(searchId: searchId) }
        }
        searchId = nil
        nextOffset = nil
        activeBackend = nil
        query = nil
        rows = []
        rowIndexByID.removeAll()
        rowIndicesByDocumentId.removeAll()
        canonicalPathByDocumentId.removeAll()
        canonicalPathCache.removeAll()
        staleCanonicalPaths.removeAll()
        staleDocumentIds.removeAll()
        collapsedGroupIds.removeAll()
        selectedLocationID = nil
        totalRows = 0
        totalGroups = 0
        hasMorePages = false
        isTruncated = false
        statusMessage = ""
        phase = .idle
        isPresented = false
    }

    // MARK: - Helpers

    private func backendOverrideOrActive(for model: WorkbenchViewModel, query: ReferenceQuery) {
        if let backendOverride {
            activeBackend = backendOverride
            return
        }
        let document = model.openDocuments.first { document in
            document.fileURL.map { DiagnosticTargetIdentity.pathsMatch($0.path, query.path) } ?? false
        } ?? model.activeDocument
        guard let document, model.supportsLanguageIntelligence(for: document) else {
            activeBackend = nil
            return
        }
        let language = model.effectiveLanguage(for: document)
        if let workspace = model.languageWorkspace,
           workspace.version(for: query.path, language: language) != nil,
           let session = workspace.managedSession(for: document) {
            activeBackend = SessionReferenceSearchBackend(session: session)
        } else {
            activeBackend = nil
        }
    }

    private func canonicalPath(_ path: String) -> String {
        if path.isEmpty { return "" }
        if let cached = canonicalPathCache[path] { return cached }
        let canonical = DiagnosticTargetIdentity.canonicalPath(path)
        canonicalPathCache[path] = canonical
        return canonical
    }

    private static func errorMessage(_ error: Error) -> String {
        let text = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? error.localizedDescription : text
    }

    static func lspPosition(
        forUTF16Offset offset: Int,
        in text: String,
        lineStarts: [Int]
    ) -> LspPosition {
        let ns = text as NSString
        let clamped = min(max(0, offset), ns.length)
        let lineIndex = DocumentEditorText.lineIndex(
            forUTF16Location: clamped,
            lineStarts: lineStarts
        )
        let lineStart = lineStarts.indices.contains(lineIndex) ? lineStarts[lineIndex] : 0
        return LspPosition(line: lineIndex, character: max(0, clamped - lineStart))
    }

    static func displaySymbol(
        identifier: String,
        line: Int,
        column: Int,
        model: WorkbenchViewModel,
        documentId: String
    ) -> String {
        let outline = model.outline(for: documentId)
        let path = outline.path(at: line, column: column)
        guard let last = path.last, last.name == identifier || last.breadcrumbTitle.hasPrefix(identifier) else {
            return identifier
        }
        switch last.kind {
        case .namespace, .module, .heading:
            return identifier
        case .type, .interface, .enumType:
            return last.name
        default:
            let parentType = path.dropLast().last { entry in
                entry.kind == .type || entry.kind == .interface || entry.kind == .enumType
            }
            if let parentType {
                return "\(parentType.name).\(last.breadcrumbTitle)"
            }
            return last.breadcrumbTitle
        }
    }
}

// MARK: - Roslyn/UniFFI backend adapter

struct SessionReferenceSearchBackend: ReferenceSearchBackend {
    let session: any ManagedLanguageSession

    private final class Listener: MinkLsp.ReferenceListener {
        let deliver: @MainActor @Sendable (ReferenceBackendPage) -> Void

        init(_ deliver: @escaping @MainActor @Sendable (ReferenceBackendPage) -> Void) {
            self.deliver = deliver
        }

        func firstPage(page: MinkLsp.ReferenceSearchPage) {
            let mapped = SessionReferenceSearchBackend.map(page)
            Task { @MainActor in deliver(mapped) }
        }
    }

    func start(
        _ query: ReferenceBackendQuery,
        onFirstPage: @escaping @MainActor @Sendable (ReferenceBackendPage) -> Void
    ) async throws -> ReferenceBackendPage {
        let page = try await session.streamReferenceSearch(
            path: query.path,
            line: UInt32(clamping: query.line),
            character: UInt32(clamping: query.character),
            includeDeclaration: query.includeDeclaration,
            pageSize: UInt32(clamping: query.pageSize),
            listener: Listener(onFirstPage)
        )
        return Self.map(page)
    }

    func page(searchId: String, offset: Int, pageSize: Int) async throws -> ReferenceBackendPage {
        let session = self.session
        let raw = try await Task.detached(priority: .userInitiated) { [session] in
            try session.referenceSearchPage(
                searchId: searchId,
                offset: UInt32(clamping: offset),
                pageSize: UInt32(clamping: pageSize)
            )
        }.value
        return Self.map(raw)
    }

    func cancel(searchId: String) async -> Bool {
        let session = self.session
        return await Task.detached(priority: .userInitiated) { [session] in
            session.cancelReferenceSearch(searchId: searchId)
        }.value
    }

    func validate(searchId: String) async throws -> ReferenceBackendValidation {
        let session = self.session
        let validation = try await Task.detached(priority: .userInitiated) { [session] in
            try session.validateReferenceSearch(searchId: searchId)
        }.value
        return ReferenceBackendValidation(
            stale: validation.stale,
            staleDocumentIds: Set(validation.documents.filter(\.stale).map(\.documentId))
        )
    }

    static func map(_ page: MinkLsp.ReferenceSearchPage) -> ReferenceBackendPage {
        let status: ReferenceBackendStatus
        switch page.status {
        case .found: status = .found
        case .empty: status = .empty
        case .unsupported: status = .unsupported
        case .cancelled: status = .cancelled
        }
        var rows: [ReferenceBackendRow] = []
        var groups: [ReferenceBackendGroupInfo] = []
        for group in page.groups {
            groups.append(
                ReferenceBackendGroupInfo(
                    documentId: group.documentId,
                    uri: group.uri,
                    path: group.path,
                    documentVersion: Int(group.documentVersion),
                    currentVersion: Int(group.currentVersion),
                    stale: group.stale
                )
            )
            for row in group.rows {
                rows.append(
                    ReferenceBackendRow(
                        id: row.id,
                        documentId: row.documentId,
                        uri: row.uri,
                        path: row.path,
                        range: domainRange(row.range),
                        preview: row.preview,
                        documentVersion: Int(row.documentVersion),
                        stale: row.stale
                    )
                )
            }
        }
        return ReferenceBackendPage(
            searchId: page.searchId,
            status: status,
            message: page.message,
            rows: rows,
            groups: groups,
            totalRows: Int(page.totalRows),
            totalGroups: Int(page.totalGroups),
            hasMore: page.hasMore,
            nextOffset: page.nextOffset.map { Int($0) },
            truncated: page.truncated,
            querySymbol: page.query.symbol,
            queryIncludeDeclaration: page.query.includeDeclaration,
            queryScope: page.query.scope
        )
    }

    private static func domainRange(_ range: MinkLsp.LspRange) -> LspRange {
        LspRange(
            start: LspPosition(line: Int(range.start.line), character: Int(range.start.character)),
            end: LspPosition(line: Int(range.end.line), character: Int(range.end.character))
        )
    }
}
