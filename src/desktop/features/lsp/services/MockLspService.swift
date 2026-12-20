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
}
