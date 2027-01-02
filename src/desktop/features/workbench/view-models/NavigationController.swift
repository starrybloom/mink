import Foundation
import MinkLsp
import Observation

/// Owns symbol navigation (#72, #74, #75), the Back/Forward trail (#73) and
/// Peek Definition (#77): request lifecycle, picker state, bounded previews,
/// unavailable-file explanations and history restoration.
@Observable @MainActor
public final class NavigationController {
    public private(set) var history = NavigationHistory()
    public private(set) var picker: NavigationPickerState?
    public private(set) var peek: PeekPresentation?
    public private(set) var feedback: NavigationFeedback?

    public var isTransientOverlayPresented: Bool {
        picker != nil || peek != nil
    }

    private struct RequestContext {
        let documentID: String
        let path: String
        let fileName: String
        let revision: Int
        let caller: NavigationLocation
        let lspDocument: LspDocument
        let position: LspPosition
    }

    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var jumpToken: Int?
    @ObservationIgnored private var pendingRequestDocumentID: String?
    @ObservationIgnored private var pickerCaller: NavigationLocation?
    @ObservationIgnored private var peekCallerDocumentID: String?

    public init() {}

    // MARK: - Requests

    func request(_ kind: NavigationKind, in model: WorkbenchViewModel) {
        guard let context = makeContext(in: model) else {
            showFeedback(NavigationKind.unsupportedMessage)
            return
        }
        start(kind, context: context, in: model)
    }

    func perform(_ kind: NavigationKind, at position: LspPosition, documentId: String, in model: WorkbenchViewModel) {
        guard let context = makeContext(documentId: documentId, overridePosition: position, in: model) else {
            showFeedback(NavigationKind.unsupportedMessage)
            return
        }
        start(kind, context: context, in: model)
    }

    func requestPeek(in model: WorkbenchViewModel) {
        guard let context = makeContext(in: model) else {
            showFeedback(NavigationKind.unsupportedMessage)
            return
        }
        requestTask?.cancel()
        let token = nextToken()
        dismissPicker(restoreFocus: false)
        dismissPeekWithoutFocus()
        dismissFeedback()

        let service = model.lspService
        let document = context.lspDocument
        let line = context.position.line
        let character = context.position.character
        pendingRequestDocumentID = context.documentID
        requestTask = Task { [weak self, weak model] in
            do {
                let result = try await service.peekDefinition(
                    at: line,
                    character: character,
                    in: document,
                    contextLines: 3
                )
                try Task.checkCancellation()
                guard let self, let model, token == self.generation else { return }
                self.requestTask = nil
                self.pendingRequestDocumentID = nil
                guard !self.isStale(context, in: model) else { return }
                await self.completePeek(result, context: context, in: model)
            } catch is CancellationError {
                return
            } catch {
                guard let self, let model, token == self.generation else { return }
                self.requestTask = nil
                self.pendingRequestDocumentID = nil
                guard !Task.isCancelled, !self.isStale(context, in: model) else { return }
                self.showFeedback(Self.errorMessage(error))
            }
        }
    }

    private func start(_ kind: NavigationKind, context: RequestContext, in model: WorkbenchViewModel) {
        requestTask?.cancel()
        let token = nextToken()
        dismissPicker(restoreFocus: false)
        dismissPeekWithoutFocus()
        dismissFeedback()

        let service = model.lspService
        let document = context.lspDocument
        let line = context.position.line
        let character = context.position.character
        pendingRequestDocumentID = context.documentID
        requestTask = Task { [weak self, weak model] in
            do {
                let result: SymbolNavigationResult
                switch kind {
                case .definition:
                    result = try await service.definition(at: line, character: character, in: document)
                case .implementation:
                    result = try await service.implementations(at: line, character: character, in: document)
                case .typeDefinition:
                    result = try await service.typeDefinition(at: line, character: character, in: document)
                }
                try Task.checkCancellation()
                guard let self, let model, token == self.generation else { return }
                self.requestTask = nil
                self.pendingRequestDocumentID = nil
                guard !self.isStale(context, in: model) else { return }
                self.complete(kind, result: result, context: context, token: token, in: model)
            } catch is CancellationError {
                return
            } catch {
                guard let self, let model, token == self.generation else { return }
                self.requestTask = nil
                self.pendingRequestDocumentID = nil
                guard !Task.isCancelled, !self.isStale(context, in: model) else { return }
                self.showFeedback(Self.errorMessage(error))
            }
        }
    }

    private func complete(
        _ kind: NavigationKind,
        result: SymbolNavigationResult,
        context: RequestContext,
        token: Int,
        in model: WorkbenchViewModel
    ) {
        if result.isUnsupported {
            showFeedback(NavigationKind.unsupportedMessage)
            return
        }
        if kind == .implementation, !result.isTruncated {
            model.codeLensController.implementationResolved(
                documentId: context.documentID, position: context.position, count: result.targets.count
            )
        }
        if result.targets.isEmpty {
            showFeedback(kind.emptyMessage(for: result.originSymbol))
            return
        }
        if result.targets.count == 1 {
            let target = result.targets[0]
            Task { [weak self] in
                _ = await self?.performJump(
                    to: target,
                    from: context.caller,
                    token: token,
                    in: model
                )
            }
            return
        }
        let origin = result.originSymbol.trimmingCharacters(in: .whitespacesAndNewlines)
        let symbol = origin.isEmpty ? (result.targets.first?.symbol ?? "") : origin
        pickerCaller = context.caller
        let state = NavigationPickerState(
            kind: kind,
            symbol: symbol,
            targets: result.targets,
            isTruncated: result.isTruncated
        )
        picker = state
        requestPreview(for: state.selectedTarget, in: model)
    }

    private func completePeek(
        _ result: SymbolPeekResult,
        context: RequestContext,
        in model: WorkbenchViewModel
    ) async {
        if result.navigation.isUnsupported {
            showFeedback(NavigationKind.unsupportedMessage)
            return
        }
        if let preview = result.previews.first {
            presentPeek(
                target: preview.target,
                startLine: preview.startLine,
                lines: preview.lines,
                focusRange: preview.focusRange,
                truncated: preview.truncated,
                callerDocumentID: context.documentID
            )
            return
        }
        if result.navigation.targets.isEmpty {
            showFeedback(NavigationKind.definition.emptyMessage(for: result.navigation.originSymbol))
            return
        }
        guard let target = result.navigation.targets.first else { return }
        let sourceLines = await Self.previewLines(
            for: NavigationTarget(
                uri: target.uri,
                path: target.path,
                fileName: target.fileName,
                project: target.project,
                folder: target.folder,
                line: max(0, target.line - 2),
                character: 0,
                symbol: target.symbol,
                detail: target.detail,
                range: target.range
            ),
            lineCount: 7,
            in: model
        )
        if sourceLines.isEmpty {
            presentPeek(
                target: target,
                startLine: target.line,
                lines: [target.detail ?? target.symbol],
                focusRange: target.range,
                truncated: true,
                callerDocumentID: context.documentID
            )
        } else {
            presentPeek(
                target: target,
                startLine: max(0, target.line - 2),
                lines: sourceLines,
                focusRange: target.range,
                truncated: false,
                callerDocumentID: context.documentID
            )
        }
    }

    private func presentPeek(
        target: NavigationTarget,
        startLine: Int,
        lines: [String],
        focusRange: LspRange?,
        truncated: Bool,
        callerDocumentID: String
    ) {
        peekCallerDocumentID = callerDocumentID
        peek = PeekPresentation(
            target: target,
            startLine: startLine,
            lines: lines,
            focusRange: focusRange,
            truncated: truncated
        )
    }

    // MARK: - Picker interaction

    func movePickerSelection(_ delta: Int, in model: WorkbenchViewModel) {
        guard var state = picker, !state.targets.isEmpty else { return }
        let index = min(max(0, state.selectedIndex + delta), state.targets.count - 1)
        guard index != state.selectedIndex else { return }
        state.selectedIndex = index
        picker = state
        requestPreview(for: state.selectedTarget, in: model)
    }

    func selectPickerRow(_ index: Int, in model: WorkbenchViewModel) {
        guard var state = picker, state.targets.indices.contains(index) else { return }
        guard index != state.selectedIndex else { return }
        state.selectedIndex = index
        picker = state
        requestPreview(for: state.selectedTarget, in: model)
    }

    func openPickerSelection(in model: WorkbenchViewModel) {
        guard let state = picker, let target = state.selectedTarget, let caller = pickerCaller else {
            return
        }
        picker = nil
        pickerCaller = nil
        previewTask?.cancel()
        previewTask = nil
        let token = nextToken()
        Task { [weak self] in
            _ = await self?.performJump(to: target, from: caller, token: token, in: model)
        }
    }

    func cancelPicker(in model: WorkbenchViewModel) {
        guard picker != nil else { return }
        generation += 1
        dismissPicker(restoreFocus: false)
        model.returnFocusToEditor()
    }

    // MARK: - Peek controls

    func dismissPeek(in model: WorkbenchViewModel) {
        guard peek != nil || peekCallerDocumentID != nil else { return }
        dismissPeekWithoutFocus()
        model.returnFocusToEditor()
    }

    func openPeekInEditor(in model: WorkbenchViewModel) async {
        guard let target = peek?.target else { return }
        dismissPeekWithoutFocus()
        _ = await openLocation(target, recordingHistory: true, in: model)
    }

    private func dismissPeekWithoutFocus() {
        peek = nil
        peekCallerDocumentID = nil
    }

    private func dismissPicker(restoreFocus: Bool) {
        previewTask?.cancel()
        previewTask = nil
        picker = nil
        pickerCaller = nil
    }

    // MARK: - Feedback

    func showFeedback(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        feedback = NavigationFeedback(message: trimmed.isEmpty ? "Navigation is unavailable." : trimmed)
    }

    func dismissFeedback() {
        feedback = nil
    }

    // MARK: - Destination jumps

    @discardableResult
    func openLocation(
        _ target: NavigationTarget,
        recordingHistory: Bool,
        in model: WorkbenchViewModel
    ) async -> Bool {
        let caller = recordingHistory ? model.activeDocument.map(NavigationLocation.snapshot(of:)) : nil
        requestTask?.cancel()
        requestTask = nil
        pendingRequestDocumentID = nil
        let token = nextToken()
        dismissPicker(restoreFocus: false)
        dismissPeekWithoutFocus()
        dismissFeedback()
        return await performJump(to: target, from: caller, token: token, in: model)
    }

    private func performJump(
        to target: NavigationTarget,
        from caller: NavigationLocation?,
        token: Int,
        in model: WorkbenchViewModel
    ) async -> Bool {
        guard token == generation else { return false }
        jumpToken = token
        defer { if jumpToken == token { jumpToken = nil } }
        guard let documentID = await resolveDocumentID(for: target, token: token, in: model) else {
            if token == generation { showFeedback(NavigationKind.unavailableMessage(fileName: target.fileName)) }
            return false
        }
        guard token == generation else { return false }
        guard let document = model.documents[documentID] else {
            showFeedback(NavigationKind.unavailableMessage(fileName: target.fileName))
            return false
        }
        let text = DocumentEditorText.resolvedText(for: document).text
        let selection = Self.selectionRange(
            for: target,
            in: text,
            languageId: model.effectiveLanguage(for: document).lspLanguageIdentifier
        )
        guard let applied = model.applyNavigationLocation(
            documentID: documentID,
            selection: selection,
            scrollOffset: nil,
            reveal: true
        ) else {
            showFeedback(NavigationKind.unavailableMessage(fileName: target.fileName))
            return false
        }
        let destination = applied.revealingSelection()
        if let caller, caller != destination {
            history.recordJump(from: caller, to: destination)
        }
        return true
    }

    private func resolveDocumentID(
        for target: NavigationTarget,
        token: Int? = nil,
        in model: WorkbenchViewModel
    ) async -> String? {
        if let path = target.path, !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            if let existing = model.openDocuments.first(where: { document in
                document.fileURL.map { DiagnosticTargetIdentity.pathsMatch($0.path, expanded) } ?? false
            }) {
                if model.activeDocumentId != existing.id { model.activateDocument(existing.id) }
                return existing.id
            }
            if let inMemory = model.documents.values.first(where: { document in
                document.fileURL.map { DiagnosticTargetIdentity.pathsMatch($0.path, expanded) } ?? false
            }) {
                if model.openDocumentIds.contains(inMemory.id) {
                    if model.activeDocumentId != inMemory.id { model.activateDocument(inMemory.id) }
                } else {
                    model.presentDocument(inMemory)
                }
                return model.activeDocumentId
            }
            if let loader = loader(for: expanded, in: model) {
                do {
                    let loaded = try await Task.detached(priority: .userInitiated) { try loader() }.value
                    guard !Task.isCancelled, token == nil || token == generation else { return nil }
                    model.presentDocument(loaded)
                    return model.activeDocumentId
                } catch {
                    return nil
                }
            }
            let url = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            do {
                var loaded = try await Task.detached(priority: .userInitiated) {
                    try Self.loadDocumentFromDisk(at: url)
                }.value
                guard !Task.isCancelled, token == nil || token == generation else { return nil }
                loaded.breadcrumbs = model.fileBreadcrumbs(for: url)
                model.presentDocument(loaded)
                return model.activeDocumentId
            } catch {
                return nil
            }
        }
        if let url = URL(string: target.uri), url.isFileURL {
            let path = url.path
            if let existing = model.openDocuments.first(where: {
                $0.fileURL.map { DiagnosticTargetIdentity.pathsMatch($0.path, path) } ?? false
            }) {
                if model.activeDocumentId != existing.id { model.activateDocument(existing.id) }
                return existing.id
            }
        }
        return nil
    }

    private func loader(
        for path: String,
        in model: WorkbenchViewModel
    ) -> (@Sendable () throws -> WorkbenchDocument)? {
        let canonical = DiagnosticTargetIdentity.canonicalPath(path)
        if let exact = model.documentLoaders[path] ?? model.documentLoaders[canonical] { return exact }
        if let root = model.explorerRevealWorkspaceDirectory {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if canonical.hasPrefix(prefix) {
                let relative = String(canonical.dropFirst(prefix.count))
                for candidate in ["file." + relative, relative] where model.documentLoaders[candidate] != nil {
                    return model.documentLoaders[candidate]
                }
            }
        }
        let name = (canonical as NSString).lastPathComponent
        for id in model.documentLoaders.keys where id.hasSuffix(name) {
            let candidatePath: String?
            if id.hasPrefix("/") {
                candidatePath = id
            } else if let root = model.explorerRevealWorkspaceDirectory {
                if id.hasPrefix("file.") {
                    candidatePath = root + "/" + String(id.dropFirst("file.".count))
                } else if !id.hasPrefix("untitled.") {
                    candidatePath = root + "/" + id
                } else {
                    candidatePath = nil
                }
            } else {
                candidatePath = nil
            }
            if let candidatePath, DiagnosticTargetIdentity.pathsMatch(candidatePath, canonical) {
                return model.documentLoaders[id]
            }
        }
        return nil
    }

    private static func selectionRange(
        for target: NavigationTarget,
        in text: String,
        languageId: String = "csharp"
    ) -> NSRange {
        let ns = text as NSString
        var zeroOffset: Int?
        if let range = target.range {
            let utf16 = LspTextIndex.utf16Range(for: range, in: text)
            if utf16.length > 0 {
                return DocumentEditorText.clampedSelection(
                    NSRange(location: utf16.location, length: utf16.length),
                    in: text
                )
            }
            zeroOffset = utf16.location
        }
        let offset = zeroOffset ?? LspTextIndex.utf16Offset(
            for: LspPosition(line: target.line, character: target.character),
            in: text
        )
        let clamped = min(max(0, offset), ns.length)
        // Some servers return zero-width implementation ranges at the
        // declaration identifier; select the identifier at that exact position.
        if let identifierLength = identifierLength(at: clamped, in: ns, languageId: languageId) {
            return DocumentEditorText.clampedSelection(
                NSRange(location: clamped, length: identifierLength),
                in: text
            )
        }
        return DocumentEditorText.clampedSelection(
            NSRange(location: clamped, length: 0),
            in: text
        )
    }

    private static func identifierLength(
        at offset: Int,
        in ns: NSString,
        languageId: String = "csharp"
    ) -> Int? {
        guard offset >= 0,
              offset < ns.length,
              CompletionTriggerParser.isIdentifierUnit(ns.character(at: offset), languageId: languageId) else {
            return nil
        }
        var end = offset
        while end < ns.length,
              CompletionTriggerParser.isIdentifierUnit(ns.character(at: end), languageId: languageId) {
            end += 1
        }
        let length = end - offset
        return length > 0 ? length : nil
    }

    /// Builds a workbench document from a file outside a loaded workspace.
    nonisolated static func loadDocumentFromDisk(at url: URL) throws -> WorkbenchDocument {
        let location = url.standardizedFileURL.resolvingSymlinksInPath()
        let file = try DocumentFile.read(location)
        let fileName = location.lastPathComponent
        let iconKind: WorkspaceTreeIconKind
        switch location.pathExtension.lowercased() {
        case "cs", "csx": iconKind = .csharp
        case "json": iconKind = .braces
        case "sln", "slnx": iconKind = .solution
        case "csproj", "fsproj", "vbproj", "props", "targets": iconKind = .fileCog
        case "md", "markdown", "txt", "yml", "yaml", "toml": iconKind = .fileText
        default: iconKind = .fileCode
        }
        let language = DocumentLanguage(fileName: fileName, iconKind: iconKind)
        let codeLines = file.data.count <= SourceSyntaxTokenizer.maximumDocumentByteCount
            ? SourceSyntaxTokenizer.tokenize(text: file.text, documentLanguage: language)
            : []
        var document = WorkbenchDocument(
            id: location.path,
            fileName: fileName,
            iconKind: iconKind,
            codeLines: codeLines,
            encoding: file.encodingLabel,
            lineEnding: file.lineEndingLabel,
            language: language.displayName
        )
        document.fileURL = location
        document.baseline = file
        document.editableText = file.text
        return document
    }

    // MARK: - History

    func goBack(in model: WorkbenchViewModel) async {
        guard history.canGoBack else { return }
        await stepHistory(backward: true, in: model)
    }

    func goForward(in model: WorkbenchViewModel) async {
        guard history.canGoForward else { return }
        await stepHistory(backward: false, in: model)
    }

    private func stepHistory(backward: Bool, in model: WorkbenchViewModel) async {
        let originalIndex = history.currentIndex
        requestTask?.cancel()
        requestTask = nil
        pendingRequestDocumentID = nil
        let token = nextToken()
        dismissPicker(restoreFocus: false)
        dismissPeekWithoutFocus()
        dismissFeedback()
        var skipped: [String] = []
        while true {
            guard token == generation else { return }
            guard let entry = backward ? history.stepBack() : history.stepForward() else { break }
            if await restore(entry, in: model, token: token) {
                if let message = Self.skippedMessage(skipped) { showFeedback(message) }
                return
            }
            guard token == generation else { return }
            skipped.append(entry.fileName)
        }
        history.setCurrentIndex(originalIndex)
        if let message = Self.skippedMessage(skipped) { showFeedback(message) }
    }

    private func restore(
        _ location: NavigationLocation,
        in model: WorkbenchViewModel,
        token: Int
    ) async -> Bool {
        guard token == generation else { return false }
        let documentID: String?
        if let path = location.path {
            let target = NavigationTarget(
                uri: URL(fileURLWithPath: path).absoluteString,
                path: path,
                fileName: location.fileName,
                line: max(0, location.cursorLine - 1),
                character: max(0, location.cursorColumn - 1),
                symbol: location.fileName
            )
            documentID = await resolveDocumentID(for: target, token: token, in: model)
        } else if let existing = model.documents[location.documentID] {
            if !model.openDocumentIds.contains(existing.id) {
                model.presentDocument(existing)
            } else if model.activeDocumentId != existing.id {
                model.activateDocument(existing.id)
            }
            documentID = model.activeDocumentId
        } else {
            documentID = nil
        }
        guard token == generation, let documentID, let document = model.documents[documentID] else {
            return false
        }
        let text = DocumentEditorText.resolvedText(for: document).text
        let selection: NSRange
        if let saved = location.selection {
            selection = DocumentEditorText.clampedSelection(saved.range, in: text)
        } else {
            selection = DocumentEditorText.utf16Selection(
                line: location.cursorLine,
                column: location.cursorColumn,
                in: text
            )
        }
        return model.applyNavigationLocation(
            documentID: documentID,
            selection: selection,
            scrollOffset: location.revealsSelection ? nil : location.scrollOffset,
            reveal: location.revealsSelection
        ) != nil
    }

    private static func skippedMessage(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        if names.count == 1 { return NavigationKind.unavailableMessage(fileName: names[0]) }
        let joined = names.joined(separator: ", ")
        return "Skipped \(joined) because the files are unavailable."
    }

    // MARK: - Context and lifecycle

    private func makeContext(in model: WorkbenchViewModel) -> RequestContext? {
        guard let id = model.activeDocumentId else { return nil }
        return makeContext(documentId: id, overridePosition: nil, in: model)
    }

    private func makeContext(
        documentId: String,
        overridePosition: LspPosition?,
        in model: WorkbenchViewModel
    ) -> RequestContext? {
        guard let document = model.documents[documentId],
              model.supportsLanguageIntelligence(for: document),
              let path = document.fileURL?.path,
              document.editableText != nil else {
            return nil
        }
        let text = DocumentEditorText.resolvedText(for: document).text
        let selection = document.selection?.range
            ?? DocumentEditorText.utf16Selection(
                line: document.cursorLine,
                column: document.cursorColumn,
                in: text
            )
        let clamped = DocumentEditorText.clampedSelection(selection, in: text)
        let position = overridePosition
            ?? LspTextIndex.position(forUTF16Offset: clamped.location, in: text)
        let lspDocument = model.lspDocument(for: documentId, text: text)
        return RequestContext(
            documentID: documentId,
            path: path,
            fileName: document.fileName,
            revision: document.recoveryRevision,
            caller: NavigationLocation.snapshot(of: document),
            lspDocument: lspDocument,
            position: position
        )
    }

    private func isStale(_ context: RequestContext, in model: WorkbenchViewModel) -> Bool {
        guard let current = model.documents[context.documentID],
              current.recoveryRevision == context.revision,
              model.activeDocumentId == context.documentID else {
            return true
        }
        return false
    }

    private func nextToken() -> Int {
        generation += 1
        return generation
    }

    func activeDocumentDidChange(to documentID: String?, in model: WorkbenchViewModel) {
        if let requestDocument = pendingRequestDocumentID, requestDocument != documentID {
            requestTask?.cancel()
            requestTask = nil
            pendingRequestDocumentID = nil
            generation += 1
        }
        if picker != nil, pickerCaller?.documentID != documentID {
            generation += 1
            dismissPicker(restoreFocus: false)
        }
        if peek != nil, peekCallerDocumentID != documentID {
            dismissPeekWithoutFocus()
        }
    }

    func serviceDidChange() {
        requestTask?.cancel()
        requestTask = nil
        pendingRequestDocumentID = nil
        // A jump under way already knows its destination, and opening that file
        // can be what starts the service (#1082).
        if jumpToken != generation { generation += 1 }
        dismissPicker(restoreFocus: false)
        dismissPeekWithoutFocus()
        feedback = nil
    }

    func reset() {
        jumpToken = nil
        serviceDidChange()
        history.clear()
    }

    // MARK: - Preview loading

    private func requestPreview(for target: NavigationTarget?, in model: WorkbenchViewModel) {
        guard let target, var state = picker else { return }
        if state.previews[target.id] != nil || state.pendingPreviewIDs.contains(target.id) { return }
        state.pendingPreviewIDs.insert(target.id)
        picker = state
        let pickerID = state.id
        let targetID = target.id
        previewTask?.cancel()
        previewTask = Task { [weak self, weak model] in
            guard let model else { return }
            let lines = await Self.previewLines(for: target, lineCount: 2, in: model)
            guard let self, !Task.isCancelled, var current = self.picker, current.id == pickerID else {
                return
            }
            current.pendingPreviewIDs.remove(targetID)
            current.previews[targetID] = lines
            self.picker = current
        }
    }

    private static func previewLines(
        for target: NavigationTarget,
        lineCount: Int,
        in model: WorkbenchViewModel
    ) async -> [String] {
        let count = max(1, lineCount)
        if let path = target.path, !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            if let open = model.openDocuments.first(where: {
                $0.fileURL.map { DiagnosticTargetIdentity.pathsMatch($0.path, expanded) } ?? false
            }) ?? model.documents.values.first(where: {
                $0.fileURL.map { DiagnosticTargetIdentity.pathsMatch($0.path, expanded) } ?? false
            }), let text = open.editableText {
                return sourceLines(in: text, startingAt: target.line, count: count)
            }
            if FileManager.default.fileExists(atPath: expanded) {
                let lines = await Task.detached(priority: .utility) { () -> [String]? in
                    guard let file = try? DocumentFile.read(URL(fileURLWithPath: expanded)) else { return nil }
                    return sourceLines(in: file.text, startingAt: target.line, count: count)
                }.value
                if let lines, !lines.isEmpty { return lines }
            }
        }
        let fallback = target.detail ?? target.symbol
        return fallback.isEmpty ? [] : [fallback]
    }

    nonisolated static func sourceLines(in text: String, startingAt line: Int, count: Int) -> [String] {
        let ns = text as NSString
        let starts = LspTextIndex.lineStarts(in: text)
        guard !starts.isEmpty, line >= 0, line < starts.count else { return [] }
        var lines: [String] = []
        lines.reserveCapacity(count)
        let upper = min(starts.count, line + max(1, count))
        for index in line..<upper {
            let start = starts[index]
            let next = index + 1 < starts.count ? starts[index + 1] : ns.length
            let end = DocumentEditorText.lineContentEnd(lineStart: start, nextLineStart: next, in: ns)
            let raw = start < end ? ns.substring(with: NSRange(location: start, length: end - start)) : ""
            var trimmed = Substring(raw)
            while let last = trimmed.last, last == " " || last == "\t" {
                trimmed = trimmed.dropLast()
            }
            lines.append(String(trimmed))
        }
        return lines
    }

    private static func errorMessage(_ error: Error) -> String {
        switch error {
        case let LspError.InvalidDocument(message),
             let LspError.RequestFailed(message),
             let LspError.Unavailable(message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Navigation is unavailable." : trimmed
        default:
            let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            return description.isEmpty ? "Navigation is unavailable." : description
        }
    }
}

// MARK: - WorkbenchViewModel hooks

extension WorkbenchViewModel {
    public var navigationPicker: NavigationPickerState? { navigation.picker }
    public var navigationPeek: PeekPresentation? { navigation.peek }
    public var navigationFeedback: NavigationFeedback? { navigation.feedback }
    public var navigationHistory: NavigationHistory { navigation.history }
    public var canGoBack: Bool { navigation.history.canGoBack }
    public var canGoForward: Bool { navigation.history.canGoForward }
    public var navigationForwardDestinationLabel: String? {
        navigation.history.forwardDestination?.forwardLabel
    }
    public var navigationBackwardDestinationLabel: String? {
        navigation.history.backwardDestination.map { "Back to \($0.fileName) · \($0.targetLine)" }
    }

    public func requestSymbolNavigation(_ kind: NavigationKind) {
        completionController.dismiss()
        quickInfoController.dismiss()
        languageWorkspace?.sourceActions.dismiss()
        navigation.request(kind, in: self)
    }

    public func performSymbolNavigation(_ kind: NavigationKind, at position: LspPosition, documentId: String) {
        completionController.dismiss()
        quickInfoController.dismiss()
        languageWorkspace?.sourceActions.dismiss()
        navigation.perform(kind, at: position, documentId: documentId, in: self)
    }

    public func peekDefinition() {
        completionController.dismiss()
        quickInfoController.dismiss()
        languageWorkspace?.sourceActions.dismiss()
        navigation.requestPeek(in: self)
    }

    /// Starts a references search for the symbol at the active editor caret,
    /// dismissing editor assistance first (#76).
    public func findReferencesFromEditor(includeDeclaration: Bool = false) {
        completionController.dismiss()
        quickInfoController.dismiss()
        languageWorkspace?.sourceActions.dismiss()
        navigation.cancelPicker(in: self)
        navigation.dismissPeek(in: self)
        referencesController.findReferences(in: self, includeDeclaration: includeDeclaration)
    }

    public func dismissNavigationPeek() {
        navigation.dismissPeek(in: self)
    }

    public func openPeekInEditor() async {
        await navigation.openPeekInEditor(in: self)
    }

    public func moveNavigationPickerSelection(_ delta: Int) {
        navigation.movePickerSelection(delta, in: self)
    }

    public func selectNavigationPickerRow(_ index: Int) {
        navigation.selectPickerRow(index, in: self)
    }

    public func openNavigationPickerSelection() {
        navigation.openPickerSelection(in: self)
    }

    public func cancelNavigationPicker() {
        navigation.cancelPicker(in: self)
    }

    public func dismissNavigationFeedback() {
        navigation.dismissFeedback()
    }

    public func showNavigationNotice(_ message: String) {
        navigation.showFeedback(message)
    }

    public func goBack() async {
        isNavigationForwardTooltipVisible = false
        await navigation.goBack(in: self)
    }

    public func goForward() async {
        isNavigationForwardTooltipVisible = false
        await navigation.goForward(in: self)
    }

    @discardableResult
    public func openLocation(
        _ target: NavigationTarget,
        recordingHistory: Bool = true
    ) async -> Bool {
        await navigation.openLocation(target, recordingHistory: recordingHistory, in: self)
    }

    /// Navigates to the symbol anchored by the Quick Info popover.
    public func goToDefinitionFromQuickInfo() {
        guard let range = quickInfoController.symbolRange else {
            requestSymbolNavigation(.definition)
            return
        }
        guard let id = activeDocumentId, let document = documents[id] else { return }
        let text = DocumentEditorText.resolvedText(for: document).text
        let position = LspTextIndex.position(forUTF16Offset: range.location, in: text)
        quickInfoController.dismiss()
        performSymbolNavigation(.definition, at: position, documentId: id)
    }

    /// Navigates to the symbol at a specific UTF-16 offset (⌘-click).
    public func goToDefinition(atUTF16Offset offset: Int) {
        guard let id = activeDocumentId, let document = documents[id] else { return }
        let text = DocumentEditorText.resolvedText(for: document).text
        let length = (text as NSString).length
        let clamped = min(max(0, offset), length)
        let position = LspTextIndex.position(forUTF16Offset: clamped, in: text)
        completionController.dismiss()
        quickInfoController.dismiss()
        performSymbolNavigation(.definition, at: position, documentId: id)
    }
}
