import Foundation
import MinkLsp

public typealias CompletionReason = MinkLsp.CompletionReason

public struct CompletionPage: Sendable {
    let items: [CompletionItem]
    let isIncomplete: Bool

    public init(_ items: [CompletionItem], isIncomplete: Bool = false) {
        self.items = items
        self.isIncomplete = isIncomplete
    }
}

/// The seam between the desktop UI and the language service backend.
///
/// Implementations are `Sendable` and execute off the main actor; the
/// controllers await them from `@MainActor` and apply results back on the
/// main actor. The UniFFI/Roslyn adapter lives outside this feature and maps
/// generated backend records onto these domain models.
public protocol LspService: Sendable {
    func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage

    func resolve(_ item: CompletionItem, in document: LspDocument) async throws -> CompletionItem
    func signatureHelp(at line: Int, character: Int, in document: LspDocument) async throws -> SignatureHelp?

    func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo?

    func definition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult

    func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult

    func typeDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult

    func peekDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument,
        contextLines: Int
    ) async throws -> SymbolPeekResult
}

public extension LspService {
    func resolve(_ item: CompletionItem, in document: LspDocument) async throws -> CompletionItem { item }
    func signatureHelp(at line: Int, character: Int, in document: LspDocument) async throws -> SignatureHelp? { nil }
    func definition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult { .unsupported() }
    func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult { .unsupported() }
    func typeDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult { .unsupported() }
    func peekDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument,
        contextLines: Int
    ) async throws -> SymbolPeekResult { .unsupported() }
}
