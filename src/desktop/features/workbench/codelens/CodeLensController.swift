import Foundation
import MinkLsp
import Observation

/// Owns CodeLens usage-count annotations for the active C# document (#78).
///
/// Counts are annotations attached to declarations from the document outline;
/// source text, line numbers, selection, scroll offset and undo history are
/// never touched. Requests are version-checked and batched (at most 64
/// declarations per call), cancelled when the document or viewport changes,
/// and responses for a moved or edited declaration are discarded so a
/// declaration can never inherit a neighboring member's count.
@Observable
@MainActor
public final class CodeLensController {
    public static let maxDeclarationsPerRequest = 64
    public static let editDebounce: Duration = .milliseconds(350)
    private static let viewportDebounce: Duration = .milliseconds(60)
    private static let indexCapacity = 512

    public private(set) var annotations: [CodeLensAnnotation] = []
    public private(set) var currentDocumentId: String?
    public private(set) var currentPath: String?
    public private(set) var currentVersion: Int = 0
    public private(set) var statusMessage: String = ""

    @ObservationIgnored private var currentText: String = ""
    @ObservationIgnored private var currentLanguage: DocumentLanguage = .csharp
    @ObservationIgnored private var lineStarts: [Int] = [0]
    @ObservationIgnored private weak var lastModel: WorkbenchViewModel?
    @ObservationIgnored private var backendOverride: (any CodeLensBackend)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var visibleLines: ClosedRange<Int>?

    // Keep only small count records, never source buffers or reference locations.
    @ObservationIgnored private var usageIndex: [String: (count: CodeLensBackendCount, expires: ContinuousClock.Instant)] = [:]

    public init() {}

    /// Test seam: supply a deterministic usage-count backend.
    func installBackend(_ backend: any CodeLensBackend) {
        backendOverride = backend
    }

    func removeBackendOverride() {
        backendOverride = nil
    }

    // MARK: - Snapshot / edit synchronization

    /// Called by the workbench after an edit. Parses fresh declarations (all
    /// pending) and discards any previous response mapping so a moved
    /// declaration cannot inherit a neighbor's count.
    public func documentDidChange(
        documentId: String,
        path: String?,
        text: String,
        version: Int
    ) {
        guard let model = lastModel, model.activeDocumentId == documentId else { return }
        let sameSnapshot = currentDocumentId == documentId
            && currentPath == path
            && currentText == text
            && currentVersion == version
        if sameSnapshot {
            return
        }
        let language = resolvedLanguage(documentId: documentId)
        let documentChanged = currentDocumentId != documentId
        let hasLanguageBackend = resolveBackend(in: model) != nil
        synchronizeSnapshot(
            documentId: documentId,
            path: path,
            text: text,
            version: version,
            language: language,
            includeUsageAnnotations: hasLanguageBackend
        )
        if documentChanged {
            visibleLines = nil
        }
        mergeTestLenses(in: model)
        if hasLanguageBackend {
            scheduleRefresh(in: model)
        }
    }

    // A caller can change in another file without moving the declaration.
    func workspaceDidChange() {
        usageIndex.removeAll(keepingCapacity: true)
        generation += 1
        progressTask?.cancel()
        progressTask = nil
        requestTask?.cancel()
        requestTask = nil
        debounceTask?.cancel()
        guard let model = lastModel, currentDocumentId == model.activeDocumentId else { return }
        if resolveBackend(in: model) != nil {
            restoreCounts(in: model)
            mergeTestLenses(in: model)
            if !annotations.isEmpty { scheduleRefresh(in: model) }
        } else {
            mergeTestLenses(in: model)
        }
    }

    /// Lightweight synchronization hook called whenever Test Explorer
    /// discovery or outcomes change. Updates only inline test lenses and never
    /// re-tokenizes the document or discards cached usage counts.
    public func syncInlineTestLenses(in model: WorkbenchViewModel) {
        lastModel = model
        guard let documentId = model.activeDocumentId,
              let document = model.documents[documentId] else {
            clearTestLenses()
            return
        }
        let language = model.effectiveLanguage(for: document)
        let text = DocumentEditorText.resolvedText(for: document).text
        let path = document.fileURL?.path
        if currentDocumentId != documentId
            || currentPath != path
            || currentText != text
            || currentLanguage != language {
            refresh(in: model, waitForViewport: true)
            return
        }
        mergeTestLenses(in: model)
    }

    private func scheduleRefresh(in model: WorkbenchViewModel) {
        let expectedGeneration = generation
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self, weak model] in
            do {
                try await Task.sleep(for: Self.editDebounce)
            } catch {
                return
            }
            guard let self, let model, !Task.isCancelled,
                  self.generation == expectedGeneration else { return }
            self.requestPendingCounts(in: model)
        }
    }

    /// Re-reads the active document from the model. Safe to call on view
    /// appearance, tab changes and refreshes; never mutates editor state.
    public func refresh(in model: WorkbenchViewModel, waitForViewport: Bool = false) {
        lastModel = model
        guard let documentId = model.activeDocumentId,
              let document = model.documents[documentId] else {
            progressTask?.cancel()
            progressTask = nil
            requestTask?.cancel()
            requestTask = nil
            debounceTask?.cancel()
            debounceTask = nil
            annotations = []
            currentDocumentId = nil
            currentPath = nil
            currentText = ""
            lineStarts = [0]
            visibleLines = nil
            return
        }
        let text = DocumentEditorText.resolvedText(for: document).text
        let path = document.fileURL?.path
        let language = model.effectiveLanguage(for: document)
        if document.editableText != nil, language == .csharp {
            model.languageWorkspace?.sync(document)
        }
        let hasLanguageBackend = hasBackend(in: model)
        let documentChanged = currentDocumentId != documentId
        if currentDocumentId != documentId
            || currentPath != path
            || currentText != text
            || currentLanguage != language {
            synchronizeSnapshot(
                documentId: documentId,
                path: path,
                text: text,
                version: document.recoveryRevision,
                language: language,
                includeUsageAnnotations: hasLanguageBackend
            )
            if documentChanged { visibleLines = nil }
        } else if hasLanguageBackend,
                  !annotations.contains(where: { !$0.isTestLensOnly }),
                  let path, !path.isEmpty, language == .csharp {
            // Rebuild usage annotations after a period without a language service.
            rebuildPendingAnnotations(path: path)
        } else if hasLanguageBackend && requestTask != nil {
            mergeTestLenses(in: model)
            return
        }

        if hasLanguageBackend {
            restoreCounts(in: model)
            mergeTestLenses(in: model)
            if !waitForViewport || visibleLines != nil { requestPendingCounts(in: model) }
        } else {
            annotations.removeAll { !$0.isTestLensOnly }
            mergeTestLenses(in: model)
            statusMessage = ""
        }
    }

    /// Updates the visible declaration-line window (zero-based lines). Only
    /// pending declarations intersecting this range are requested.
    public func updateVisibleLines(_ range: ClosedRange<Int>?, in model: WorkbenchViewModel) {
        lastModel = model
        let normalized = range.map { min($0.lowerBound, $0.upperBound)...max($0.lowerBound, $0.upperBound) }
        guard normalized != visibleLines else { return }
        visibleLines = normalized
        guard hasBackend(in: model) else { return }
        progressTask?.cancel()
        progressTask = nil
        requestTask?.cancel()
        requestTask = nil
        debounceTask?.cancel()
        guard normalized != nil else { return }
        debounceTask = Task { [weak self, weak model] in
            try? await Task.sleep(for: Self.viewportDebounce)
            guard !Task.isCancelled, let model else { return }
            self?.requestPendingCounts(in: model)
        }
    }

    private func synchronizeSnapshot(
        documentId: String,
        path: String?,
        text: String,
        version: Int,
        language: DocumentLanguage,
        includeUsageAnnotations: Bool = true
    ) {
        generation += 1
        progressTask?.cancel()
        progressTask = nil
        requestTask?.cancel()
        requestTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        currentDocumentId = documentId
        currentPath = path
        currentText = text
        currentVersion = version
        currentLanguage = language
        statusMessage = ""
        lineStarts = DocumentEditorText.lineStarts(in: text)
        if includeUsageAnnotations {
            rebuildPendingAnnotations(path: path)
        } else {
            annotations = []
        }
    }

    private func restoreCounts(in model: WorkbenchViewModel) {
        guard let path = currentPath, !annotations.isEmpty else { return }
        let version = requestVersion(for: path, in: model)
        let now = ContinuousClock.now
        var updated = annotations
        for index in annotations.indices {
            let annotation = annotations[index]
            if annotation.isTestLensOnly { continue }
            if let entry = usageIndex[annotation.id], entry.expires > now,
               entry.count.currentVersion == version, entry.count.path == path,
               entry.count.range == annotation.range {
                updated[index].references = entry.count.references
                updated[index].implementations = entry.count.implementations
            } else {
                updated[index].references = .calculating
                updated[index].implementations = .calculating
                updated[index].showsProgress = true
            }
        }
        if updated != annotations { annotations = updated }
    }

    private func rebuildPendingAnnotations(path: String?) {
        guard currentLanguage == .csharp, let path, !path.isEmpty else {
            annotations = []
            return
        }
        let declarations = CodeLensDeclarationBuilder.declarations(
            text: currentText,
            path: path,
            version: currentVersion,
            language: currentLanguage,
            lineStarts: lineStarts
        )
        annotations = declarations.map { declaration in
            CodeLensAnnotation(
                id: declaration.id,
                documentId: currentDocumentId,
                path: declaration.path,
                name: declaration.name,
                qualifiedName: declaration.qualifiedName,
                kind: declaration.kind,
                range: declaration.range,
                documentVersion: declaration.documentVersion,
                references: .calculating,
                implementations: .calculating
            )
        }
    }

    private func mergeTestLenses(in model: WorkbenchViewModel) {
        guard currentLanguage == .csharp, let path = currentPath, !path.isEmpty else {
            clearTestLenses()
            return
        }
        let lenses = model.testExplorerController.inlineTestLenses(
            for: path,
            text: currentText,
            version: currentVersion
        )
        var usedIndices = Set<Int>()
        var updatedUsage: [CodeLensAnnotation] = []
        updatedUsage.reserveCapacity(annotations.count)
        for var annotation in annotations where !annotation.isTestLensOnly {
            annotation.testLens = nil
            if let index = lenses.indices.first(where: { index in
                guard !usedIndices.contains(index) else { return false }
                let lens = lenses[index]
                guard lens.declarationLine == annotation.anchorLine else { return false }
                return lens.declarationName == annotation.name
                    || annotation.name.hasSuffix("." + lens.declarationName)
            }) {
                annotation.testLens = lenses[index]
                usedIndices.insert(index)
            } else if let index = lenses.indices.first(where: { index in
                !usedIndices.contains(index)
                    && lenses[index].declarationLine == annotation.anchorLine
            }) {
                annotation.testLens = lenses[index]
                usedIndices.insert(index)
            }
            updatedUsage.append(annotation)
        }
        var testOnly: [CodeLensAnnotation] = []
        for index in lenses.indices where !usedIndices.contains(index) {
            let lens = lenses[index]
            let range = LspRange(
                start: LspPosition(line: lens.declarationLine, character: 0),
                end: LspPosition(line: lens.declarationLine, character: 0)
            )
            testOnly.append(
                CodeLensAnnotation(
                    id: lens.id,
                    documentId: currentDocumentId,
                    path: path,
                    name: lens.declarationName,
                    qualifiedName: nil,
                    kind: lens.kind.className != nil ? .type : .method,
                    range: range,
                    documentVersion: currentVersion,
                    references: .unsupported,
                    implementations: .unsupported,
                    testLens: lens,
                    isTestLensOnly: true
                )
            )
        }
        let merged = updatedUsage + testOnly
        if merged != annotations {
            annotations = merged
        }
    }

    private func clearTestLenses() {
        guard annotations.contains(where: { $0.testLens != nil || $0.isTestLensOnly }) else { return }
        var updated = annotations.filter { !$0.isTestLensOnly }
        for index in updated.indices where updated[index].testLens != nil {
            updated[index].testLens = nil
        }
        annotations = updated
    }

    private func resolvedLanguage(documentId: String) -> DocumentLanguage {
        if let model = lastModel, let document = model.documents[documentId] {
            return model.effectiveLanguage(for: document)
        }
        return .csharp
    }

    // MARK: - Requesting counts

    private func hasBackend(in model: WorkbenchViewModel) -> Bool {
        resolveBackend(in: model) != nil
    }

    private func resolveBackend(in model: WorkbenchViewModel) -> (any CodeLensBackend)? {
        if let backendOverride { return backendOverride }
        guard let session = model.languageWorkspace?.session else { return nil }
        return SessionCodeLensBackend(session: session)
    }

    private func requestVersion(for path: String, in model: WorkbenchViewModel) -> Int {
        if let version = model.languageWorkspace?.version(for: path) {
            return version
        }
        if let document = model.documents.values.first(where: {
            $0.fileURL?.path == path
        }), document.recoveryRevision > 0 {
            return document.recoveryRevision
        }
        return currentVersion
    }

    private func requestPendingCounts(in model: WorkbenchViewModel) {
        debounceTask?.cancel()
        debounceTask = nil
        guard let path = currentPath, !path.isEmpty,
              let backend = resolveBackend(in: model) else {
            return
        }
        let requestVersion = requestVersion(for: path, in: model)
        let limitSingleBatch = visibleLines == nil
        let window = visibleLines
        let initialPending = pendingBatch(window: window, excluding: [])
        guard !initialPending.isEmpty else {
            requestTask?.cancel()
            requestTask = nil
            return
        }
        requestTask?.cancel()
        let expectedGeneration = generation
        // Cold solution checksums can take much longer than a useful spinner.
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.generation == expectedGeneration else { return }
            for index in self.annotations.indices where self.annotations[index].isCalculating {
                self.annotations[index].showsProgress = false
            }
        }
        requestTask = Task(priority: .utility) { @MainActor [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.progressTask?.cancel()
                    self?.requestTask = nil
                }
            }
            var attempted = Set<String>()
            var isFirstBatch = true
            while !Task.isCancelled {
                guard let self, self.generation == expectedGeneration else { return }
                let batch = self.pendingBatch(window: window, excluding: attempted)
                guard !batch.isEmpty else { return }
                if limitSingleBatch && !isFirstBatch { return }
                isFirstBatch = false
                attempted.formUnion(batch.map(\.id))
                let sites = batch.map {
                    CodeLensBackendSite(
                        id: $0.id,
                        path: path,
                        range: $0.range,
                        documentVersion: requestVersion
                    )
                }
                do {
                    let results = try await backend.usageCounts(declarations: sites)
                    guard !Task.isCancelled, self.generation == expectedGeneration else { return }
                    self.apply(
                        results,
                        sites: sites,
                        path: path,
                        requestVersion: requestVersion
                    )
                } catch {
                    guard !Task.isCancelled, self.generation == expectedGeneration else { return }
                    self.statusMessage = Self.errorMessage(error)
                }
                // A finished request has no more updates coming. Hide misses until refresh.
                for index in self.annotations.indices where self.annotations[index].isCalculating
                    && attempted.contains(self.annotations[index].id) {
                    self.annotations[index].showsProgress = false
                }
                if limitSingleBatch { return }
            }
        }
    }

    private func pendingBatch(
        window: ClosedRange<Int>?,
        excluding attempted: Set<String>
    ) -> [CodeLensAnnotation] {
        var result: [CodeLensAnnotation] = []
        // Publish visible results without waiting on other cold declarations.
        let limit = window == nil ? Self.maxDeclarationsPerRequest : 1
        result.reserveCapacity(limit)
        for annotation in annotations {
            guard result.count < limit else { break }
            guard annotation.references.isCalculating, !attempted.contains(annotation.id) else { continue }
            if let window, !window.contains(annotation.anchorLine) { continue }
            result.append(annotation)
        }
        return result
    }

    private func apply(
        _ results: [CodeLensBackendCount],
        sites: [CodeLensBackendSite],
        path: String,
        requestVersion: Int
    ) {
        guard !results.isEmpty else { return }
        var byID: [String: CodeLensBackendCount] = [:]
        byID.reserveCapacity(results.count)
        for result in results {
            byID[result.id] = result
        }
        let siteByID = Dictionary(uniqueKeysWithValues: sites.map { ($0.id, $0) })
        var updated = annotations
        var changed = false
        for index in updated.indices {
            let annotation = updated[index]
            guard let site = siteByID[annotation.id],
                  var result = byID[annotation.id] else { continue }
            // Reject responses for a different document/revision or a moved
            // declaration before attaching anything to the current anchor.
            guard result.id == annotation.id,
                  result.path == annotation.path,
                  result.path == path,
                  site.path == path,
                  result.range == annotation.range,
                  result.range == site.range,
                  result.requestedVersion == requestVersion,
                  site.documentVersion == requestVersion,
                  result.currentVersion == requestVersion else {
                continue
            }
            guard !result.references.isStale, !result.implementations.isStale else {
                continue
            }
            if result.implementations.isCalculating, annotation.implementations.confirmedCount != nil {
                result.implementations = annotation.implementations
            }
            if !result.references.isCalculating {
                if usageIndex.count >= Self.indexCapacity, let oldest = usageIndex.min(by: { $0.value.expires < $1.value.expires }) {
                    usageIndex.removeValue(forKey: oldest.key)
                }
                usageIndex[result.id] = (result, .now + .seconds(60))
            }
            if updated[index].references != result.references {
                updated[index].references = result.references
                changed = true
            }
            if updated[index].implementations != result.implementations {
                updated[index].implementations = result.implementations
                changed = true
            }
        }
        if changed {
            annotations = updated
        }
    }

    func implementationResolved(documentId: String, position: LspPosition, count: Int) {
        guard currentDocumentId == documentId, let index = annotations.firstIndex(where: {
            $0.range.start.line == position.line && $0.range.start.character <= position.character
                && position.character < $0.range.end.character
        }) else { return }
        annotations[index].implementations = .confirmed(count)
        usageIndex[annotations[index].id]?.count.implementations = .confirmed(count)
    }

    // MARK: - Activation

    public func annotation(id: String) -> CodeLensAnnotation? {
        annotations.first { $0.id == id }
    }

    public func visibleAnnotations(in lines: ClosedRange<Int>) -> [CodeLensAnnotation] {
        let lower = min(lines.lowerBound, lines.upperBound)
        let upper = max(lines.lowerBound, lines.upperBound)
        return annotations.filter {
            $0.isVisible && $0.anchorLine >= lower && $0.anchorLine <= upper
        }
    }

    /// Routes a click on an annotation to its primary actionable count or
    /// inline test action.
    public func activate(annotationId: String, in model: WorkbenchViewModel) {
        guard let annotation = annotations.first(where: { $0.id == annotationId }) else {
            return
        }
        if let lens = annotation.testLens, !annotation.hasConfirmedCounts {
            let action: CodeLensAction
            if lens.actionTitle == "Cancel" {
                action = .cancelTestRun
            } else if lens.kind.isGroup {
                action = .runAllTests
            } else {
                action = .runTest
            }
            activate(annotationId: annotationId, action: action, in: model)
            return
        }
        let action: CodeLensAction
        if annotation.references.confirmedCount != nil {
            action = .references
        } else {
            action = .implementations
        }
        activate(annotationId: annotationId, action: action, in: model)
    }

    /// Routes a click on one count label or inline test action.
    public func activate(
        annotationId: String,
        action: CodeLensAction,
        in model: WorkbenchViewModel
    ) {
        guard let annotation = annotations.first(where: { $0.id == annotationId }) else {
            return
        }
        switch action {
        case .runTest, .runAllTests, .cancelTestRun:
            guard let lens = annotation.testLens else { return }
            model.testExplorerController.activateInlineTestLens(lens)
            return
        case .inspectTestLens:
            guard let lens = annotation.testLens else { return }
            model.testExplorerController.openInlineTestLensPopover(lens)
            return
        case .references, .implementations:
            break
        }
        guard !annotation.isCalculating,
              annotation.segments.contains(where: { $0.action == action }) else {
            return
        }
        let documentId = currentDocumentId ?? model.activeDocumentId ?? annotation.documentId ?? ""
        switch action {
        case .references:
            model.referencesController.findReferences(
                in: model,
                documentId: documentId,
                position: annotation.range.start,
                symbol: annotation.name,
                includeDeclaration: false
            )
        case .implementations:
            model.performSymbolNavigation(
                .implementation,
                at: annotation.range.start,
                documentId: documentId
            )
        case .runTest, .runAllTests, .cancelTestRun, .inspectTestLens:
            break
        }
    }

    public func dismiss() {
        usageIndex.removeAll()
        generation += 1
        progressTask?.cancel()
        progressTask = nil
        requestTask?.cancel()
        requestTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        annotations = []
        currentDocumentId = nil
        currentPath = nil
        currentText = ""
        currentVersion = 0
        lineStarts = [0]
        visibleLines = nil
        statusMessage = ""
        lastModel = nil
    }

    // MARK: - Geometry support (overlay view)

    /// UTF-16 start offset of every logical line in the snapshotted document.
    var currentLineStarts: [Int] {
        lineStarts
    }

    private static func errorMessage(_ error: Error) -> String {
        let text = String(describing: error).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? error.localizedDescription : text
    }
}

// MARK: - Roslyn/UniFFI backend adapter

struct SessionCodeLensBackend: CodeLensBackend {
    let session: MinkLsp.CSharpSession

    func usageCounts(
        declarations: [CodeLensBackendSite]
    ) async throws -> [CodeLensBackendCount] {
        let sites = declarations.map { site in
            MinkLsp.DeclarationSite(
                id: site.id,
                path: site.path,
                range: MinkLsp.LspRange(
                    start: MinkLsp.Position(
                        line: UInt32(clamping: site.range.start.line),
                        character: UInt32(clamping: site.range.start.character)
                    ),
                    end: MinkLsp.Position(
                        line: UInt32(clamping: site.range.end.line),
                        character: UInt32(clamping: site.range.end.character)
                    )
                ),
                documentVersion: Int64(site.documentVersion)
            )
        }
        let counts = try await session.usageCounts(declarations: sites)
        return counts.map(Self.map)
    }

    static func map(_ counts: MinkLsp.DeclarationCounts) -> CodeLensBackendCount {
        CodeLensBackendCount(
            id: counts.id,
            path: counts.path,
            range: LspRange(
                start: LspPosition(
                    line: Int(counts.range.start.line),
                    character: Int(counts.range.start.character)
                ),
                end: LspPosition(
                    line: Int(counts.range.end.line),
                    character: Int(counts.range.end.character)
                )
            ),
            requestedVersion: Int(counts.documentVersion),
            currentVersion: Int(counts.currentVersion),
            message: counts.message,
            references: map(counts.references),
            implementations: map(counts.implementations)
        )
    }

    static func map(_ value: MinkLsp.UsageCountValue) -> CodeLensCountState {
        switch value.state {
        case .pending:
            return .calculating
        case .confirmed:
            guard let count = value.count else { return .unsupported }
            return value.truncated ? .capped(Int(count)) : .confirmed(Int(count))
        case .unsupported:
            return .unsupported
        case .stale:
            return .stale
        }
    }
}
