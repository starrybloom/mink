import Foundation
import MinkLsp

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
        in document: LspDocument
    ) async throws -> [CompletionItem]

    func resolve(_ item: CompletionItem, in document: LspDocument) async throws -> CompletionItem
    func signatureHelp(at line: Int, character: Int, in document: LspDocument) async throws -> SignatureHelp?

    func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo?
}

public extension LspService {
    func resolve(_ item: CompletionItem, in document: LspDocument) async throws -> CompletionItem { item }
    func signatureHelp(at line: Int, character: Int, in document: LspDocument) async throws -> SignatureHelp? { nil }
}
