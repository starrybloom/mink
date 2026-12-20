/// Live workspaces without a provider must never return demo suggestions.
struct LocalLanguageService: LspService {
    func completion(at line: Int, character: Int, in document: LspDocument, reason: CompletionReason) async throws -> CompletionPage { CompletionPage([]) }
    func hover(at line: Int, character: Int, in document: LspDocument) async throws -> QuickInfo? { nil }
}
