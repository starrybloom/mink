import Foundation

/// Deterministic language-service fixture matching the Pencil `Order.cs`
/// editor-assistance frames (`P5vqJa`, `p1Oto`, `U9rYu`). Used by tests,
/// previews and as the placeholder until the Roslyn adapter lands.
public struct MockLspService: LspService {
    public static let orderMembers: [CompletionItem] = [
        CompletionItem(
            label: "Total",
            kind: .method,
            detail: "decimal",
            documentation: "Calculates the order total after a discount."
        ),
        CompletionItem(
            label: "Subtotal",
            kind: .property,
            detail: "decimal",
            documentation: "The order amount before discounts and tax."
        ),
        CompletionItem(label: "Id", kind: .property, detail: "Guid"),
        CompletionItem(label: "Equals", kind: .method, detail: "bool"),
        CompletionItem(label: "GetHashCode", kind: .method, detail: "int"),
        CompletionItem(label: "GetType", kind: .method, detail: "Type"),
        CompletionItem(label: "ToString", kind: .method, detail: "string"),
    ]

    public static let methodQuickInfo = QuickInfo(
        signature: "decimal Order.Total(decimal discount)",
        documentation: "Calculates the order total after a discount.",
        parameters: [
            QuickInfo.Parameter(
                name: "discount",
                documentation: "Amount to subtract from the subtotal."
            ),
        ],
        returns: "The discounted amount before tax.",
        exceptions: [
            QuickInfo.ExceptionInfo(
                type: "ArgumentOutOfRangeException",
                condition: "The discount is negative or exceeds the subtotal."
            ),
        ],
        sourceLocation: QuickInfo.SourceLocation(
            namespace: "Harbor.Api.Models",
            fileName: "Order.cs",
            line: 19
        ),
        kind: .method
    )

    public static let propertyQuickInfo = QuickInfo(
        signature: "decimal Order.Subtotal { get; init; }",
        documentation: "The order amount before discounts and tax.",
        sourceLocation: QuickInfo.SourceLocation(
            namespace: "Harbor.Api.Models",
            fileName: "Order.cs",
            line: 11
        ),
        kind: .property
    )

    public init() {}

    public func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        let offset = LspTextIndex.utf16Offset(
            for: LspPosition(line: line, character: character),
            in: document.text
        )
        guard let trigger = CompletionTriggerParser.trigger(
            in: document.text,
            caretUTF16Location: offset
        ) else {
            return CompletionPage([])
        }
        if trigger.receiver.lowercased() == "order" {
            return CompletionPage(Self.orderMembers)
        }
        return CompletionPage([])
    }

    public func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo? {
        let offset = LspTextIndex.utf16Offset(
            for: LspPosition(line: line, character: character),
            in: document.text
        )
        guard let anchor = SymbolAnchorResolver.anchor(
            forCaretUTF16Offset: offset,
            in: document.text
        ) else {
            return nil
        }
        switch anchor.symbol {
        case "Total":
            return Self.methodQuickInfo
        case "Subtotal":
            return Self.propertyQuickInfo
        default:
            return nil
        }
    }

    // MARK: - Symbol navigation fixtures (#72, #74, #75, #77)

    public static let orderClassTarget = NavigationTarget(
        uri: "file:///workspace/Harbor.Core/Models/Order.cs",
        path: "/workspace/Harbor.Core/Models/Order.cs",
        fileName: "Order.cs",
        project: "Harbor.Core",
        folder: "Models",
        line: 11,
        character: 6,
        symbol: "partial class Order",
        detail: "Order.cs",
        range: LspRange(line: 11, startCharacter: 6, endCharacter: 11)
    )

    public static let findAsyncDeclarationTarget = NavigationTarget(
        uri: "file:///workspace/Harbor.Core/Repositories/IOrderRepository.cs",
        path: "/workspace/Harbor.Core/Repositories/IOrderRepository.cs",
        fileName: "IOrderRepository.cs",
        project: "Harbor.Core",
        folder: "Repositories",
        line: 11,
        character: 4,
        symbol: "FindAsync",
        detail: "Task<Order?> IOrderRepository.FindAsync(Guid id)",
        range: LspRange(line: 11, startCharacter: 4, endCharacter: 13)
    )

    public static let implementationTargets: [NavigationTarget] = [
        NavigationTarget(
            uri: "file:///workspace/Harbor.Data/SqlOrderRepository.cs",
            path: "/workspace/Harbor.Data/SqlOrderRepository.cs",
            fileName: "SqlOrderRepository.cs",
            project: "Harbor.Data",
            line: 41,
            character: 4,
            symbol: "SqlOrderRepository",
            detail: "Task<Order?> FindAsync(Guid id)",
            range: LspRange(line: 41, startCharacter: 4, endCharacter: 20)
        ),
        NavigationTarget(
            uri: "file:///workspace/Harbor.Api/CachedOrderRepository.cs",
            path: "/workspace/Harbor.Api/CachedOrderRepository.cs",
            fileName: "CachedOrderRepository.cs",
            project: "Harbor.Api",
            line: 27,
            character: 4,
            symbol: "CachedOrderRepository",
            detail: "Task<Order?> FindAsync(Guid id)",
            range: LspRange(line: 27, startCharacter: 4, endCharacter: 22)
        ),
        NavigationTarget(
            uri: "file:///workspace/Harbor.Tests/InMemoryOrderRepository.cs",
            path: "/workspace/Harbor.Tests/InMemoryOrderRepository.cs",
            fileName: "InMemoryOrderRepository.cs",
            project: "Harbor.Tests",
            line: 16,
            character: 4,
            symbol: "InMemoryOrderRepository",
            detail: "Task<Order?> FindAsync(Guid id)",
            range: LspRange(line: 16, startCharacter: 4, endCharacter: 24)
        ),
    ]

    private func symbol(at line: Int, character: Int, in document: LspDocument) -> String? {
        let offset = LspTextIndex.utf16Offset(
            for: LspPosition(line: line, character: character),
            in: document.text
        )
        return SymbolAnchorResolver.anchor(forCaretUTF16Offset: offset, in: document.text)?.symbol
            ?? SymbolAnchorResolver.anchor(containingUTF16Offset: offset, in: document.text)?.symbol
    }

    public func definition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard let symbol = symbol(at: line, character: character, in: document) else {
            return SymbolNavigationResult(targets: [], originSymbol: "")
        }
        switch symbol {
        case "FindAsync":
            return SymbolNavigationResult(targets: [Self.findAsyncDeclarationTarget], originSymbol: symbol)
        case "Order":
            return SymbolNavigationResult(targets: [Self.orderClassTarget], originSymbol: symbol)
        default:
            return SymbolNavigationResult(targets: [], originSymbol: symbol)
        }
    }

    public func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard let symbol = symbol(at: line, character: character, in: document) else {
            return SymbolNavigationResult(targets: [], originSymbol: "")
        }
        if symbol == "FindAsync" {
            return SymbolNavigationResult(targets: Self.implementationTargets, originSymbol: symbol)
        }
        return SymbolNavigationResult(targets: [], originSymbol: symbol)
    }

    public func typeDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard let symbol = symbol(at: line, character: character, in: document) else {
            return SymbolNavigationResult(targets: [], originSymbol: "")
        }
        switch symbol {
        case "order", "Order":
            return SymbolNavigationResult(targets: [Self.orderClassTarget], originSymbol: symbol)
        default:
            return SymbolNavigationResult(targets: [], originSymbol: symbol)
        }
    }

    public func peekDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument,
        contextLines: Int
    ) async throws -> SymbolPeekResult {
        let result = try await definition(at: line, character: character, in: document)
        guard let target = result.targets.first else {
            return SymbolPeekResult(navigation: result, previews: [])
        }
        let preview: PeekDefinitionPreview
        if target == Self.findAsyncDeclarationTarget {
            preview = PeekDefinitionPreview(
                target: target,
                startLine: 9,
                lines: [
                    "public interface IOrderRepository",
                    "{",
                    "    Task<Order?> FindAsync(Guid id);",
                    "}",
                ],
                focusRange: LspRange(line: 11, startCharacter: 4, endCharacter: 13)
            )
        } else {
            preview = PeekDefinitionPreview(
                target: target,
                startLine: max(0, target.line - 2),
                lines: [
                    "namespace Harbor.Core.Models;",
                    "{",
                    "    public partial class Order",
                    "    {",
                ],
                focusRange: target.range
            )
        }
        return SymbolPeekResult(navigation: result, previews: [preview])
    }
}
