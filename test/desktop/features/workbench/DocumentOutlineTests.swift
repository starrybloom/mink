import Foundation
@testable import MinkFeatures
import Testing

@Suite("Document outline (#54)")
struct DocumentOutlineTests {
    @Test("Order.cs outline includes positional properties and typed, private declarations")
    func orderOutline() throws {
        let outline = DocumentOutline.parse("""
        namespace Harbor.Api.Models;
        public sealed record Order(
            Guid Id,
            decimal Subtotal)
        {
            public decimal Total(decimal discount) => Subtotal - discount;
        }
        internal sealed class OrderPricing(Order order) {
            private decimal TaxRate => 0.08m;
            private decimal Tax(decimal amount) => amount * TaxRate;
        }
        """, language: .csharp)
        let rows = outline.visibleRows()
        #expect(rows.map(\.entry.name) == ["Harbor.Api.Models", "Order", "Id", "Subtotal", "Total", "OrderPricing", "TaxRate", "Tax"])
        #expect(rows.map(\.entry.line) == [1, 2, 3, 4, 6, 8, 9, 10])
        #expect(rows.filter { $0.entry.signature.isPrivate }.map(\.entry.name) == ["TaxRate", "Tax"])
        #expect(outline.entry(onLine: 3)?.signature.type == "Guid")
        #expect(outline.entry(onLine: 6)?.breadcrumbTitle == "Total(decimal)")
        #expect(outline.visibleRows(query: "tAx").map(\.entry.name) == ["Harbor.Api.Models", "OrderPricing", "TaxRate", "Tax"])
        #expect(outline.visibleRows(query: "tax", hiddenKinds: [.property]).map(\.entry.name) == ["Harbor.Api.Models", "OrderPricing", "Tax"])
        let order = try #require(outline.entry(onLine: 2))
        #expect(outline.visibleRows(collapsedIDs: [order.id]).map(\.entry.line) == [1, 2, 8, 9, 10])
    }

    @Test("Following a single-line record distinguishes its name and each parameter")
    func inlineRecordSelection() throws {
        let outline = DocumentOutline.parse("record Point(int X, int Y);", language: .csharp)
        for row in outline.visibleRows() {
            #expect(outline.path(at: row.entry.line, column: row.entry.column).last?.id == row.id)
        }
    }

    // MARK: - Helpers

    private func allEntries(
        in outline: DocumentOutline
    ) -> [(entry: DocumentOutlineEntry, depth: Int)] {
        var result: [(DocumentOutlineEntry, Int)] = []
        func visit(_ entries: [DocumentOutlineEntry], depth: Int) {
            for entry in entries {
                result.append((entry, depth))
                visit(entry.children, depth: depth + 1)
            }
        }
        visit(outline.entries, depth: 0)
        return result
    }

    private func entry(
        named name: String,
        in entries: [DocumentOutlineEntry],
        occurrence: Int = 0
    ) -> DocumentOutlineEntry? {
        let matches = entries.filter { $0.name == name }
        return matches.indices.contains(occurrence) ? matches[occurrence] : nil
    }

    // MARK: - C#

    @Test("C# outline preserves source order, nesting, kinds, lines, and columns")
    func csharpHierarchyAndPositions() throws {
        let source = """
        namespace Harbor.Api;

        public sealed class OrderService
        {
            private readonly AppDbContext _db;
            public event EventHandler<Order>? OrderCreated;
            public string Name { get; set; }

            public OrderService(AppDbContext db)
            {
                _db = db;
            }

            public async Task<Order> CreateAsync(
                CreateOrderRequest request,
                CancellationToken ct)
                => throw new NotImplementedException();

            public void Run() { }
            public void Run(int count) { }

            public class Nested
            {
                public void Run() { }
            }
        }
        """
        let outline = DocumentOutline.parse(source, language: .csharp)

        #expect(outline.entries.count == 1)
        let namespace = try #require(outline.entries.first)
        #expect(namespace.name == "Harbor.Api")
        #expect(namespace.kind == .namespace)
        #expect(namespace.line == 1)
        #expect(namespace.column == 11)
        #expect(namespace.parentID == nil)
        #expect(namespace.children.count == 1)

        let service = try #require(namespace.children.first)
        #expect(service.name == "OrderService")
        #expect(service.kind == .type)
        #expect(service.line == 3)
        #expect(service.column == 21)
        #expect(service.parentID == namespace.id)

        #expect(service.children.map(\.name) == [
            "_db",
            "OrderCreated",
            "Name",
            "OrderService",
            "CreateAsync",
            "Run",
            "Run",
            "Nested",
        ])
        #expect(service.children.map(\.kind) == [
            .field,
            .event,
            .property,
            .constructor,
            .method,
            .method,
            .method,
            .type,
        ])
        #expect(service.children.map(\.line) == [5, 6, 7, 9, 14, 19, 20, 22])
        #expect(service.children.map(\.column) == [35, 39, 19, 12, 30, 17, 17, 18])
        #expect(service.children.allSatisfy { $0.parentID == service.id })

        // Overloads share a name and parent but keep distinct identities.
        let overloads = service.children.filter { $0.name == "Run" }
        #expect(overloads.count == 2)
        #expect(overloads[0].id != overloads[1].id)
        #expect(overloads[0].line != overloads[1].line)

        let nested = try #require(entry(named: "Nested", in: service.children))
        #expect(nested.children.count == 1)
        let nestedRun = try #require(nested.children.first)
        #expect(nestedRun.name == "Run")
        #expect(nestedRun.kind == .method)
        #expect(nestedRun.line == 24)
        #expect(nestedRun.column == 21)
        #expect(nestedRun.parentID == nested.id)
        #expect(nestedRun.id != overloads[0].id)

        let ids = allEntries(in: outline).map(\.entry.id)
        #expect(Set(ids).count == ids.count)
        let lines = allEntries(in: outline).map(\.entry.line)
        #expect(lines == lines.sorted())
    }

    @Test("C# outline ignores comments, attributes, strings, and top-level statements")
    func csharpIgnoresNonDeclarations() throws {
        let source = """
        using System;
        // public class Fake { }
        /* class Hidden { public void M() {} } */
        namespace Demo;
        [Obsolete("class NotReal")]
        public class Real
        {
            private const string Text = "class Fake { }";
            private char brace = '{';
            public void Actual() { }
            public string Verbose = @"class AlsoFake "" }";
        }
        """
        let outline = DocumentOutline.parse(source, language: .csharp)
        let flat = allEntries(in: outline)
        #expect(flat.map(\.entry.name) == [
            "Demo",
            "Real",
            "Text",
            "brace",
            "Actual",
            "Verbose",
        ])
        #expect(flat.map(\.entry.kind) == [
            .namespace,
            .type,
            .field,
            .field,
            .method,
            .field,
        ])
        #expect(flat.first { $0.entry.name == "Real" }?.entry.line == 6)
        #expect(flat.first { $0.entry.name == "Actual" }?.entry.line == 10)
        #expect(!flat.contains { ["Fake", "Hidden", "NotReal", "AlsoFake"].contains($0.entry.name) })
    }

    @Test("Repeated member names are distinguished by parent and source position")
    func csharpRepeatedNamesUseParentAndPosition() throws {
        let source = """
        namespace App;
        public class First
        {
            public void Run() { }
            public void Run(int count) { }
        }
        public class Second
        {
            public void Run() { }
        }
        """
        let outline = DocumentOutline.parse(source, language: .csharp)
        let namespace = try #require(outline.entries.first)
        #expect(namespace.children.map(\.name) == ["First", "Second"])

        let first = try #require(entry(named: "First", in: namespace.children))
        let second = try #require(entry(named: "Second", in: namespace.children))
        let firstRuns = first.children.filter { $0.name == "Run" }
        let secondRun = try #require(entry(named: "Run", in: second.children))

        #expect(firstRuns.count == 2)
        #expect(firstRuns.allSatisfy { $0.parentID == first.id })
        #expect(secondRun.parentID == second.id)
        let ids = Set((firstRuns + [secondRun]).map(\.id))
        #expect(ids.count == 3)
        #expect(Set(firstRuns.map(\.line)).count == 2)
    }

    @Test("C# handles records, interfaces, generics, multiline signatures, events, and expression bodies")
    func csharpModernConstructs() throws {
        let source = """
        public record struct Point(int X, int Y);

        public interface IStore<T>
        {
            Task<T?> FindAsync(
                string id,
                CancellationToken ct = default);
            event EventHandler? Changed;
            string Name { get; }
        }

        public enum Color
        {
            Red,
            Blue
        }

        public class Repo<T> where T : class
        {
            public Dictionary<string, List<int>> Map { get; } = new();
            public T? Find<TResult>(string key)
            {
                return default;
            }
            public int Add(int a, int b) => a + b;
        }
        """
        let outline = DocumentOutline.parse(source, language: .csharp)
        let roots = outline.entries
        #expect(roots.map(\.name) == ["Point", "IStore", "Color", "Repo"])
        #expect(roots.map(\.kind) == [.type, .interface, .enumType, .type])

        let store = try #require(entry(named: "IStore", in: roots))
        #expect(store.children.map(\.name) == ["FindAsync", "Changed", "Name"])
        #expect(store.children.map(\.kind) == [.method, .event, .property])

        let color = try #require(entry(named: "Color", in: roots))
        #expect(color.kind == .enumType)
        #expect(color.children.isEmpty)

        let repo = try #require(entry(named: "Repo", in: roots))
        #expect(repo.children.map(\.name) == ["Map", "Find", "Add"])
        #expect(repo.children.map(\.kind) == [.property, .method, .method])
    }

    @Test("Braced namespaces nest classes and members")
    func csharpBracedNamespace() throws {
        let source = """
        namespace Outer.Inner
        {
            public class C
            {
                public int X { get; set; }
            }
        }
        """
        let outline = DocumentOutline.parse(source, language: .csharp)
        let namespace = try #require(outline.entries.first)
        #expect(namespace.name == "Outer.Inner")
        #expect(namespace.kind == .namespace)
        #expect(namespace.line == 1)
        let type = try #require(namespace.children.first)
        #expect(type.name == "C")
        #expect(type.line == 3)
        #expect(type.children.map(\.name) == ["X"])
        #expect(type.children.first?.kind == .property)
        #expect(type.children.first?.line == 5)
    }

    // MARK: - Swift

    @Test("Swift outline nests types, functions, initializers, and properties")
    func swiftOutline() throws {
        let source = """
        struct OrderService {
            let db: Database
            func createAsync(_ request: Request) async throws -> Order {
                if true {
                    return Order()
                }
            }
            init(db: Database) {
                self.db = db
            }
        }
        enum Status { case pending }
        """
        let outline = DocumentOutline.parse(source, language: .swift)
        #expect(outline.entries.map(\.name) == ["OrderService", "Status"])
        #expect(outline.entries.map(\.kind) == [.type, .enumType])
        #expect(outline.entries.first?.line == 1)
        #expect(outline.entries.first?.column == 8)

        let service = try #require(outline.entries.first)
        #expect(service.children.map(\.name) == ["db", "createAsync", "init"])
        #expect(service.children.map(\.kind) == [.property, .method, .constructor])
        #expect(service.children.map(\.line) == [2, 3, 8])
        #expect(service.children.map(\.column) == [9, 10, 5])
        #expect(service.children.allSatisfy { $0.parentID == service.id })
        #expect(outline.entries.last?.children.isEmpty == true)
    }

    // MARK: - Rust

    @Test("Rust outline nests modules, impls, and functions and disambiguates repeated names")
    func rustOutline() throws {
        let source = """
        mod orders {
            pub struct Order {
                id: u64,
            }
            impl Order {
                pub fn new(id: u64) -> Self {
                    Self { id }
                }
                pub async fn create(&self) -> bool {
                    true
                }
            }
            pub fn helper() {}
        }
        """
        let outline = DocumentOutline.parse(source, language: .rust)
        #expect(outline.entries.count == 1)
        let module = try #require(outline.entries.first)
        #expect(module.name == "orders")
        #expect(module.kind == .module)
        #expect(module.line == 1)
        #expect(module.column == 5)
        #expect(module.children.map(\.name) == ["Order", "Order", "helper"])
        #expect(module.children.map(\.kind) == [.type, .type, .method])

        let structEntry = try #require(entry(named: "Order", in: module.children, occurrence: 0))
        let implEntry = try #require(entry(named: "Order", in: module.children, occurrence: 1))
        #expect(structEntry.line == 2)
        #expect(structEntry.column == 16)
        #expect(structEntry.children.isEmpty)
        #expect(implEntry.line == 5)
        #expect(implEntry.id != structEntry.id)
        #expect(implEntry.children.map(\.name) == ["new", "create"])
        #expect(implEntry.children.map(\.kind) == [.method, .method])
        #expect(implEntry.children.first?.line == 6)
        #expect(implEntry.children.last?.line == 9)
        #expect(implEntry.children.allSatisfy { $0.parentID == implEntry.id })

        let helper = try #require(entry(named: "helper", in: module.children))
        #expect(helper.line == 13)
        #expect(helper.column == 12)
    }

    // MARK: - Markdown

    @Test("Markdown headings nest by level, ignore fenced code, and keep source positions")
    func markdownOutline() throws {
        let source = """
        # Title
        Intro

        ## Section A
        ### Detail
        ```swift
        # Not a heading
        ```
        ## Section B
        """
        let outline = DocumentOutline.parse(source, language: .markdown)
        #expect(outline.entries.count == 1)
        let title = try #require(outline.entries.first)
        #expect(title.name == "Title")
        #expect(title.kind == .heading)
        #expect(title.line == 1)
        #expect(title.column == 3)
        #expect(title.children.map(\.name) == ["Section A", "Section B"])
        #expect(title.children.map(\.line) == [4, 9])
        #expect(title.children.map(\.column) == [4, 4])

        let sectionA = try #require(title.children.first)
        #expect(sectionA.children.map(\.name) == ["Detail"])
        #expect(sectionA.children.first?.line == 5)
        #expect(sectionA.children.first?.column == 5)
        #expect(!allEntries(in: outline).contains { $0.entry.name == "Not a heading" })
    }

    // MARK: - Language support and document derivation

    @Test("Unsupported languages return an empty outline")
    func unsupportedLanguages() {
        #expect(DocumentOutline.supports(.csharp))
        #expect(DocumentOutline.supports(.swift))
        #expect(DocumentOutline.supports(.rust))
        #expect(DocumentOutline.supports(.markdown))
        #expect(!DocumentOutline.supports(.json))
        #expect(!DocumentOutline.supports(.xml))
        #expect(!DocumentOutline.supports(.plainText))

        #expect(DocumentOutline.parse("{\"name\": \"value\"}", language: .json).isEmpty)
        #expect(DocumentOutline.parse("<Project />", language: .xml).isEmpty)
        #expect(DocumentOutline.parse("class NotCSharp {}", language: .plainText).isEmpty)
        #expect(DocumentOutline.parse("key: value", language: .yaml).isEmpty)
    }

    @Test("Derivation reads unsaved editable text and falls back to code lines")
    func derivesFromCurrentDocumentText() throws {
        var edited = WorkbenchDocument(
            id: "Order.cs",
            fileName: "Order.cs",
            iconKind: .csharp,
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken("namespace Stale;", .plain)]),
                CodeLine(number: 2, tokens: [SyntaxToken("public class Old { }", .plain)]),
            ]
        )
        edited.editableText = """
        namespace Live;
        public class Edited
        {
            public void Run() { }
        }
        """
        let liveOutline = DocumentOutline.derive(from: edited)
        let names = allEntries(in: liveOutline).map(\.entry.name)
        #expect(names == ["Live", "Edited", "Run"])
        #expect(!names.contains("Stale"))
        #expect(!names.contains("Old"))

        let readOnly = WorkbenchDocument(
            id: "ReadOnly.cs",
            fileName: "ReadOnly.cs",
            iconKind: .csharp,
            codeLines: [
                CodeLine(number: 1, tokens: [SyntaxToken("public class ReadOnly", .plain)]),
                CodeLine(number: 2, tokens: [SyntaxToken("{", .plain)]),
                CodeLine(number: 3, tokens: [SyntaxToken("    public void Go() { }", .plain)]),
                CodeLine(number: 4, tokens: [SyntaxToken("}", .plain)]),
            ]
        )
        let fallbackOutline = DocumentOutline.derive(from: readOnly)
        #expect(allEntries(in: fallbackOutline).map(\.entry.name) == ["ReadOnly", "Go"])

        var unsupported = WorkbenchDocument(
            id: "appsettings.json",
            fileName: "appsettings.json",
            iconKind: .braces
        )
        unsupported.editableText = "{\"connectionStrings\": {}}"
        #expect(DocumentOutline.derive(from: unsupported).isEmpty)
    }

    @Test("Collapsing a parent hides its descendants in visible rows")
    func visibleRowsRespectCollapsedParents() throws {
        let outline = DocumentOutline.parse("""
        namespace App;
        public class Order
        {
            public void Run() { }
            public int Count { get; set; }
        }
        """, language: .csharp)
        let namespace = try #require(outline.entries.first)
        let type = try #require(namespace.children.first)

        #expect(outline.visibleRows().map(\.entry.name) == ["App", "Order", "Run", "Count"])
        #expect(outline.visibleRows(collapsedIDs: [type.id]).map(\.entry.name) == ["App", "Order"])
        #expect(outline.visibleRows(collapsedIDs: [namespace.id]).map(\.entry.name) == ["App"])
        #expect(outline.visibleRows().map(\.depth) == [0, 1, 2, 2])
    }

    @Test("Large C# files parse in a single pass with all declarations present")
    func largeFileParse() {
        var source = "namespace Big;\n"
        source.reserveCapacity(400_000)
        let classCount = 1500
        for index in 0..<classCount {
            source += "public class Service\(index)\n{\n"
            source += "    public int Value { get; set; }\n"
            source += "    public void Run\(index)() { }\n"
            source += "    public async Task<int> Load\(index)(int id)\n    {\n        return id;\n    }\n"
            source += "}\n"
        }
        let outline = DocumentOutline.parse(source, language: .csharp)
        #expect(outline.entries.count == 1)
        #expect(outline.entries.first?.children.count == classCount)
        let first = outline.entries.first?.children.first
        #expect(first?.children.map(\.name) == ["Value", "Run0", "Load0"])
    }
}
