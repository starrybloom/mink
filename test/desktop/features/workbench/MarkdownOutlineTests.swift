import Foundation
@testable import MinkFeatures
import Testing

@Suite("Markdown heading outline (milestone 15, #87)")
struct MarkdownOutlineTests {
    private func parse(_ source: String) -> DocumentOutline {
        DocumentOutline.parse(source, language: .markdown)
    }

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

    @Test("ATX headings nest by level from H1 through H6 and record levels and positions")
    func nestedAtxHeadings() throws {
        let source = """
        # One
        ## Two
        ### Three
        #### Four
        ##### Five
        ###### Six
        ## Two B
        ### Three B
        """
        let outline = parse(source)
        #expect(outline.entries.map(\.name) == ["One"])
        let one = try #require(outline.entries.first)
        #expect(one.headingLevel == 1)
        #expect(one.line == 1)
        #expect(one.column == 3)
        #expect(one.children.map(\.name) == ["Two", "Two B"])
        #expect(one.children.map(\.headingLevel) == [2, 2])

        let two = try #require(one.children.first)
        #expect(two.line == 2)
        #expect(two.column == 4)
        let three = try #require(two.children.first)
        #expect(three.headingLevel == 3)
        #expect(three.line == 3)
        #expect(three.children.map(\.name) == ["Four"])
        let four = try #require(three.children.first)
        #expect(four.headingLevel == 4)
        let five = try #require(four.children.first)
        #expect(five.headingLevel == 5)
        let six = try #require(five.children.first)
        #expect(six.headingLevel == 6)
        #expect(six.line == 6)

        let twoB = try #require(one.children.last)
        #expect(twoB.line == 7)
        #expect(twoB.children.map(\.name) == ["Three B"])
        #expect(twoB.children.first?.headingLevel == 3)
        #expect(twoB.children.first?.line == 8)

        let flat = allEntries(in: outline)
        #expect(flat.map(\.entry.headingLevel) == [1, 2, 3, 4, 5, 6, 2, 3])
        #expect(flat.map(\.entry.line) == Array(1...8))
        #expect(flat.allSatisfy { $0.entry.kind == .heading })
    }

    @Test("ATX edge cases reject hashtags, over-deep headings, empty titles, and indented code")
    func atxEdgeCases() throws {
        let source = """
        #hashtag
        ####### Too many
            # indented code
           ### Three spaces
        ## Trailing ##
        #
        """
        let outline = parse(source)
        let headings = allEntries(in: outline).map(\.entry)
        #expect(headings.map(\.name) == ["Three spaces", "Trailing"])
        let three = try #require(headings.first)
        #expect(three.headingLevel == 3)
        #expect(three.line == 4)
        #expect(three.column == 8)
        let trailing = try #require(headings.last)
        #expect(trailing.headingLevel == 2)
        #expect(trailing.line == 5)
        #expect(trailing.column == 4)
    }

    @Test("Setext headings require an immediately preceding paragraph line")
    func setextHeadings() throws {
        let source = """
        Setext One
        ===
        Setext Two
        ---
        Rule after blank

        ---
        ## ATX After
        """
        let outline = parse(source)
        let entries = allEntries(in: outline).map(\.entry)
        #expect(entries.map(\.name) == ["Setext One", "Setext Two", "ATX After"])
        #expect(entries.map(\.headingLevel) == [1, 2, 2])
        #expect(entries.map(\.line) == [1, 3, 8])
        #expect(entries[0].column == 1)
        #expect(entries[1].column == 1)
        #expect(entries[2].column == 4)
        #expect(outline.entries.map(\.name) == ["Setext One"])
        #expect(outline.entries.first?.children.map(\.name) == ["Setext Two", "ATX After"])
    }

    @Test("Fenced code blocks require the same character and at least the opening length")
    func fencedCodeBlocks() throws {
        let source = """
        # Before
        ````
        # Not heading
        ```
        # Still not heading
        ~~~~
        ````
        # After
        ~~~lang
        # Also not
        ~~~~
        # Tilde after
        """
        let outline = parse(source)
        let headings = allEntries(in: outline).map(\.entry)
        #expect(headings.map(\.name) == ["Before", "After", "Tilde after"])
        #expect(headings.map(\.line) == [1, 8, 12])
        #expect(headings.allSatisfy { $0.headingLevel == 1 })
        #expect(!headings.contains { $0.name.contains("heading") || $0.name.contains("Not") })
    }

    @Test("Four-space indented code lines never produce headings")
    func indentedCodeBlocks() {
        let source = """
            # Not heading
        ## Real
            Setext fake
            ===
        """
        let outline = parse(source)
        let headings = allEntries(in: outline).map(\.entry)
        #expect(headings.map(\.name) == ["Real"])
        #expect(headings.map(\.headingLevel) == [2])
        #expect(headings.map(\.line) == [2])
    }

    @Test("Adding and removing a fence refreshes headings and their positions in one pass")
    func fenceRefresh() {
        let unfenced = """
        # Title
        ## One
        ## Hidden
        ## Two
        """
        let fenced = """
        # Title
        ## One
        ```
        ## Hidden
        ```
        ## Two
        """
        let before = parse(unfenced)
        #expect(allEntries(in: before).map(\.entry.name) == ["Title", "One", "Hidden", "Two"])
        #expect(allEntries(in: before).map(\.entry.line) == [1, 2, 3, 4])

        let during = parse(fenced)
        #expect(allEntries(in: during).map(\.entry.name) == ["Title", "One", "Two"])
        #expect(allEntries(in: during).map(\.entry.line) == [1, 2, 6])
        #expect(during.entries.first?.children.first?.line == 2)
        #expect(during.entries.first?.children.last?.line == 6)

        let restored = parse(unfenced)
        #expect(restored == before)
        #expect(allEntries(in: restored).map(\.entry.name) == ["Title", "One", "Hidden", "Two"])
        #expect(allEntries(in: restored).map(\.entry.line) == [1, 2, 3, 4])
    }

    @Test("Heading count and level range helpers summarize markdown outlines")
    func headingSummaryHelpers() {
        let plain = parse("Just text\n\nNo headings")
        #expect(plain.markdownHeadingCount == 0)
        #expect(plain.markdownLevelRangeLabel == nil)

        let single = parse("## Only")
        #expect(single.markdownHeadingCount == 1)
        #expect(single.markdownLevelRangeLabel == "H2")

        let same = parse("## A\n### B\n## C")
        #expect(same.markdownHeadingCount == 3)
        #expect(same.markdownLevelRangeLabel == "H2–H3")

        let mixed = parse("# A\n### C\n## B\n#### D")
        #expect(mixed.markdownHeadingCount == 4)
        #expect(mixed.markdownLevelRangeLabel == "H1–H4")

        let csharp = DocumentOutline.parse("public class Order {}", language: .csharp)
        #expect(csharp.markdownHeadingCount == 0)
        #expect(csharp.markdownLevelRangeLabel == nil)
    }

    @Test("Non-markdown outline entries leave headingLevel unset")
    func nonMarkdownHeadingLevel() {
        let outline = DocumentOutline.parse("public class Order {}", language: .csharp)
        let entry = outline.entries.first
        #expect(entry?.headingLevel == nil)
    }
}
