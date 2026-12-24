import Foundation
@testable import MinkFeatures
import Testing

@Suite("Companion language tokenizers (milestone 15, #84–#89)")
struct CompanionTokenizerTests {
    private typealias Tokenizer = SourceSyntaxTokenizer

    // MARK: - Helpers

    private func tokens(_ text: String, _ language: Tokenizer.Language) -> [SyntaxToken] {
        Tokenizer.tokenize(text: text, language: language).flatMap(\.tokens)
    }

    private func lineTokens(_ lines: [String], _ language: Tokenizer.Language) -> [[SyntaxToken]] {
        lines.map { line in
            Tokenizer.tokenize(text: line, language: language)[0].tokens
        }
    }

    private func expectRoundTrip(
        _ text: String,
        _ language: Tokenizer.Language,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let lines = Tokenizer.tokenize(text: text, language: language)
        var expected = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { expected.removeLast() }
        #expect(lines.map { $0.tokens.map(\.text).joined() } == expected, sourceLocation: sourceLocation)
    }

    private func expectIncrementalMatchesFull(
        old: String,
        new: String,
        editedLineRange: Range<Int>,
        language: Tokenizer.Language,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let previous = Tokenizer.tokenizeDocument(text: old, language: language)
        let result = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: new,
            language: language,
            editedLineRange: editedLineRange
        )
        let expected = Tokenizer.tokenizeDocument(text: new, language: language)
        #expect(result.tokenization == expected, sourceLocation: sourceLocation)
    }

    // MARK: - #84 XML / MSBuild & Razor

    @Test("XML/MSBuild highlights tags, attributes, values, comments, PI, CDATA, and malformed markup")
    func xmlMarkup() {
        let source = #"""
        <?xml version="1.0"?>
        <Project Sdk="Microsoft.NET.Sdk">
          <ItemGroup Condition='true'>
            <Compile Include="Order.cs" />
          </ItemGroup>
          <!-- multi
               line -->
          <Target><![CDATA[<raw>]]></Target>
        </Project>
        """#
        expectRoundTrip(source, .xml)
        let lines = Tokenizer.tokenize(text: source, language: .xml)
        let all = lines.flatMap(\.tokens)
        #expect(all.contains { $0.kind == .tag && $0.text == "xml" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "version" })
        #expect(all.contains { $0.kind == .tag && $0.text == "Project" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "Sdk" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"Microsoft.NET.Sdk\"" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "Condition" })
        #expect(all.contains { $0.kind == .string && $0.text == "'true'" })
        #expect(all.contains { $0.kind == .tag && $0.text == "Compile" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "Include" })
        #expect(all.contains { $0.kind == .comment && $0.text == "<!-- multi" })
        #expect(all.contains { $0.kind == .comment && $0.text.contains("line -->") })
        #expect(all.contains { $0.kind == .string && $0.text == "<raw>" })

        // Malformed and unclosed tags remain readable and never consume the line.
        let malformed = [
            "<Project Sdk=\"x\"",
            "<ItemGroup",
            "<broken attr=\"unterminated",
            "-->",
        ]
        for line in malformed {
            let tokens = tokens(line, .xml)
            #expect(tokens.map(\.text).joined() == line)
        }
        let broken = tokens(malformed[2], .xml)
        #expect(broken.contains { $0.kind == .tag && $0.text == "broken" })
        #expect(broken.contains { $0.kind == .attribute && $0.text == "attr" })
        #expect(broken.contains { $0.kind == .string && $0.text == "\"unterminated" })
    }

    @Test("Razor highlights directives as flow, markup as tags/attributes, comments, and expressions")
    func razorMarkup() {
        let source = """
        @page "/invoices/{id:int}"
        @using Harbor.Api.Models
        @if (Model.Total > 0)
        {
            <div class="summary">@Model.Name</div>
        }
        @* hidden
        still hidden *@
        @code {
            var total = @(Model.Count + 1);
        }
        """
        expectRoundTrip(source, .razor)
        let lines = Tokenizer.tokenize(text: source, language: .razor)
        let all = lines.flatMap(\.tokens)
        #expect(all.contains { $0.kind == .flow && $0.text == "@page" })
        #expect(all.contains { $0.kind == .flow && $0.text == "@using" })
        #expect(all.contains { $0.kind == .flow && $0.text == "@if" })
        #expect(all.contains { $0.kind == .flow && $0.text == "@code" })
        #expect(all.contains { $0.kind == .tag && $0.text == "div" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "class" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"summary\"" })
        #expect(lines[0].tokens.contains { $0.kind == .string && $0.text == "\"/invoices/{id:int}\"" })
        #expect(lines[6].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[7].tokens.allSatisfy { $0.kind == .comment })
        // Inline expressions stay readable as separate tokens.
        #expect(lines[4].tokens.contains { $0.text.contains("Model") })
        #expect(lines[9].tokens.contains { $0.text == "Model" })
        #expect(lines[9].tokens.contains { $0.text == "Count" })
    }

    @Test("Razor comment boundaries propagate incrementally")
    func razorCommentIncremental() {
        let old = """
        @code {
        @* open
        hidden
        still hidden
        """
        let new = """
        @code {
        @* open
        hidden
        still hidden *@
        shown
        """
        expectIncrementalMatchesFull(old: old, new: new, editedLineRange: 3..<4, language: .razor)
        let result = Tokenizer.tokenizeDocument(text: new, language: .razor)
        #expect(result.lines.last?.tokens.allSatisfy { $0.kind != .comment } == true)
    }

    // MARK: - #85 JSON, JSONC, YAML, TOML

    @Test("JSON does not treat slash sequences as comments; JSONC supports line and block comments")
    func jsonAndJSONC() {
        let jsonSource = #"{"name": "Mink", "count": 3, "enabled": true, "path": "http://x/*y*/"}"#
        let json = tokens(jsonSource, .json)
        #expect(!json.contains { $0.kind == .comment })
        #expect(json.contains { $0.kind == .symbol && $0.text == "\"name\"" })
        #expect(json.contains { $0.kind == .string && $0.text == "\"Mink\"" })
        #expect(json.contains { $0.kind == .number && $0.text == "3" })
        #expect(json.contains { $0.kind == .keyword && $0.text == "true" })
        #expect(json.contains { $0.kind == .string && $0.text == "\"http://x/*y*/\"" })

        let jsoncSource = """
        {
          // line note
          "name": "Mink",
          /* block note */
          "count": 2
        }
        """
        expectRoundTrip(jsoncSource, .jsonc)
        let jsonc = tokens(jsoncSource, .jsonc)
        #expect(jsonc.contains { $0.kind == .comment && $0.text == "// line note" })
        #expect(jsonc.contains { $0.kind == .comment && $0.text == "/* block note */" })
        #expect(jsonc.contains { $0.kind == .symbol && $0.text == "\"name\"" })
        #expect(jsonc.contains { $0.kind == .number && $0.text == "2" })

        // A JSONC block comment opened on an edited line recolors following lines
        // until the closing delimiter and then converges with the untouched tail.
        let old = "{\n  \"a\": 1,\n  \"b\": 2,\n  \"c\": 3\n}"
        let new = "{\n  /* \"a\": 1,\n  \"b\": 2,\n  */ \"c\": 3\n}"
        expectIncrementalMatchesFull(old: old, new: new, editedLineRange: 1..<2, language: .jsonc)
    }

    @Test("YAML highlights keys, values, anchors, aliases, markers, and whitespace-delimited comments")
    func yamlGrammar() {
        let source = """
        ---
        version: &app_version "1.2.3"
        service:
          image: *app_image  # pinned
          replicas: 3
          enabled: true
          tag: v1#notcomment
        ...
        """
        expectRoundTrip(source, .yaml)
        let lines = Tokenizer.tokenize(text: source, language: .yaml)
        let all = lines.flatMap(\.tokens)
        #expect(lines[0].tokens.contains { $0.kind == .punctuation && $0.text == "---" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "version" })
        #expect(all.contains { $0.kind == .constant && $0.text == "&app_version" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"1.2.3\"" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "service" })
        #expect(all.contains { $0.kind == .constant && $0.text == "*app_image" })
        #expect(all.contains { $0.kind == .comment && $0.text == "# pinned" })
        #expect(all.contains { $0.kind == .number && $0.text == "3" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "true" })
        #expect(lines[7].tokens.contains { $0.kind == .punctuation && $0.text == "..." })
        // `#` only starts a comment at line start or after whitespace.
        #expect(!all.contains { $0.kind == .comment && $0.text.contains("notcomment") })
        let tag = lines[6].tokens.map(\.text).joined()
        #expect(tag.contains("v1#notcomment"))
    }

    @Test("TOML highlights tables, keys, strings, multiline strings, dates, booleans, and comments")
    func tomlGrammar() {
        let source = #"""
        # config
        title = "Mink"
        [server]
        port = 8080
        enabled = true
        created = 2024-01-15T10:30:00Z
        [[plugins]]
        name = 'orders'
        notes = """
        multi
        line
        """
        """#
        expectRoundTrip(source, .toml)
        let lines = Tokenizer.tokenize(text: source, language: .toml)
        let all = lines.flatMap(\.tokens)
        #expect(lines[0].tokens.contains { $0.kind == .comment && $0.text == "# config" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "title" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"Mink\"" })
        #expect(all.contains { $0.kind == .type && $0.text == "[server]" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "port" })
        #expect(all.contains { $0.kind == .number && $0.text == "8080" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "true" })
        #expect(all.contains { $0.kind == .number && $0.text == "2024-01-15T10:30:00Z" })
        #expect(all.contains { $0.kind == .type && $0.text == "[[plugins]]" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "name" })
        #expect(all.contains { $0.kind == .string && $0.text == "'orders'" })
        #expect(lines[9].tokens.allSatisfy { $0.kind == .string })
        #expect(lines[10].tokens.allSatisfy { $0.kind == .string })
        #expect(lines[11].tokens.allSatisfy { $0.kind == .string })

        // Opening a multiline string on an edited line propagates through the
        // inserted lines and converges on the trailing assignment.
        let old = "a = 1\nb = \"x\"\nc = 2"
        let new = "a = 1\nb = \"\"\"x\ny\n\"\"\"\nc = 2"
        expectIncrementalMatchesFull(old: old, new: new, editedLineRange: 1..<2, language: .toml)
        let result = Tokenizer.tokenizeDocument(text: new, language: .toml)
        #expect(result.lines[1].tokens.contains { $0.kind == .string })
        #expect(result.lines[2].tokens.allSatisfy { $0.kind == .string })
        #expect(result.lines[3].tokens.allSatisfy { $0.kind == .string })
        #expect(result.lines[4].tokens.contains { $0.kind == .symbol && $0.text == "c" })
    }

    // MARK: - #86 HTML, CSS, JS/TS, JSX/TSX

    @Test("HTML highlights doctype, tags, attributes, entities, comments, and embedded CSS/JS")
    func htmlGrammar() {
        let source = #"""
        <!DOCTYPE html>
        <html lang="en">
          <!-- comment
               continues -->
          <body>
            <p class="intro">Hello &amp; welcome</p>
            <style>
              .card { color: #fff; }
            </style>
            <script>
              const total = 1 < 2 ? 3 : 4;
            </script>
          </body>
        </html>
        """#
        expectRoundTrip(source, .html)
        let lines = Tokenizer.tokenize(text: source, language: .html)
        let all = lines.flatMap(\.tokens)
        #expect(all.contains { $0.kind == .keyword && $0.text == "DOCTYPE" })
        #expect(all.contains { $0.kind == .tag && $0.text.lowercased() == "html" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "lang" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"en\"" })
        #expect(all.contains { $0.kind == .comment && $0.text == "<!-- comment" })
        #expect(all.contains { $0.kind == .comment && $0.text.contains("continues -->") })
        #expect(all.contains { $0.kind == .constant && $0.text == "&amp;" })
        // Embedded style uses CSS tokens.
        #expect(all.contains { $0.kind == .tag && $0.text == "card" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "color" })
        #expect(all.contains { $0.kind == .string && $0.text == "#fff" })
        // Embedded script uses JS tokens, not HTML markup for `<`.
        #expect(all.contains { $0.kind == .keyword && $0.text == "const" })
        #expect(all.contains { $0.kind == .number && $0.text == "1" })
        #expect(!all.contains { $0.kind == .tag && $0.text == "2" })
        #expect(Tokenizer.tokenize(text: "<style>body { margin: 0; }</style>", language: .html)[0].tokens.contains {
            $0.kind == .type && $0.text == "body"
        })

        let old = "<style>\nbody { color: red; }\n</style>\n<div>ok</div>"
        let new = "<style>\nbody { color: red; }\ndiv { color: blue; }\n</style>\n<div>ok</div>"
        expectIncrementalMatchesFull(old: old, new: new, editedLineRange: 2..<3, language: .html)
    }

    @Test("CSS/SCSS/LESS highlights selectors, properties, values, hex colors, at-rules, and comments")
    func cssGrammar() {
        let source = """
        @import "tokens.css";
        .card,
        #hero {
          color: #ff00aa;
          padding: 12px;
          content: "hi";
        }
        // scss line note
        @media (max-width: 600px) {
          .card { display: none; }
        }
        /* multi
           comment */
        """
        expectRoundTrip(source, .css)
        let lines = Tokenizer.tokenize(text: source, language: .css)
        let all = lines.flatMap(\.tokens)
        #expect(all.contains { $0.kind == .flow && $0.text == "@import" })
        #expect(all.contains { $0.kind == .flow && $0.text == "@media" })
        #expect(all.contains { $0.kind == .tag && $0.text == "card" })
        #expect(all.contains { $0.kind == .tag && $0.text == "hero" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "color" })
        #expect(all.contains { $0.kind == .string && $0.text == "#ff00aa" })
        #expect(all.contains { $0.kind == .number && $0.text == "12px" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"hi\"" })
        #expect(all.contains { $0.kind == .comment && $0.text == "// scss line note" })
        #expect(all.contains { $0.kind == .comment && $0.text == "/* multi" })
        #expect(all.contains { $0.kind == .comment && $0.text.contains("comment */") })
        #expect(lines[11].tokens.allSatisfy { $0.kind == .comment })
    }

    @Test("JavaScript and TypeScript comparisons and generics are not markup tags")
    func scriptGrammar() {
        let plain = """
        // classify
        const total = a < b && c > d;
        const value = format<Invoice>(y);
        const label = `multi
        line`;
        """
        expectRoundTrip(plain, .javascript)
        let jsLines = Tokenizer.tokenize(text: plain, language: .javascript)
        let js = jsLines.flatMap(\.tokens)
        #expect(!js.contains { $0.kind == .tag || $0.kind == .attribute })
        #expect(js.contains { $0.kind == .comment && $0.text == "// classify" })
        #expect(js.contains { $0.kind == .keyword && $0.text == "const" })
        #expect(js.contains { $0.kind == .string && $0.text == "`multi" })
        #expect(jsLines[4].tokens.contains { $0.kind == .string && $0.text == "line`" })

        let tsSource = """
        interface Invoice {
          id: number;
          total: Decimal;
        }
        type Status = "open" | "paid";
        export function format(invoice: Invoice): string { return "x"; }
        """
        expectRoundTrip(tsSource, .typescript)
        let ts = tokens(tsSource, .typescript)
        #expect(ts.contains { $0.kind == .keyword && $0.text == "interface" })
        #expect(ts.contains { $0.kind == .type && $0.text == "Invoice" })
        #expect(ts.contains { $0.kind == .keyword && $0.text == "number" })
        #expect(ts.contains { $0.kind == .keyword && $0.text == "string" })
        #expect(ts.contains { $0.kind == .keyword && $0.text == "type" })
        #expect(ts.contains { $0.kind == .keyword && $0.text == "export" })
        #expect(ts.contains { $0.kind == .keyword && $0.text == "function" })
        #expect(ts.contains { $0.kind == .method && $0.text == "format" })
        #expect(ts.contains { $0.kind == .flow && $0.text == "return" })
        #expect(ts.contains { $0.kind == .type && $0.text == "Invoice" })

        // Multiline template literal edits converge with full tokenization.
        let old = "const s = \"hi\";\nconst t = 1;"
        let new = "const s = `hi\nthere`;\nconst t = 1;"
        expectIncrementalMatchesFull(old: old, new: new, editedLineRange: 0..<1, language: .typescript)
        let result = Tokenizer.tokenizeDocument(text: new, language: .typescript)
        #expect(result.lines[0].tokens.contains { $0.kind == .string && $0.text == "`hi" })
        #expect(result.lines[1].tokens.contains { $0.kind == .string && $0.text == "there`" })
        #expect(result.lines[2].tokens.contains { $0.kind == .keyword && $0.text == "const" })
    }

    @Test("Embedded HTML script templates and multiline JSX tags converge incrementally")
    func embeddedScriptAndMultilineJSX() {
        let oldHTML = "<script>\nconst a = 1;\n</script>\n<div>ok</div>"
        let newHTML = "<script>\nconst a = `open\nclosed`;\n</script>\n<div>ok</div>"
        expectIncrementalMatchesFull(
            old: oldHTML,
            new: newHTML,
            editedLineRange: 1..<2,
            language: .html
        )
        let htmlLines = Tokenizer.tokenizeDocument(text: newHTML, language: .html)
        #expect(htmlLines.lines[1].tokens.contains { $0.kind == .string && $0.text == "`open" })
        #expect(htmlLines.lines[2].tokens.contains { $0.kind == .string && $0.text == "closed`" })
        #expect(htmlLines.lines[3].tokens.contains { $0.kind == .tag && $0.text == "script" })

        let oldJSX = "function Card() {\n  return <form className=\"x\">hi</form>;\n}"
        let newJSX = """
        function Card() {
          return (
            <form
              className="x"
              onSubmit={save}
            >hi</form>
          );
        }
        """
        expectIncrementalMatchesFull(
            old: oldJSX,
            new: newJSX,
            editedLineRange: 1..<2,
            language: .tsx
        )
        let jsxTokens = Tokenizer.tokenizeDocument(text: newJSX, language: .tsx)
            .lines.flatMap(\.tokens)
        #expect(jsxTokens.contains { $0.kind == .tag && $0.text == "form" })
        #expect(jsxTokens.contains { $0.kind == .attribute && $0.text == "className" })
        #expect(jsxTokens.contains { $0.kind == .attribute && $0.text == "onSubmit" })
        #expect(jsxTokens.contains { $0.kind == .keyword && $0.text == "function" })
    }

    @Test("JSX/TSX adds embedded markup and expressions, and switching from TS/TSX does not leak markup")
    func jsxAndTSXGrammar() {
        let source = """
        export function InvoiceCard({ total }: Props) {
          return (
            <form className="invoice">
              <InvoiceCard amount={total} />
              <span>{format(total)}</span>
            </form>
          );
        }
        """
        expectRoundTrip(source, .tsx)
        let lines = Tokenizer.tokenize(text: source, language: .tsx)
        let all = lines.flatMap(\.tokens)
        #expect(all.contains { $0.kind == .tag && $0.text == "form" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "className" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"invoice\"" })
        #expect(all.contains { $0.kind == .tag && $0.text == "InvoiceCard" })
        #expect(all.contains { $0.kind == .attribute && $0.text == "amount" })
        #expect(all.contains { $0.kind == .tag && $0.text == "span" })
        #expect(all.contains { $0.kind == .method && $0.text == "format" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "export" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "function" })
        #expect(all.contains { $0.kind == .flow && $0.text == "return" })
        // Code after the closing JSX tag returns to normal JS tokenization.
        #expect(lines[6].tokens.map(\.text).joined() == "  );")
        #expect(!lines[6].tokens.contains { $0.kind == .tag || $0.kind == .attribute })

        // JSX/TSX comparisons and generics are still not tags.
        let compare = "const ok = a < b && format<Invoice>(x);\n"
        let compareTokens = tokens(compare, .tsx)
        #expect(!compareTokens.contains { $0.kind == .tag || $0.kind == .attribute })

        // Same source under TypeScript must not inherit JSX markup colors.
        let mixed = #"const view = <form className="invoice"><span>{name}</span></form>;"#
        let tsTokens = tokens(mixed, .typescript)
        #expect(!tsTokens.contains { $0.kind == .tag || $0.kind == .attribute })
        let tsxTokens = tokens(mixed, .tsx)
        #expect(tsxTokens.contains { $0.kind == .tag && $0.text == "form" })
        #expect(tsxTokens.contains { $0.kind == .attribute && $0.text == "className" })
        #expect(Tokenizer.Language(fileName: "App.tsx") == .tsx)
        #expect(Tokenizer.Language(fileName: "App.ts") == .typescript)
        #expect(Tokenizer.Language(fileName: "App.jsx") == .jsx)
        #expect(Tokenizer.Language(fileName: "App.js") == .javascript)

        // Reusing a TSX tokenization while switching to TypeScript resets JSX state.
        let jsxDoc = "<div className=\"x\">\nhello\n</div>"
        let previous = Tokenizer.tokenizeDocument(text: jsxDoc, language: .tsx)
        let switched = Tokenizer.tokenizeIncrementally(
            previous: previous,
            text: jsxDoc,
            language: .typescript,
            editedLineRange: 0..<3
        )
        #expect(switched.tokenization == Tokenizer.tokenizeDocument(text: jsxDoc, language: .typescript))
        #expect(!switched.tokenization.lines.flatMap(\.tokens).contains { $0.kind == .tag })
    }

    // MARK: - #87 Markdown

    @Test("Markdown highlights headings, fences, inline code, links, emphasis, lists, quotes, and rules")
    func markdownGrammar() {
        let source = """
        # Title
        ## Section
        Paragraph with `inline` and [Docs](https://example.com) and **bold** and *italic*.
        - item one
        1. first
        > quote
        ---
        ```swift
        # Not a heading
        ~~~
        # Still not a heading
        ```
        ~~~
        ## Not heading either
        ~~~
        ###### Deep
        """
        expectRoundTrip(source, .markdown)
        let lines = Tokenizer.tokenize(text: source, language: .markdown)
        let all = lines.flatMap(\.tokens)
        #expect(lines[0].tokens == [SyntaxToken("# Title", .method)])
        #expect(lines[1].tokens == [SyntaxToken("## Section", .method)])
        #expect(all.contains { $0.kind == .string && $0.text == "`inline`" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "**bold**" })
        #expect(all.contains { $0.kind == .type && $0.text == "*italic*" })
        let label = all.first { $0.text == "Docs" }
        let url = all.first { $0.text == "https://example.com" }
        #expect(label != nil)
        #expect(url != nil)
        #expect(label?.kind != url?.kind)
        #expect(all.contains { $0.kind == .punctuation && $0.text == "-" })
        #expect(all.contains { $0.kind == .punctuation && $0.text == "1." })
        #expect(lines[5].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[6].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[7].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[8].tokens == [SyntaxToken("# Not a heading", .plain)])
        #expect(lines[9].tokens == [SyntaxToken("~~~", .plain)])
        #expect(lines[10].tokens == [SyntaxToken("# Still not a heading", .plain)])
        #expect(lines[11].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[12].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[13].tokens == [SyntaxToken("## Not heading either", .plain)])
        #expect(lines[14].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[15].tokens == [SyntaxToken("###### Deep", .method)])

        // Opening a longer fence on an edited line recolors following lines.
        let old = "# A\ntext\n~~~~\n# Inside\n~~~~\n# B"
        let new = "# A\n~~~\n# Inside\n~~~\n# B"
        expectIncrementalMatchesFull(old: old, new: new, editedLineRange: 1..<2, language: .markdown)
    }

    // MARK: - #88 SQL, GraphQL, Protobuf

    @Test("SQL highlights case-insensitive keywords, types, functions, strings, numbers, and comments")
    func sqlGrammar() {
        let source = """
        -- list invoices
        SELECT i.id, COUNT(o.id) AS total
        FROM invoices AS i
        LEFT JOIN orders AS o ON o.invoice_id = i.id
        WHERE i.total >= 10.50 AND i.status = 'paid' /* open */
        GROUP BY i.id;
        /* multi
           comment */
        DELETE FROM invoices WHERE id = 1;
        """
        expectRoundTrip(source, .sql)
        let lines = Tokenizer.tokenize(text: source, language: .sql)
        let all = lines.flatMap(\.tokens)
        #expect(all.contains { $0.kind == .comment && $0.text == "-- list invoices" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "SELECT" })
        #expect(all.contains { $0.kind == .method && $0.text == "COUNT" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "AS" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "FROM" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "LEFT" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "JOIN" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "WHERE" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "AND" })
        #expect(all.contains { $0.kind == .string && $0.text == "'paid'" })
        #expect(all.contains { $0.kind == .number && $0.text == "10.50" })
        #expect(all.contains { $0.kind == .comment && $0.text == "/* open */" })
        #expect(lines[6].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[7].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[8].tokens.contains { $0.kind == .keyword && $0.text == "DELETE" })

        let lower = tokens("select id, coalesce(name, 'x') from users where active = true", .sql)
        #expect(lower.contains { $0.kind == .keyword && $0.text == "select" })
        #expect(lower.contains { $0.kind == .keyword && $0.text == "from" })
        #expect(lower.contains { $0.kind == .method && $0.text == "coalesce" })
        #expect(lower.contains { $0.kind == .keyword && $0.text == "true" })

        let typed = tokens(
            "CREATE TABLE invoices (id UUID PRIMARY KEY, total DECIMAL(10, 2), created_at TIMESTAMP NOT NULL);",
            .sql
        )
        #expect(typed.contains { $0.kind == .keyword && $0.text == "CREATE" })
        #expect(typed.contains { $0.kind == .keyword && $0.text == "TABLE" })
        #expect(typed.contains { $0.kind == .type && $0.text == "UUID" })
        #expect(typed.contains { $0.kind == .keyword && $0.text == "PRIMARY" })
        #expect(typed.contains { $0.kind == .keyword && $0.text == "KEY" })
        #expect(typed.contains { $0.kind == .type && $0.text == "DECIMAL" })
        #expect(typed.contains { $0.kind == .type && $0.text == "TIMESTAMP" })
        #expect(typed.contains { $0.kind == .keyword && $0.text == "NULL" })

        // Incomplete declarations keep earlier tokens and block comments propagate.
        let unfinished = tokens("CREATE TABLE inv", .sql)
        #expect(unfinished.contains { $0.kind == .keyword && $0.text == "CREATE" })
        #expect(unfinished.contains { $0.kind == .keyword && $0.text == "TABLE" })
        #expect(unfinished.contains { $0.text.contains("inv") })
        expectIncrementalMatchesFull(
            old: "SELECT 1;\nSELECT 2;\nSELECT 3;",
            new: "SELECT 1;\nSELECT /* open\nSELECT 3;",
            editedLineRange: 1..<2,
            language: .sql
        )
    }

    @Test("GraphQL highlights keywords, types, directives, variables, strings, and block strings")
    func graphqlGrammar() {
        let source = """
        # schema
        query GetInvoice($id: ID!) {
          invoice(id: $id) {
            id
            total
          }
        }
        type Invoice implements Node {
          id: ID!
          total: Decimal!
          status: Status @deprecated
        }
        fragment InvoiceFields on Invoice {
          id
        }
        """
        expectRoundTrip(source, .graphql)
        let all = tokens(source, .graphql)
        #expect(all.contains { $0.kind == .comment && $0.text == "# schema" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "query" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "type" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "implements" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "fragment" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "on" })
        #expect(all.contains { $0.kind == .type && $0.text == "ID" })
        #expect(all.contains { $0.kind == .type && $0.text == "Invoice" })
        #expect(all.contains { $0.kind == .type && $0.text == "Decimal" })
        #expect(all.contains { $0.kind == .type && $0.text == "Status" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "$id" })
        #expect(all.contains { $0.kind == .constant && $0.text == "@deprecated" })

        let block = "\"\"\"description\ncontinued\"\"\"\ntype Query { hello: String }"
        expectRoundTrip(block, .graphql)
        let blockLines = Tokenizer.tokenize(text: block, language: .graphql)
        #expect(blockLines[0].tokens.allSatisfy { $0.kind == .string })
        #expect(blockLines[1].tokens.allSatisfy { $0.kind == .string })
        #expect(blockLines[2].tokens.contains { $0.kind == .keyword && $0.text == "type" })
        #expect(blockLines[2].tokens.contains { $0.kind == .type && $0.text == "String" })

        let unfinished = tokens("type Query {", .graphql)
        #expect(unfinished.contains { $0.kind == .keyword && $0.text == "type" })
        #expect(unfinished.contains { $0.kind == .type && $0.text == "Query" })

        expectIncrementalMatchesFull(
            old: "type Query {\n  hello: String\n}",
            new: "\"\"\"open\nstill open\n\"\"\"\ntype Query {\n  hello: String\n}",
            editedLineRange: 0..<1,
            language: .graphql
        )
    }

    @Test("Protobuf highlights keywords, scalar and message types, field numbers, strings, and comments")
    func protobufGrammar() {
        let source = """
        syntax = "proto3";
        package harbor.invoices.v1;
        import "google/protobuf/timestamp.proto";
        message Invoice {
          string id = 1;
          repeated LineItem items = 2;
          map<string, int64> totals = 3;
          optional InvoiceStatus status = 4;
        }
        // comment
        /* multi
           comment */
        enum InvoiceStatus {
          INVOICE_STATUS_UNSPECIFIED = 0;
          INVOICE_STATUS_PAID = 1;
        }
        service InvoiceService {
          rpc GetInvoice(GetInvoiceRequest) returns (Invoice);
        }
        """
        expectRoundTrip(source, .protobuf)
        let all = tokens(source, .protobuf)
        #expect(all.contains { $0.kind == .keyword && $0.text == "syntax" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "package" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "import" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "message" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "repeated" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "map" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "optional" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "enum" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "service" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "rpc" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "returns" })
        #expect(all.contains { $0.kind == .type && $0.text == "string" })
        #expect(all.contains { $0.kind == .type && $0.text == "int64" })
        #expect(all.contains { $0.kind == .type && $0.text == "LineItem" })
        #expect(all.contains { $0.kind == .type && $0.text == "InvoiceStatus" })
        #expect(all.contains { $0.kind == .type && $0.text == "Invoice" })
        #expect(all.contains { $0.kind == .type && $0.text == "GetInvoiceRequest" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"proto3\"" })
        #expect(all.contains { $0.kind == .number && $0.text == "2" })
        #expect(all.contains { $0.kind == .comment && $0.text == "// comment" })
        #expect(all.contains { $0.kind == .comment && $0.text == "/* multi" })
        #expect(all.contains { $0.kind == .comment && $0.text.contains("comment */") })

        let unfinished = tokens("message Invoice {", .protobuf)
        #expect(unfinished.contains { $0.kind == .keyword && $0.text == "message" })
        #expect(unfinished.contains { $0.kind == .type && $0.text == "Invoice" })
        expectIncrementalMatchesFull(
            old: "message A {\n  string id = 1;\n}",
            new: "message A {\n  /* open\n  string id = 1;\n}",
            editedLineRange: 1..<2,
            language: .protobuf
        )
    }

    // MARK: - #89 Shell, Dockerfile, Patch

    @Test("Shell highlights shebangs, comments, strings, variables, keywords/flow, and flags")
    func shellGrammar() {
        let source = """
        #!/usr/bin/env bash
        # build
        set -euo pipefail
        export APP_ENV="production"
        if [ -f "$CONFIG" ]; then
          echo "hello ${USER}" --locked-mode
        else
          return 1
        fi
        value=foo#notcomment
        echo $# $VAR ${OTHER}
        """
        expectRoundTrip(source, .shell)
        let lines = Tokenizer.tokenize(text: source, language: .shell)
        let all = lines.flatMap(\.tokens)
        #expect(lines[0].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[1].tokens.allSatisfy { $0.kind == .comment })
        #expect(all.contains { $0.kind == .keyword && $0.text == "set" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "export" })
        #expect(all.contains { $0.kind == .keyword && $0.text == "echo" })
        #expect(all.contains { $0.kind == .flow && $0.text == "if" })
        #expect(all.contains { $0.kind == .flow && $0.text == "then" })
        #expect(all.contains { $0.kind == .flow && $0.text == "else" })
        #expect(all.contains { $0.kind == .flow && $0.text == "fi" })
        #expect(all.contains { $0.kind == .flow && $0.text == "return" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"production\"" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"$CONFIG\"" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"hello ${USER}\"" })
        #expect(all.contains { $0.kind == .constant && $0.text == "--locked-mode" })
        #expect(all.contains { $0.kind == .number && $0.text == "1" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "$#" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "$VAR" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "${OTHER}" })
        #expect(!all.contains { $0.kind == .comment && $0.text.contains("notcomment") })
    }

    @Test("Dockerfile highlights leading instructions, arguments, strings, variables, and comments")
    func dockerfileGrammar() {
        let source = """
        # syntax=docker/dockerfile:1
        FROM node:20 AS build
        WORKDIR /app
        COPY package.json ./
        RUN npm ci --production
        ENV APP_ENV=${APP_ENV:-prod}
        CMD ["node", "server.js"]
        """
        expectRoundTrip(source, .dockerfile)
        let lines = Tokenizer.tokenize(text: source, language: .dockerfile)
        let all = lines.flatMap(\.tokens)
        #expect(lines[0].tokens.allSatisfy { $0.kind == .comment })
        #expect(lines[1].tokens.contains { $0.kind == .keyword && $0.text == "FROM" })
        #expect(lines[1].tokens.contains { $0.kind == .keyword && $0.text == "AS" })
        #expect(lines[2].tokens.contains { $0.kind == .keyword && $0.text == "WORKDIR" })
        #expect(lines[3].tokens.contains { $0.kind == .keyword && $0.text == "COPY" })
        #expect(lines[4].tokens.contains { $0.kind == .keyword && $0.text == "RUN" })
        #expect(lines[5].tokens.contains { $0.kind == .keyword && $0.text == "ENV" })
        #expect(lines[6].tokens.contains { $0.kind == .keyword && $0.text == "CMD" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"node\"" })
        #expect(all.contains { $0.kind == .string && $0.text == "\"server.js\"" })
        #expect(all.contains { $0.kind == .symbol && $0.text == "${APP_ENV:-prod}" })

        let lower = tokens("from alpine", .dockerfile)
        #expect(lower.contains { $0.kind == .keyword && $0.text == "from" })
        #expect(Tokenizer.Language(fileName: "Dockerfile.prod") == .dockerfile)
        #expect(Tokenizer.Language(fileName: "api.Dockerfile") == .dockerfile)
        #expect(Tokenizer.tokenize(text: "FROM node:20", fileName: "Dockerfile.prod").first?.tokens.contains {
            $0.kind == .keyword && $0.text == "FROM"
        } == true)
        #expect(Tokenizer.tokenize(text: "FROM node:20", fileName: "api.Dockerfile").first?.tokens.contains {
            $0.kind == .keyword && $0.text == "FROM"
        } == true)
    }

    @Test("Patch highlights headers, added/removed lines, and line highlight kinds")
    func patchGrammar() {
        let source = """
        diff --git a/a.txt b/a.txt
        index 1111111..2222222 100644
        --- a/a.txt
        +++ b/a.txt
        @@ -1,2 +1,2 @@
         context
        -old value
        +new value
        """
        expectRoundTrip(source, .patch)
        let lines = Tokenizer.tokenize(text: source, language: .patch)
        #expect(lines[0].tokens == [SyntaxToken("diff --git a/a.txt b/a.txt", .diffHeader)])
        #expect(lines[1].tokens == [SyntaxToken("index 1111111..2222222 100644", .diffHeader)])
        #expect(lines[2].tokens == [SyntaxToken("--- a/a.txt", .diffHeader)])
        #expect(lines[3].tokens == [SyntaxToken("+++ b/a.txt", .diffHeader)])
        #expect(lines[4].tokens == [SyntaxToken("@@ -1,2 +1,2 @@", .diffHeader)])
        #expect(lines[5].tokens.allSatisfy { $0.kind == .plain })
        #expect(lines[6].tokens == [SyntaxToken("-old value", .diffRemoved)])
        #expect(lines[7].tokens == [SyntaxToken("+new value", .diffAdded)])
        #expect(lines[0].highlightKind == .none)
        #expect(lines[4].highlightKind == .none)
        #expect(lines[5].highlightKind == .none)
        #expect(lines[6].highlightKind == .diffRemoved)
        #expect(lines[7].highlightKind == .diffAdded)
    }
}

@Suite("Companion grammar settings (milestone 15, #84–#89)")
struct CompanionGrammarSettingsTests {
    @Test("Companion grammar groups expose the eight Pencil groups, metadata, and defaults")
    func grammarGroupMetadata() {
        #expect(CompanionGrammarGroup.allCases == [
            .xmlRazor,
            .html,
            .css,
            .javascript,
            .typescript,
            .configData,
            .dataQueries,
            .shellContainerPatch,
        ])
        #expect(CompanionGrammarGroup.xmlRazor.displayName == "XML & Razor")
        #expect(CompanionGrammarGroup.html.displayName == "HTML")
        #expect(CompanionGrammarGroup.css.displayName == "CSS")
        #expect(CompanionGrammarGroup.javascript.displayName == "JavaScript")
        #expect(CompanionGrammarGroup.typescript.displayName == "TypeScript")
        #expect(CompanionGrammarGroup.configData.displayName == "JSON, JSONC, YAML & TOML")
        #expect(CompanionGrammarGroup.dataQueries.displayName == "Data and queries")
        #expect(CompanionGrammarGroup.shellContainerPatch.displayName == "Shell, Dockerfile & Patch")

        #expect(CompanionGrammarGroup.xmlRazor.fileTypesSummary == ".xml, .xaml, .razor, .cshtml")
        #expect(CompanionGrammarGroup.html.fileTypesSummary == ".html, .htm")
        #expect(CompanionGrammarGroup.css.fileTypesSummary == ".css, .scss, .less")
        #expect(CompanionGrammarGroup.javascript.fileTypesSummary == ".js, .mjs, .jsx")
        #expect(CompanionGrammarGroup.typescript.fileTypesSummary == ".ts, .tsx")
        #expect(CompanionGrammarGroup.configData.fileTypesSummary == ".json, .jsonc, .yaml, .yml, .toml")
        #expect(CompanionGrammarGroup.dataQueries.fileTypesSummary == ".sql, .graphql, .gql, .proto")
        #expect(CompanionGrammarGroup.shellContainerPatch.fileTypesSummary == ".sh, .bash, Dockerfile, .patch, .diff")

        #expect(CompanionGrammarGroup.xmlRazor.tileHex == "#914279")
        #expect(CompanionGrammarGroup.html.tileHex == "#C2672A")
        #expect(CompanionGrammarGroup.css.tileHex == "#2A7F9E")
        #expect(CompanionGrammarGroup.javascript.tileHex == "#A88200")
        #expect(CompanionGrammarGroup.typescript.tileHex == "#3178C6")
        #expect(CompanionGrammarGroup.configData.tileHex == "#435D73")
        #expect(CompanionGrammarGroup.dataQueries.tileHex == "#6843A5")
        #expect(CompanionGrammarGroup.shellContainerPatch.tileHex == "#5B6B3C")

        #expect(CompanionGrammarGroup.allCases.allSatisfy { $0.defaultEnabled })
        #expect(CompanionGrammarGroup.allCases.allSatisfy { !$0.iconName.isEmpty })
        #expect(CompanionGrammarGroup.html.storageKey == "companionGrammar.html.enabled")
        #expect(CompanionGrammarGroup.shellContainerPatch.storageKey == "companionGrammar.shellContainerPatch.enabled")
        #expect(CompanionGrammarGroup.html.id == CompanionGrammarGroup.html.rawValue)
    }

    @Test("Document languages map to their companion grammar group")
    func documentLanguageMapping() {
        #expect(DocumentLanguage.xml.companionGrammarGroup == .xmlRazor)
        #expect(DocumentLanguage.msbuild.companionGrammarGroup == .xmlRazor)
        #expect(DocumentLanguage.razor.companionGrammarGroup == .xmlRazor)
        #expect(DocumentLanguage.html.companionGrammarGroup == .html)
        #expect(DocumentLanguage.css.companionGrammarGroup == .css)
        #expect(DocumentLanguage.javascript.companionGrammarGroup == .javascript)
        #expect(DocumentLanguage.jsx.companionGrammarGroup == .javascript)
        #expect(DocumentLanguage.typescript.companionGrammarGroup == .typescript)
        #expect(DocumentLanguage.tsx.companionGrammarGroup == .typescript)
        #expect(DocumentLanguage.json.companionGrammarGroup == .configData)
        #expect(DocumentLanguage.jsonc.companionGrammarGroup == .configData)
        #expect(DocumentLanguage.yaml.companionGrammarGroup == .configData)
        #expect(DocumentLanguage.toml.companionGrammarGroup == .configData)
        #expect(DocumentLanguage.sql.companionGrammarGroup == .dataQueries)
        #expect(DocumentLanguage.graphql.companionGrammarGroup == .dataQueries)
        #expect(DocumentLanguage.protobuf.companionGrammarGroup == .dataQueries)
        #expect(DocumentLanguage.shell.companionGrammarGroup == .shellContainerPatch)
        #expect(DocumentLanguage.dockerfile.companionGrammarGroup == .shellContainerPatch)
        #expect(DocumentLanguage.patch.companionGrammarGroup == .shellContainerPatch)
        #expect(DocumentLanguage.csharp.companionGrammarGroup == nil)
        #expect(DocumentLanguage.markdown.companionGrammarGroup == nil)
        #expect(DocumentLanguage.plainText.companionGrammarGroup == nil)

        let state = CompanionGrammarState(enabled: [.html, .css])
        #expect(state.effectiveLanguage(for: .html) == .html)
        #expect(state.effectiveLanguage(for: .javascript) == .plainText)
        #expect(state.effectiveLanguage(for: .csharp) == .csharp)
    }

    @Test("Preferences store persists per grammar, falls back to plain text, and stays independent of Roslyn plugins")
    @MainActor
    func preferencesStore() {
        let suiteName = "companion-grammar-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = CompanionGrammarPreferencesStore(defaults: defaults)
        #expect(store.isEnabled(.html))
        #expect(store.isEnabled(.typescript))
        #expect(store.effectiveLanguage(for: .html) == .html)
        #expect(store.effectiveLanguage(for: .tsx) == .tsx)
        #expect(store.state.enabled == Set(CompanionGrammarGroup.allCases))

        var changed: [CompanionGrammarGroup] = []
        store.onChange = { changed.append($0) }
        store.setEnabled(false, for: .html)
        #expect(!store.isEnabled(.html))
        #expect(store.isEnabled(.css))
        #expect(store.effectiveLanguage(for: .html) == .plainText)
        #expect(defaults.object(forKey: "companionGrammar.html.enabled") as? Bool == false)
        #expect(changed == [.html])

        // Roslyn language plugins are stored under a separate key namespace.
        let pluginStore = LanguagePluginPreferencesStore(defaults: defaults)
        pluginStore.setEnabled(false, for: .typescript)
        #expect(store.isEnabled(.typescript))
        #expect(pluginStore.isEnabled(.typescript) == false)
        store.setEnabled(false, for: .typescript)
        #expect(pluginStore.isEnabled(.typescript) == false)
        #expect(defaults.object(forKey: "languagePlugin.typescript.enabled") as? Bool == false)
        #expect(defaults.object(forKey: "companionGrammar.typescript.enabled") as? Bool == false)

        // External defaults writes refresh through the explicit hook.
        defaults.set(false, forKey: CompanionGrammarGroup.css.storageKey)
        store.refreshFromDefaults()
        #expect(!store.isEnabled(.css))
        #expect(store.effectiveLanguage(for: .css) == .plainText)
        // Damaged (non-Boolean) values fall back to the documented default (on).
        defaults.set("yes", forKey: CompanionGrammarGroup.configData.storageKey)
        store.refreshFromDefaults()
        #expect(store.isEnabled(.configData))

        store.resetToDefault(.html)
        #expect(store.isEnabled(.html))
        #expect(defaults.object(forKey: CompanionGrammarGroup.html.storageKey) == nil)

        store.resetToDefaults()
        #expect(store.state.enabled == Set(CompanionGrammarGroup.allCases))
        #expect(defaults.object(forKey: CompanionGrammarGroup.css.storageKey) == nil)
        #expect(defaults.object(forKey: CompanionGrammarGroup.typescript.storageKey) == nil)
    }
}
