import Foundation
import MinkLsp

/// Live `LspService` backed by the Roslyn language server through the
/// generated UniFFI `MinkLsp.CSharpSession`.
///
/// This is the adapter the UI seam defers to: it maps generated backend
/// records onto the feature's domain models and keeps the server's document
/// buffers in sync before each request. `open(workspaceRoot:)` returns `nil`
/// when the server cannot be started (for example when Roslyn is not
/// installed), so callers can keep a mock fallback.
public struct RoslynLspService: LspService {
    private let session: MinkLsp.CSharpSession

    private let workspaceManaged: Bool

    public init(session: MinkLsp.CSharpSession, workspaceManaged: Bool = false) {
        self.workspaceManaged = workspaceManaged
        self.session = session
    }

    /// Opens a Roslyn session rooted at `workspaceRoot`, using the Roslyn
    /// language server bundled inside the app when it is present.
    public static func open(workspaceRoot: String) -> RoslynLspService? {
        guard let session = try? MinkLsp.CSharpSession.open(
            workspaceRoot: workspaceRoot,
            roslynDir: bundledRoslynDirectory
        ) else {
            return nil
        }
        return RoslynLspService(session: session)
    }

    /// Directory where the Roslyn language server is bundled inside the app
    /// (`Mink.app/Contents/Resources/roslyn-language-server` first, then the
    /// SwiftPM module bundle for `swift run` / `swift test`). Returns `nil`
    /// when the tool has not been provisioned, in which case the resolver falls
    /// back to a user-local install (PATH / `~/.mink/tools`) for development.
    static var bundledRoslynDirectory: String? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("roslyn-language-server", isDirectory: true),
            Bundle.minkFeatures.resourceURL?.appendingPathComponent("roslyn-language-server", isDirectory: true),
        ]
        for case let directory? in candidates {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
                  entries.contains(where: { $0 != ".gitkeep" && $0 != ".DS_Store" }) else {
                continue
            }
            return directory.path
        }
        return nil
    }

    public static var isAvailable: Bool {
        MinkLsp.roslynAvailable(roslynDir: bundledRoslynDirectory)
    }

    public func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        guard document.languageId == "csharp", let path = Self.path(for: document.uri) else { return CompletionPage([]) }
        if !workspaceManaged { try sync(document, path: path) }
        var result = try await session.completion(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character), reason: reason
        )
        // The first type request starts Roslyn's unimported namespace index.
        if result.items.isEmpty {
            let caret = LspTextIndex.utf16Offset(for: LspPosition(line: line, character: character), in: document.text)
            if CompletionTriggerParser.trigger(in: document.text, caretUTF16Location: caret)?.receiver == "new" {
                for delay in [300, 900] where result.items.isEmpty {
                    try await Task.sleep(for: .milliseconds(delay))
                    result = try await session.completion(
                        path: path, line: UInt32(clamping: line), character: UInt32(clamping: character), reason: reason
                    )
                }
            }
        }
        return CompletionPage(result.items.map(RoslynCompletionMapper.domainItem), isIncomplete: result.isIncomplete)
    }

    public func resolve(_ item: CompletionItem, in document: LspDocument) async throws -> CompletionItem {
        guard let data = item.resolveData, let path = Self.path(for: document.uri) else { return item }
        let resolved = try await session.resolveCompletion(path: path, data: data)
        return RoslynCompletionMapper.domainItem(resolved)
    }

    public func signatureHelp(at line: Int, character: Int, in document: LspDocument) async throws -> SignatureHelp? {
        guard document.languageId == "csharp", let path = Self.path(for: document.uri) else { return nil }
        if !workspaceManaged { try sync(document, path: path) }
        return try await session.signatureHelp(
            path: path, line: UInt32(clamping: line), character: UInt32(clamping: character)
        )
    }

    public func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo? {
        guard document.languageId == "csharp", let path = Self.path(for: document.uri) else { return nil }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.hover(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character)
        )
        guard !result.contents.isEmpty else { return nil }
        return RoslynHoverParser.parse(
            contents: result.contents,
            documentURI: document.uri,
            rangeStartLine: result.range.map { Int($0.start.line) }
        )
    }

    public func closeDocument(path: String) throws {
        try session.closeDocument(path: path)
    }

    // MARK: - Symbol navigation (#72, #74, #75, #77)

    public func definition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard document.languageId == "csharp", let path = Self.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.findDefinition(
            path: path, line: UInt32(clamping: line), character: UInt32(clamping: character)
        )
        return RoslynNavigationMapper.domainResult(result, kind: .definition)
    }

    public func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard document.languageId == "csharp", let path = Self.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.findImplementations(
            path: path, line: UInt32(clamping: line), character: UInt32(clamping: character)
        )
        return RoslynNavigationMapper.domainResult(result, kind: .implementation)
    }

    public func typeDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard document.languageId == "csharp", let path = Self.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.findTypeDefinition(
            path: path, line: UInt32(clamping: line), character: UInt32(clamping: character)
        )
        return RoslynNavigationMapper.domainResult(result, kind: .typeDefinition)
    }

    public func peekDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument,
        contextLines: Int
    ) async throws -> SymbolPeekResult {
        guard document.languageId == "csharp", let path = Self.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.peekDefinition(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character),
            contextLines: UInt32(clamping: max(0, contextLines))
        )
        return RoslynNavigationMapper.domainPeek(result)
    }

    // MARK: - Sync

    /// Sends the latest document text and version before a request. The backend
    /// deduplicates unchanged buffers and ignores stale versions, so this is a
    /// cheap no-op once the buffer is current.
    private func sync(_ document: LspDocument, path: String) throws {
        try session.syncDocument(path: path, text: document.text, version: Int64(document.version))
    }

    /// Converts a `file://` URI to a filesystem path. `untitled:` and other
    /// non-file documents have no server-side buffer and yield `nil`.
    static func path(for uri: String) -> String? {
        guard let url = URL(string: uri), url.isFileURL else { return nil }
        return url.path
    }
}

/// Maps generated `MinkLsp` completion records onto the feature's domain
/// `CompletionItem`. Kept as a pure enum so the mapping is unit-testable
/// without a running server.
public enum RoslynCompletionMapper {

    public static func domainItem(_ item: MinkLsp.CompletionItem) -> CompletionItem {
        CompletionItem(
            label: item.label,
            kind: kind(for: item.kind),
            detail: item.detail,
            documentation: item.documentation,
            insertText: item.insertText,
            replacementRange: domainRange(item.replacementRange),
            additionalTextEdits: item.additionalTextEdits.map(domainTextEdit),
            filterText: item.filterText, preselect: item.preselect,
            resolveData: item.resolveData
        )
    }

    public static func domainTextEdit(_ edit: MinkLsp.TextEdit) -> TextEdit {
        TextEdit(range: domainRange(edit.range), newText: edit.newText)
    }

    public static func domainRange(_ range: MinkLsp.LspRange) -> LspRange {
        LspRange(
            start: LspPosition(line: Int(range.start.line), character: Int(range.start.character)),
            end: LspPosition(line: Int(range.end.line), character: Int(range.end.character))
        )
    }

    /// LSP `CompletionItemKind` to the UI's coarser symbol-kind taxonomy.
    public static func kind(for lspKind: UInt32?) -> CompletionItem.Kind {
        switch lspKind {
        case 2, 3, 4: return .method       // Method, Function, Constructor
        case 5, 20: return .field          // Field, EnumMember
        case 6, 12: return .variable       // Variable, Value
        case 7, 8, 13, 22, 25, 17: return .type // Class, Interface, Enum, Struct, TypeParameter, File
        case 9: return .namespace          // Module
        case 10: return .property
        case 14, 15: return .keyword       // Keyword, Snippet
        case 21: return .constant          // Constant
        case 23: return .event
        default: return .other
        }
    }
}
