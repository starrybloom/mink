import Foundation
@testable import MinkFeatures
import MinkLsp
import Testing

@Suite("Roslyn LSP service adapter mapping")
struct RoslynLspServiceTests {

    // MARK: - Completion kind mapping

    @Test("LSP completion kinds map to the coarse UI taxonomy")
    func mapsCompletionKinds() {
        #expect(RoslynCompletionMapper.kind(for: 2) == .method)   // Method
        #expect(RoslynCompletionMapper.kind(for: 3) == .method)   // Function
        #expect(RoslynCompletionMapper.kind(for: 4) == .method)   // Constructor
        #expect(RoslynCompletionMapper.kind(for: 10) == .property)
        #expect(RoslynCompletionMapper.kind(for: 5) == .field)
        #expect(RoslynCompletionMapper.kind(for: 20) == .field)   // EnumMember
        #expect(RoslynCompletionMapper.kind(for: 23) == .event)
        #expect(RoslynCompletionMapper.kind(for: 7) == .type)     // Class
        #expect(RoslynCompletionMapper.kind(for: 14) == .keyword)
        #expect(RoslynCompletionMapper.kind(for: 6) == .variable)
        #expect(RoslynCompletionMapper.kind(for: 21) == .constant)
        #expect(RoslynCompletionMapper.kind(for: 9) == .namespace)
        #expect(RoslynCompletionMapper.kind(for: nil) == .other)
        #expect(RoslynCompletionMapper.kind(for: 99) == .other)
    }

    // MARK: - Range conversion

    @Test("A generated LspRange converts to the domain range")
    func convertsRange() {
        let generated = MinkLsp.LspRange(
            start: MinkLsp.Position(line: 3, character: 2),
            end: MinkLsp.Position(line: 3, character: 9)
        )
        let domain = RoslynCompletionMapper.domainRange(generated)
        #expect(domain.start == LspPosition(line: 3, character: 2))
        #expect(domain.end == LspPosition(line: 3, character: 9))
    }

    // MARK: - Item conversion

    @Test("A generated completion item maps to the domain item")
    func mapsCompletionItem() {
        let generated = MinkLsp.CompletionItem(
            label: "Total",
            kind: 2,
            detail: "decimal",
            documentation: "Calculates the order total.",
            insertText: "Total",
            replacementRange: MinkLsp.LspRange(
                start: MinkLsp.Position(line: 0, character: 11),
                end: MinkLsp.Position(line: 0, character: 11)
            ),
            additionalTextEdits: [
                MinkLsp.TextEdit(
                    range: MinkLsp.LspRange(
                        start: MinkLsp.Position(line: 0, character: 0),
                        end: MinkLsp.Position(line: 0, character: 0)
                    ),
                    newText: "using System;\n"
                ),
            ],
            sortText: nil,
            filterText: "Filter",
            preselect: true,
            resolveData: nil
        )

        let domain = RoslynCompletionMapper.domainItem(generated)

        #expect(domain.filterText == "Filter")
        #expect(domain.preselect)
        #expect(domain.label == "Total")
        #expect(domain.kind == .method)
        #expect(domain.detail == "decimal")
        #expect(domain.documentation == "Calculates the order total.")
        #expect(domain.insertText == "Total")
        #expect(domain.replacementRange?.start == LspPosition(line: 0, character: 11))
        #expect(domain.additionalTextEdits == [
            TextEdit(
                range: LspRange(line: 0, startCharacter: 0, endCharacter: 0),
                newText: "using System;\n"
            ),
        ])
    }

    // MARK: - URI conversion

    @Test("file URIs convert to filesystem paths")
    func fileURIToPath() {
        #expect(RoslynLspService.path(for: "file:///work/Order.cs") == "/work/Order.cs")
        #expect(RoslynLspService.path(for: "file:///Users/a%20b/Order.cs") == "/Users/a b/Order.cs")
    }

    @Test("untitled and non-file URIs yield nil")
    func nonFileURIsYieldNil() {
        #expect(RoslynLspService.path(for: "untitled:123") == nil)
        #expect(RoslynLspService.path(for: "https://example.com/Order.cs") == nil)
        #expect(RoslynLspService.path(for: "not a url") == nil)
    }
}
