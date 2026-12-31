import AppKit
import MinkLsp
import Observation

public enum SourceCommand { case quickActions, rename, format, formatSelection }

extension WorkbenchViewModel {
    public var canUseSourceCommands: Bool {
        guard let document = activeDocument, document.editableText != nil,
              let path = document.fileURL?.path, let workspace = languageWorkspace else { return false }
        let language = effectiveLanguage(for: document)
        guard supportsLanguageIntelligence(for: language) else { return false }
        return workspace.managedSession(for: document) != nil
            && workspace.version(for: path, language: language) != nil
    }

    public func performSourceCommand(_ command: SourceCommand) {
        guard canUseSourceCommands else { return }
        completionController.dismiss()
        quickInfoController.dismiss()
        languageWorkspace?.sourceActions.start(command, in: self)
    }
}

@Observable @MainActor
final class SourceActions {
    enum Panel {
        case applying, loading(String), menu, rename(String, scope: String), message(String)

        var isVisible: Bool {
            if case .applying = self { return false }
            return true
        }
    }

    enum BuiltInPayload {
        static let rename = "mink:rename"
        static let findReferences = "mink:references"
        static let goToDefinition = "mink:definition"
    }

    enum MenuEntry: Equatable {
        case back(title: String)
        case submenu(title: String, nextPath: [String], count: Int)
        case action(QuickAction, displayTitle: String)
    }

    private(set) var panel: Panel?
    var showsPanel: Bool { panel?.isVisible == true }
    private(set) var diagnostic: LanguageDiagnostic?
    private(set) var sample: (action: QuickAction, changes: [ReviewChange], before: String?, after: String?)?
    private(set) var items: [QuickAction] = []
    @ObservationIgnored private var request: Task<Void, Never>?
    private var context: Context?

    var activeSymbolRange: NSRange? { context?.symbolRange }

    struct Context: Equatable {
        let id: String
        let path: String
        let fileName: String
        let projectName: String?
        let version: Int
        let selection: NSRange
        let symbolRange: NSRange
        let selectionStart: LspPosition
        let position: LspPosition
        let session: any ManagedLanguageSession

        static func == (lhs: Context, rhs: Context) -> Bool {
            lhs.id == rhs.id && lhs.path == rhs.path && lhs.version == rhs.version
                && lhs.selection == rhs.selection
                && ObjectIdentifier(lhs.session as AnyObject) == ObjectIdentifier(rhs.session as AnyObject)
        }

        var renameScopeLabel: String {
            if let projectName, !projectName.isEmpty {
                return "\(projectName) · \(fileName)"
            }
            return fileName
        }

        @MainActor init?(_ model: WorkbenchViewModel) {
            guard model.canUseSourceCommands, let document = model.activeDocument,
                  let path = document.fileURL?.path, let workspace = model.languageWorkspace else { return nil }
            let language = model.effectiveLanguage(for: document)
            guard let session = workspace.managedSession(for: document),
                  let version = workspace.version(for: path, language: language) else { return nil }
            let editor = model.editorSession(for: document.id).textView
            let selection = editor.selectedRange()
            let text = editor.string
            let starts = (editor.enclosingScrollView?.verticalRulerView as? LineNumberRulerView)?.lineStarts
                ?? LspTextIndex.lineStarts(in: text)
            func location(_ offset: Int) -> LspPosition {
                let line = DocumentEditorText.lineIndex(forUTF16Location: offset, lineStarts: starts)
                return LspPosition(line: line, character: offset - starts[line])
            }
            position = location(NSMaxRange(selection))
            selectionStart = selection.length == 0 ? position : location(selection.location)
            if selection.length > 0 {
                symbolRange = selection
            } else if let anchor = SymbolAnchorResolver.anchor(
                forCaretUTF16Offset: selection.location,
                in: text,
                languageId: language.lspLanguageIdentifier
            ) {
                symbolRange = NSRange(location: anchor.range.location, length: anchor.range.length)
            } else {
                symbolRange = selection
            }
            self.id = document.id
            self.path = path
            self.fileName = document.fileName
            let project = model.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
            self.projectName = project.isEmpty ? nil : project
            self.version = version
            self.selection = selection
            self.session = session
        }
    }

    static func isBuiltIn(_ action: QuickAction) -> Bool {
        action.payload.hasPrefix("mink:")
    }

    static func builtInSymbolActions() -> [QuickAction] {
        [
            QuickAction(title: "Rename Symbol…", description: "symbol", payload: BuiltInPayload.rename),
            QuickAction(title: "Find All References", description: "symbol", payload: BuiltInPayload.findReferences),
            QuickAction(title: "Go to Definition", description: "navigation", payload: BuiltInPayload.goToDefinition),
        ]
    }

    static func filtered(_ items: [QuickAction], query: String) -> [QuickAction] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(term) }
    }

    /// Groups Roslyn's ` → ` nested actions into navigable submenus while
    /// browsing (`query` empty), and flattens with concise labels when filtering.
    static func menuEntries(
        from items: [QuickAction],
        path: [String],
        query: String
    ) -> [MenuEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            return filtered(items, query: term).map { item in
                let segments = item.title.components(separatedBy: " → ")
                let display: String
                if segments.count > 2,
                   segments[0].localizedCaseInsensitiveContains("suppress or configure") {
                    display = segments.dropFirst().joined(separator: " → ")
                } else {
                    display = item.title
                }
                return .action(item, displayTitle: display)
            }
        }

        var entries: [MenuEntry] = []
        if let currentTitle = path.last {
            entries.append(.back(title: currentTitle))
        }
        var submenuIndexByTitle: [String: Int] = [:]
        for item in items {
            let segments = item.title.components(separatedBy: " → ")
            guard segments.count >= path.count else { continue }
            var matchesPath = true
            for idx in 0..<path.count where segments[idx] != path[idx] {
                matchesPath = false
                break
            }
            guard matchesPath else { continue }
            let remaining = Array(segments.dropFirst(path.count))
            guard let head = remaining.first else { continue }
            if remaining.count == 1 {
                entries.append(.action(item, displayTitle: head))
            } else if let existingIndex = submenuIndexByTitle[head],
                      case let .submenu(title, nextPath, count) = entries[existingIndex] {
                entries[existingIndex] = .submenu(title: title, nextPath: nextPath, count: count + 1)
            } else {
                submenuIndexByTitle[head] = entries.count
                entries.append(.submenu(title: head, nextPath: path + [head], count: 1))
            }
        }
        return entries
    }

    /// Line-based diff summary for the quick-fix preview card. Avoids showing
    /// shifted following lines as spurious `+` additions on pure deletions.
    nonisolated static func diffLines(before: String, after: String) -> (before: String?, after: String?) {
        let oldLines = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let newLines = after.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var prefix = 0
        while prefix < oldLines.count, prefix < newLines.count, oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var oldEnd = oldLines.count
        var newEnd = newLines.count
        while oldEnd > prefix, newEnd > prefix, oldLines[oldEnd - 1] == newLines[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }
        let removed = oldLines[prefix..<oldEnd]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let added = newLines[prefix..<newEnd]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return (removed, added)
    }

    private static let diagnosticSources: Set<String> = [
        "roslyn", "html", "css", "typescript", "javascript", "sql",
    ]

    static func diagnostics(_ issues: [WorkbenchDiagnostic], path: String, at caret: LspPosition) -> [LanguageDiagnostic] {
        let point = (caret.line + 1, caret.character + 1)
        return issues.compactMap { issue in
            guard diagnosticSources.contains(issue.source.lowercased()),
                  DiagnosticTargetIdentity.pathsMatch(issue.path, path),
                  (issue.line, issue.column) <= point, point <= (issue.endLine, issue.endColumn) else { return nil }
            return LanguageDiagnostic(code: issue.code, message: issue.message, severity: issue.severity.rawValue,
                                      startLine: UInt32(clamping: issue.line - 1), startColumn: UInt32(clamping: issue.column - 1),
                                      endLine: UInt32(clamping: issue.endLine - 1), endColumn: UInt32(clamping: issue.endColumn - 1))
        }
    }

    func dismiss() {
        request?.cancel()
        request = nil
        panel = nil
        diagnostic = nil
        sample = nil
        items = []
        context = nil
    }

    func discover(in model: WorkbenchViewModel) {
        guard panel == nil else { return }
        start(.quickActions, in: model, automatic: true)
    }

    func start(_ command: SourceCommand, in model: WorkbenchViewModel, automatic: Bool = false) {
        guard let current = Context(model) else { return }
        if command == .quickActions, !automatic, context == current, !items.isEmpty {
            panel = .menu
            return
        }
        dismiss()
        context = current
        let line = UInt32(current.position.line)
        let character = UInt32(current.position.character)
        switch command {
        case .quickActions:
            let diagnostics = Self.diagnostics(model.issues, path: current.path, at: current.position)
            diagnostic = diagnostics.first
            guard !automatic || !diagnostics.isEmpty else { return }
            let hasSymbol = current.symbolRange.length > 0
            run(in: model, progress: automatic ? nil : .loading("Finding quick actions…")) { source in
                try source.session.quickActions(path: source.path, line: line, character: character, diagnostics: diagnostics)
            } finish: { actions in
                if !automatic && hasSymbol && (diagnostics.isEmpty || actions.isEmpty) {
                    let combined = Self.builtInSymbolActions() + actions
                    self.items = combined
                    self.panel = .menu
                } else {
                    self.items = actions
                    if !automatic { self.panel = actions.isEmpty ? .message("No actions available here.") : .menu }
                }
            }
        case .rename:
            let scope = current.renameScopeLabel
            run(in: model, progress: .loading("Finding symbol…")) { source in
                try source.session.renamePlaceholder(path: source.path, line: line, character: character)
            } finish: { self.panel = .rename($0, scope: scope) }
        case .format, .formatSelection:
            let selection = current.selection
            guard command == .format || selection.length > 0 else {
                panel = .message("Select code to format.")
                return
            }
            let wholeFile = command == .format || (selection.location == 0 &&
                selection.length == model.editorSession(for: current.id).textView.textStorage?.length)
            applyDirect(in: model, emptyMessage: nil) { source in
                if wholeFile { return try source.session.reviewFormat(path: source.path) }
                let start = source.selectionStart
                return try source.session.reviewFormatSelection(path: source.path, range: .init(
                    start: .init(line: UInt32(start.line), character: UInt32(start.character)),
                    end: .init(line: line, character: character)
                ))
            }
        }
    }

    func inspect(_ action: QuickAction) async {
        sample = nil
        guard case .menu = panel, !Self.isBuiltIn(action), let context else { return }
        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        let result = await Task.detached(priority: .utility) {
            guard let changes = try? context.session.reviewAction(path: context.path, payload: action.payload),
                  let change = changes.first else { return nil as ([ReviewChange], String?, String?)? }
            let lines = Self.diffLines(before: change.before, after: change.after)
            return (changes, lines.before, lines.after)
        }.value
        guard !Task.isCancelled, case .menu = panel, self.context == context, let result else { return }
        sample = (action, result.0, result.1, result.2)
    }

    func choose(_ action: QuickAction, in model: WorkbenchViewModel) {
        switch action.payload {
        case BuiltInPayload.rename:
            dismiss()
            model.performSourceCommand(.rename)
            return
        case BuiltInPayload.findReferences:
            dismiss()
            model.findReferencesFromEditor()
            return
        case BuiltInPayload.goToDefinition:
            dismiss()
            model.requestSymbolNavigation(.definition)
            return
        default:
            break
        }
        if let sample, sample.action == action, context == Context(model) {
            let cached = sample.changes
            self.sample = nil
            applyDirect(in: model, emptyMessage: "No changes needed.") { _ in cached }
            return
        }
        applyDirect(in: model, emptyMessage: "No changes needed.") { source in
            try source.session.reviewAction(path: source.path, payload: action.payload)
        }
    }

    func rename(to name: String, in model: WorkbenchViewModel) {
        applyDirect(in: model, emptyMessage: "No changes needed.") { source in
            try source.session.reviewRename(path: source.path, line: UInt32(source.position.line),
                                            character: UInt32(source.position.character), newName: name)
        }
    }

    private func applyDirect(in model: WorkbenchViewModel, emptyMessage: String?,
                             operation: @escaping @Sendable (Context) throws -> [ReviewChange]) {
        run(in: model, progress: .applying) { source in
            let changes = try operation(source)
            guard !changes.isEmpty else { return (changes, [URL: DocumentFile]()) }
            try source.session.validateReview(changes: changes)
            var files: [URL: DocumentFile] = [:]
            for change in changes where change.version == 0 {
                guard let url = WorkbenchViewModel.reviewCanonicalURL(forURI: change.uri) else {
                    throw EditorReviewError.invalidURI(uri: change.uri)
                }
                files[url] = try DocumentFile.read(url)
            }
            return (changes, files)
        } finish: { changes, files in
            if changes.isEmpty {
                if let emptyMessage {
                    self.panel = .message(emptyMessage)
                } else {
                    self.dismiss()
                }
                return
            }
            try model.applyReview(changes, diskFiles: files)
            self.dismiss()
        }
    }

    private func run<T: Sendable>(in model: WorkbenchViewModel, progress: Panel?,
                                  operation: @escaping @Sendable (Context) throws -> T,
                                  finish: @escaping (T) throws -> Void) {
        guard let context, context == Context(model) else { stale(); return }
        request?.cancel()
        panel = progress
        request = Task {
            defer { if !Task.isCancelled { self.request = nil } }
            do {
                try Task.checkCancellation()
                let result = try await Task.detached(priority: progress == nil ? .utility : .userInitiated) {
                    try operation(context)
                }.value
                guard !Task.isCancelled else { return }
                guard context == Context(model) else { stale(); return }
                try finish(result)
            } catch {
                guard !Task.isCancelled, progress != nil else { return }
                switch error {
                case let LspError.InvalidDocument(message), let LspError.RequestFailed(message),
                     let LspError.Unavailable(message):
                    panel = .message(message)
                default: panel = .message(error.localizedDescription)
                }
            }
        }
    }

    func contextChanged(in model: WorkbenchViewModel) {
        guard let context else { return }
        if case .menu = panel { dismiss() }
        else if context != Context(model) { stale() }
    }

    private func stale() {
        let show = panel != nil
        dismiss()
        if show { panel = .message("The document or selection changed. No edits were applied.") }
    }

    /// Test and visual-verification seam: loads a deterministic panel state
    /// without launching Roslyn.
    func setPreviewState(
        panel: Panel?,
        items: [QuickAction] = [],
        diagnostic: LanguageDiagnostic? = nil,
        sample: (action: QuickAction, before: String?, after: String?)? = nil
    ) {
        self.panel = panel
        self.items = items
        self.diagnostic = diagnostic
        self.sample = sample.map { ($0.action, [], $0.before, $0.after) }
    }
}
