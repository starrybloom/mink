import Foundation
@testable import MinkFeatures
import Testing

@Suite("Roslyn hover markdown parser (#71)")
struct RoslynHoverParserTests {

    private let methodMarkdown = """
    ```csharp
    decimal Order.Total(decimal discount)
    ```
    Calculates the order total after a discount.

    #### Parameters
    - `decimal discount` — Amount to subtract from the subtotal.

    #### Returns
    The discounted amount before tax.

    #### Exceptions
    - `ArgumentOutOfRangeException` — The discount is negative or exceeds the subtotal.
    """

    private let propertyMarkdown = """
    ```csharp
    decimal Order.Subtotal { get; init; }
    ```
    The order amount before discounts and tax.
    """

    @Test("A method hover recovers signature, summary, parameters, returns and exceptions")
    func parsesMethodHover() throws {
        let info = try #require(
            RoslynHoverParser.parse(
                contents: methodMarkdown,
                documentURI: "file:///work/Harbor.Api/Models/Order.cs",
                rangeStartLine: 18
            )
        )

        #expect(info.kind == .method)
        #expect(info.signature == "decimal Order.Total(decimal discount)")
        #expect(info.documentation == "Calculates the order total after a discount.")
        #expect(info.parameters == [
            QuickInfo.Parameter(name: "discount", documentation: "Amount to subtract from the subtotal."),
        ])
        #expect(info.returns == "The discounted amount before tax.")
        #expect(info.exceptions == [
            QuickInfo.ExceptionInfo(
                type: "ArgumentOutOfRangeException",
                condition: "The discount is negative or exceeds the subtotal."
            ),
        ])
        #expect(info.sourceLocation == QuickInfo.SourceLocation(namespace: "", fileName: "Order.cs", line: 19))
    }

    @Test("A property hover has no method sections and is typed as a property")
    func parsesPropertyHover() throws {
        let info = try #require(
            RoslynHoverParser.parse(
                contents: propertyMarkdown,
                documentURI: "file:///work/Harbor.Api/Models/Order.cs",
                rangeStartLine: 10
            )
        )

        #expect(info.kind == .property)
        #expect(info.signature == "decimal Order.Subtotal { get; init; }")
        #expect(info.documentation == "The order amount before discounts and tax.")
        #expect(info.parameters.isEmpty)
        #expect(info.returns == nil)
        #expect(info.exceptions.isEmpty)
        #expect(info.sourceLocation?.line == 11)
    }

    @Test("A multi-line signature is joined onto one line")
    func joinsMultiLineSignature() throws {
        let markdown = """
        ```csharp
        decimal Order.Total(
            decimal discount,
            bool includeTax)
        ```
        Summary text.
        """
        let info = try #require(
            RoslynHoverParser.parse(contents: markdown, documentURI: "file:///Order.cs", rangeStartLine: 0)
        )
        #expect(info.signature == "decimal Order.Total( decimal discount, bool includeTax)")
    }

    @Test("A section summary heading is used when the body is empty before it")
    func prefersSummaryHeading() throws {
        let markdown = """
        ```csharp
        void Run()
        ```

        #### Summary
        Runs the task.
        """
        let info = try #require(
            RoslynHoverParser.parse(contents: markdown, documentURI: "file:///Order.cs", rangeStartLine: 0)
        )
        #expect(info.documentation == "Runs the task.")
    }

    @Test("A payload without a signature is rejected")
    func rejectsMissingSignature() {
        #expect(
            RoslynHoverParser.parse(
                contents: "No code block here.",
                documentURI: "file:///Order.cs",
                rangeStartLine: 0
            ) == nil
        )
    }

    @Test("An empty payload is rejected")
    func rejectsEmpty() {
        #expect(
            RoslynHoverParser.parse(contents: "", documentURI: "file:///Order.cs", rangeStartLine: nil) == nil
        )
    }

    @Test("Missing sections parse to empty collections")
    func toleratesMissingSections() throws {
        let markdown = """
        ```csharp
        int Count()
        ```
        The number of items.
        """
        let info = try #require(
            RoslynHoverParser.parse(contents: markdown, documentURI: "file:///Order.cs", rangeStartLine: nil)
        )
        #expect(info.parameters.isEmpty)
        #expect(info.returns == nil)
        #expect(info.exceptions.isEmpty)
        #expect(info.sourceLocation == nil)
    }

    @Test("Markdown escapes disappear from prose but literal paths and code survive")
    func escapedPunctuation() throws {
        let contents = #"""
        ```csharp
        void Read(string path = @"C:\src")
        ```
        Reads \(optional\) files from `C:\src`\. See System\.IO\.
        #### Parameters
        - `string path` — File\-system path\.
        #### Returns
        A \[result\]\.
        """#
        let info = try #require(RoslynHoverParser.parse(contents: contents, documentURI: "", rangeStartLine: nil))
        #expect(info.signature == #"void Read(string path = @"C:\src")"#)
        #expect(info.documentation == #"Reads (optional) files from C:\src. See System.IO."#)
        #expect(info.parameters.first?.documentation == "File-system path.")
        #expect(info.returns == "A [result].")
    }
}
