import AppKit
import MinkLsp
import Observation

public enum SourceCommand { case quickActions, rename, format, formatSelection }

extension WorkbenchViewModel {
    public var canUseSourceCommands: Bool {
        guard let document = activeDocument, document.editableText != nil,
              effectiveLanguage(for: document) == .csharp,
              let path = document.fileURL?.path, let workspace = languageWorkspace else { return false }
        return workspace.session != nil && workspace.version(for: path) != nil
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
        case loading(String), menu, rename(String), review(String, [ReviewChange]), message(String)
    }

    private(set) var panel: Panel?
    private(set) var items: [QuickAction] = []
    @ObservationIgnored private var request: Task<Void, Never>?
    private var context: Context?

    struct Context: Equatable {
        let id: String
        let path: String
        let version: Int
        let selection: NSRange
        let selectionStart: LspPosition
        let position: LspPosition
        let session: CSharpSession

        static func == (lhs: Context, rhs: Context) -> Bool {
            lhs.id == rhs.id && lhs.path == rhs.path && lhs.version == rhs.version
                && lhs.selection == rhs.selection && lhs.session === rhs.session
        }

        @MainActor init?(_ model: WorkbenchViewModel) {
            guard model.canUseSourceCommands, let document = model.activeDocument,
                  let path = document.fileURL?.path, let workspace = model.languageWorkspace,
                  let session = workspace.session, let version = workspace.version(for: path) else { return nil }
            let editor = model.editorSession(for: document.id).textView
            let selection = editor.selectedRange()
            let starts = (editor.enclosingScrollView?.verticalRulerView as? LineNumberRulerView)?.lineStarts
                ?? LspTextIndex.lineStarts(in: editor.string)
            func location(_ offset: Int) -> LspPosition {
                let line = DocumentEditorText.lineIndex(forUTF16Location: offset, lineStarts: starts)
                return LspPosition(line: line, character: offset - starts[line])
            }
            position = location(NSMaxRange(selection))
            selectionStart = selection.length == 0 ? position : location(selection.location)
            self.id = document.id
            self.path = path
            self.version = version
            self.selection = selection
            self.session = session
        }
    }

    static func filtered(_ items: [QuickAction], query: String) -> [QuickAction] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(term) }
    }

    static func diagnostics(_ issues: [WorkbenchDiagnostic], path: String, at caret: LspPosition) -> [LanguageDiagnostic] {
        let point = (caret.line + 1, caret.character + 1)
        return issues.compactMap { issue in
            guard issue.source == "Roslyn", issue.path == path,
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
            guard !automatic || !diagnostics.isEmpty else { return }
            run(in: model, title: automatic ? nil : "Finding quick actions…") { source in
                try source.session.quickActions(path: source.path, line: line, character: character, diagnostics: diagnostics)
            } finish: { actions in
                self.items = actions
                if !automatic { self.panel = actions.isEmpty ? .message("No actions available here.") : .menu }
            }
        case .rename:
            run(in: model, title: "Finding symbol…") { source in
                try source.session.renamePlaceholder(path: source.path, line: line, character: character)
            } finish: { self.panel = .rename($0) }
        case .formatSelection:
            guard current.selection.length > 0 else {
                panel = .message("Select C# code to format.")
                return
            }
            preview(in: model, title: "Format Selection") { source in
                let start = source.selectionStart
                return try source.session.reviewFormatSelection(path: source.path, range: .init(
                    start: .init(line: UInt32(start.line), character: UInt32(start.character)),
                    end: .init(line: line, character: character)
                ))
            }
        case .format:
            preview(in: model, title: "Format Document") { source in
                try source.session.reviewFormat(path: source.path)
            }
        }
    }

    func choose(_ action: QuickAction, in model: WorkbenchViewModel) {
        preview(in: model, title: action.title) { source in
            try source.session.reviewAction(path: source.path, payload: action.payload)
        }
    }

    func rename(to name: String, in model: WorkbenchViewModel) {
        preview(in: model, title: "Rename to \(name)") { source in
            try source.session.reviewRename(path: source.path, line: UInt32(source.position.line),
                                            character: UInt32(source.position.character), newName: name)
        }
    }

    private func preview(in model: WorkbenchViewModel, title: String,
                         operation: @escaping @Sendable (Context) throws -> [ReviewChange]) {
        run(in: model, title: "Preparing changes…", operation: operation) { changes in
            self.panel = changes.isEmpty ? .message("No changes needed.") : .review(title, changes)
        }
    }

    func apply(in model: WorkbenchViewModel) {
        guard case let .review(_, changes) = panel else { return }
        run(in: model, title: "Checking documents…") { source in
            try source.session.validateReview(changes: changes)
            var files: [URL: DocumentFile] = [:]
            for change in changes where change.version == 0 {
                guard let url = WorkbenchViewModel.reviewCanonicalURL(forURI: change.uri) else {
                    throw EditorReviewError.invalidURI(uri: change.uri)
                }
                files[url] = try DocumentFile.read(url)
            }
            return files
        } finish: { files in
            try model.applyReview(changes, diskFiles: files)
            self.dismiss()
        }
    }

    private func run<T: Sendable>(in model: WorkbenchViewModel, title: String?,
                                  operation: @escaping @Sendable (Context) throws -> T,
                                  finish: @escaping (T) throws -> Void) {
        guard let context, context == Context(model) else { stale(); return }
        request?.cancel()
        if let title { panel = .loading(title) }
        request = Task {
            defer { if !Task.isCancelled { self.request = nil } }
            do {
                try Task.checkCancellation()
                let result = try await Task.detached(priority: title == nil ? .utility : .userInitiated) {
                    try operation(context)
                }.value
                guard !Task.isCancelled else { return }
                guard context == Context(model) else { stale(); return }
                try finish(result)
            } catch {
                guard !Task.isCancelled, title != nil else { return }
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
        if show { panel = .message("The document changed. No edits were applied.") }
    }
}
