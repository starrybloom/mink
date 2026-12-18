import Foundation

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

    func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo?
}
