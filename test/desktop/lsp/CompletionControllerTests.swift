import Foundation
@testable import MinkFeatures
import Testing

@Suite("Completion controller (#67–#69)")
@MainActor
struct CompletionControllerTests {
    private let orderText = "var total = Order."
    private let orderMemberLabels = [
        "Total", "Subtotal", "Id", "Equals", "GetHashCode", "GetType", "ToString",
    ]

    @Test("A member separator requests completions and exposes the receiver's members")
    func requestsMembersAfterSeparator() async throws {
        let service = ControllableLspService()
        let controller = CompletionController(service: service, debounce: .zero)
        let document = makeLspDocument(orderText)
        let caret = utf16Length(orderText)

        controller.update(document: document, caretUTF16Location: caret)
        await service.waitForCompletionRequests(1)
        await waitUntil { controller.isPresented }

        #expect(controller.receiver == "Order")
        #expect(controller.items.map(\.label) == orderMemberLabels)
        #expect(controller.selectedItem?.label == "Total")
        #expect(controller.selectedIndex == 0)
        #expect(controller.memberCountText == "7 members")
        #expect(controller.prefix == "")

        let request = try #require(await service.completionRequests.first)
        #expect(request.line == 0)
        #expect(request.character == caret)
        #expect(request.document.text == orderText)
    }

    @Test("Typing a prefix filters items without changing the receiver or re-requesting")
    func narrowingKeepsReceiver() async throws {
        let service = ControllableLspService()
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument(orderText), caretUTF16Location: utf16Length(orderText))
        await waitUntil { controller.isPresented }

        let narrowed = "var total = Order.To"
        controller.update(
            document: makeLspDocument(narrowed, version: 2),
            caretUTF16Location: utf16Length(narrowed)
        )
        #expect(controller.receiver == "Order")
        #expect(controller.prefix == "To")
        #expect(controller.items.map(\.label) == ["Total", "ToString"])
        #expect(controller.selectedItem?.label == "Total")
        #expect(controller.memberCountText == "2 members")
        #expect(await service.completionRequests.count == 1)

        let single = "var total = Order.Total"
        controller.update(
            document: makeLspDocument(single, version: 3),
            caretUTF16Location: utf16Length(single)
        )
        #expect(controller.receiver == "Order")
        #expect(controller.items.map(\.label) == ["Total"])
        #expect(controller.memberCountText == "1 member")
        #expect(await service.completionRequests.count == 1)
    }

    @Test("Filtering while a request is in flight narrows its eventual response")
    func filtersInFlightResponseByCurrentPrefix() async throws {
        let service = ControllableLspService(holdsResponses: true)
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument(orderText), caretUTF16Location: utf16Length(orderText))
        await service.waitForCompletionRequests(1)
        #expect(await service.pendingCompletionCount() == 1)

        let narrowed = "var total = Order.T"
        controller.update(
            document: makeLspDocument(narrowed, version: 2),
            caretUTF16Location: utf16Length(narrowed)
        )
        // No second request is made for the narrowed prefix while the first
        // request for the same receiver is still in flight.
        #expect(await service.completionRequests.count == 1)
        #expect(!controller.isPresented)

        await service.resumeCompletion()
        await waitUntil { controller.isPresented }
        #expect(controller.receiver == "Order")
        #expect(controller.items.map(\.label) == ["Total", "ToString"])
        #expect(controller.memberCountText == "2 members")
    }

    @Test("Arrow selection moves through filtered members and wraps")
    func selectionNavigation() async throws {
        let service = ControllableLspService()
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument(orderText), caretUTF16Location: utf16Length(orderText))
        await waitUntil { controller.isPresented }

        controller.moveSelectionDown()
        #expect(controller.selectedItem?.label == "Subtotal")
        controller.moveSelectionUp()
        #expect(controller.selectedItem?.label == "Total")
        controller.moveSelectionUp()
        #expect(controller.selectedItem?.label == "ToString")
        controller.moveSelectionDown()
        #expect(controller.selectedItem?.label == "Total")
    }

    @Test("Accepting replaces only the trailing prefix, preserves the receiver, and inserts once")
    func acceptPreservesReceiver() async throws {
        let service = ControllableLspService()
        let controller = CompletionController(service: service, debounce: .zero)
        let text = "var total = Order.To;"
        let caret = utf16Offset(of: "Order.To", in: text) + utf16Length("Order.To")
        controller.update(document: makeLspDocument(text), caretUTF16Location: caret)
        await waitUntil { controller.isPresented }
        #expect(controller.items.map(\.label) == ["Total", "ToString"])

        let acceptance = try #require(controller.accept())
        #expect(acceptance.resultingText == "var total = Order.Total;")
        #expect(acceptance.caretUTF16Location == utf16Length("var total = Order.Total"))
        #expect(acceptance.edits == [
            EditorTextEdit(
                range: UTF16Range(location: utf16Offset(of: "Order.To", in: text) + 6, length: 2),
                replacement: "Total"
            )
        ])
        #expect(!controller.isPresented)
        #expect(controller.selectedItem == nil)

        // Accepting a second time must not insert the member again.
        #expect(controller.accept() == nil)
    }

    @Test("Accepting with an empty prefix leaves the receiver completely intact")
    func acceptEmptyPrefix() async throws {
        let service = ControllableLspService()
        let controller = CompletionController(service: service, debounce: .zero)
        let text = "var total = Order.;"
        let caret = utf16Offset(of: "Order.", in: text) + utf16Length("Order.")
        controller.update(document: makeLspDocument(text), caretUTF16Location: caret)
        await waitUntil { controller.isPresented }

        controller.moveSelectionDown()
        let acceptance = try #require(controller.accept())
        #expect(acceptance.resultingText == "var total = Order.Subtotal;")
        #expect(acceptance.caretUTF16Location == utf16Length("var total = Order.Subtotal"))
        #expect(acceptance.edits.count == 1)
        #expect(acceptance.edits[0].range == UTF16Range(
            location: utf16Offset(of: "Order.", in: text) + 6,
            length: 0
        ))
        #expect(acceptance.edits[0].replacement == "Subtotal")
    }

    @Test("insertText overrides label and is not duplicated")
    func insertTextOverridesLabel() async throws {
        let item = CompletionItem(
            label: "Total",
            kind: .method,
            detail: "decimal",
            insertText: "Total(discount)"
        )
        let service = FixedCompletionLspService(items: [item])
        let controller = CompletionController(service: service, debounce: .zero)
        let text = "var total = Order."
        controller.update(document: makeLspDocument(text), caretUTF16Location: utf16Length(text))
        await waitUntil { controller.isPresented }

        let acceptance = try #require(controller.accept())
        #expect(acceptance.resultingText == "var total = Order.Total(discount)")
        #expect(acceptance.caretUTF16Location == utf16Length("var total = Order.Total(discount)"))
        #expect(acceptance.edits.count == 1)
    }

    @Test("Additional import edits are returned with the completion and adjust the caret")
    func additionalEditsCombined() async throws {
        let text = """
        using System;

        class C
        {
            void M()
            {
                var total = Order.To;
            }
        }
        """
        let caret = utf16Offset(of: "Order.To", in: text) + utf16Length("Order.To")
        let importEdit = TextEdit(
            range: LspRange(
                start: LspPosition(line: 0, character: 0),
                end: LspPosition(line: 0, character: 0)
            ),
            newText: "using System.Linq;\n"
        )
        var item = MockLspService.orderMembers[0]
        item = CompletionItem(
            label: item.label,
            kind: item.kind,
            detail: item.detail,
            documentation: item.documentation,
            insertText: item.insertText,
            replacementRange: item.replacementRange,
            additionalTextEdits: [importEdit]
        )
        let service = FixedCompletionLspService(items: [item])
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument(text), caretUTF16Location: caret)
        await waitUntil { controller.isPresented }

        let acceptance = try #require(controller.accept())
        let expected = "using System.Linq;\n" + text.replacingOccurrences(
            of: "Order.To;",
            with: "Order.Total;"
        )
        #expect(acceptance.resultingText == expected)
        #expect(acceptance.edits.count == 2)
        let completionEdit = try #require(acceptance.edits.first(where: { $0.replacement == "Total" }))
        #expect(completionEdit.range == UTF16Range(
            location: utf16Offset(of: "Order.To", in: text) + 6,
            length: 2
        ))
        let importRange = try #require(acceptance.edits.first(where: { $0.replacement == "using System.Linq;\n" }))
        #expect(importRange.range == UTF16Range(location: 0, length: 0))
        let resultRange = (expected as NSString).range(of: "Order.Total")
        #expect(acceptance.caretUTF16Location == resultRange.location + resultRange.length)
    }

    @Test("Dismissing cancels the request and leaves no acceptance")
    func dismissWithoutEditing() async throws {
        let service = ControllableLspService(holdsResponses: true)
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument(orderText), caretUTF16Location: utf16Length(orderText))
        await service.waitForCompletionRequests(1)

        controller.dismiss()
        #expect(!controller.isPresented)
        #expect(controller.accept() == nil)
        #expect(controller.receiver == "")
        await service.waitForCancellations(1)

        await service.resumeCompletion()
        await Task.yield()
        #expect(!controller.isPresented)
    }

    @Test("Moving the caret to an unrelated position cancels in-flight work and ignores late results")
    func cancellationOnCaretMove() async throws {
        let service = ControllableLspService(holdsResponses: true)
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument(orderText), caretUTF16Location: utf16Length(orderText))
        await service.waitForCompletionRequests(1)
        #expect(await service.pendingCompletionCount() == 1)

        let unrelated = "var total = 1;"
        controller.update(
            document: makeLspDocument(unrelated, version: 2),
            caretUTF16Location: utf16Length("var total = 1;")
        )
        #expect(!controller.isPresented)
        #expect(controller.receiver == "")
        await service.waitForCancellations(1)

        await service.resumeCompletion()
        await Task.yield()
        #expect(!controller.isPresented)
        #expect(controller.receiver == "")
    }

    @Test("A single letter requests suggestions at the start of a line or an expression")
    func firstCharacter() async throws {
        let service = FixedCompletionLspService(items: [CompletionItem(label: "Console", kind: .type)])
        for text in ["C", "    c", "return C", "new C"] {
            let controller = CompletionController(service: service, debounce: .zero)
            controller.update(document: makeLspDocument(text), caretUTF16Location: text.utf16.count)
            await waitUntil { controller.isPresented }
            #expect(controller.selectedItem?.label == "Console")
            #expect(controller.accept()?.resultingText == String(text.dropLast()) + "Console")
        }
    }

    @Test("Whitespace and numbers do not trigger suggestions")
    func nonIdentifiers() {
        let controller = CompletionController(service: MockLspService())
        for text in [" ", "123", "42;", "C "] {
            controller.update(document: makeLspDocument(text), caretUTF16Location: text.utf16.count)
            #expect(!controller.hasActiveSession)
        }
    }

    @Test("Results are bounded to the configured limit")
    func resultsAreBounded() async throws {
        let many = (0..<200).map { index in
            CompletionItem(label: "Member\(index)", kind: .method, detail: "void")
        }
        let controller = CompletionController(
            service: FixedCompletionLspService(items: many),
            maxResults: 50,
            debounce: .zero
        )
        controller.update(document: makeLspDocument(orderText), caretUTF16Location: utf16Length(orderText))
        await waitUntil { controller.isPresented }
        #expect(controller.items.count == 50)
        #expect(controller.items.first?.label == "Member0")
        #expect(controller.items.last?.label == "Member49")
    }

    @Test("Narrowing finds matches beyond the initial display limit")
    func narrowBeyondLimit() async {
        let controller = CompletionController(service: MockLspService(), maxResults: 1, debounce: .zero)
        controller.update(document: makeLspDocument("Order."), caretUTF16Location: 6)
        await waitUntil { controller.isPresented }
        controller.update(document: makeLspDocument("Order.Id"), caretUTF16Location: 8)
        #expect(controller.selectedItem?.label == "Id")
    }

    @Test("An overlapping import aborts the entire acceptance")
    func conflictingImport() async {
        let item = CompletionItem(label: "Total", kind: .method, additionalTextEdits: [
            TextEdit(range: LspRange(line: 0, startCharacter: 5, endCharacter: 8), newText: "using A;")
        ])
        let controller = CompletionController(service: FixedCompletionLspService(items: [item]), debounce: .zero)
        controller.update(document: makeLspDocument("Order.To"), caretUTF16Location: 8)
        await waitUntil { controller.isPresented }
        #expect(controller.accept() == nil)
    }
}

extension CompletionControllerTests {
    @Test("Narrow a large complete list while typing")
    func largeListTyping() async {
        let items = (0..<1000).map { CompletionItem(label: "Candidate\($0)", kind: .type) }
        let service = ControllableLspService(completionResult: items)
        let controller = CompletionController(service: service, debounce: .zero)
        var samples = [Double]()
        for run in 0..<5 {
            controller.dismiss()
            var text = ""
            for letter in "Candidate" {
                text.append(letter)
                let start = ContinuousClock.now
                controller.update(document: makeLspDocument(text, version: run * 10 + text.count), caretUTF16Location: text.count)
                while !controller.isPresented && start.duration(to: .now) < .seconds(2) { await Task.yield() }
                #expect(controller.isPresented)
                samples.append(Double(start.duration(to: .now).components.attoseconds) / 1e15)
            }
        }
        let count = await service.completionRequests.count
        samples.sort()
        print("Completion requests: \(count), median ms: \(samples[22]), p95 ms: \(samples[42])")
        #expect(count == 5)
    }
}

extension CompletionControllerTests {
    @Test("Rapid typing uses the latest revision, even when selection changes arrive first")
    func rapidStandaloneTyping() async throws {
        let service = ControllableLspService(
            completionResult: [CompletionItem(label: "Console", kind: .type)], holdsResponses: true
        )
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument("C", version: 1), caretUTF16Location: 1)
        controller.update(document: makeLspDocument("Co", version: 2), caretUTF16Location: 2)
        await service.waitForCompletionRequests(1)
        #expect(await service.completionRequests.first?.document.version == 2)
        await service.resumeCompletion(incomplete: true)
        await waitUntil { controller.isPresented }
        controller.update(document: makeLspDocument("Con", version: 3), caretUTF16Location: 3, typing: false)
        try #require(controller.hasActiveSession)
        await service.waitForCompletionRequests(2)
        #expect(await service.reasons == [.automatic, .incomplete])
        await service.resumeCompletion()
    }

    @Test("An incomplete reply refreshes against the current revision and retains a manual choice")
    func incompleteRefresh() async {
        let items = [
            CompletionItem(label: "ToString", kind: .method),
            CompletionItem(label: "Total", kind: .property, preselect: true)
        ]
        let service = ControllableLspService(completionResult: items, holdsResponses: true)
        let controller = CompletionController(service: service, debounce: .zero)
        controller.update(document: makeLspDocument("Order."), caretUTF16Location: 6)
        await service.waitForCompletionRequests(1)
        await service.resumeCompletion(incomplete: true)
        await waitUntil { controller.isPresented }
        #expect(controller.selectedIndex == 1)
        controller.select(index: 0)
        controller.update(document: makeLspDocument("Order.T", version: 2), caretUTF16Location: 7)
        await service.waitForCompletionRequests(2)
        #expect(await service.reasons == [.memberAccess, .incomplete])
        #expect(await service.completionRequests.last?.document.version == 2)
        await service.resumeCompletion(with: items.reversed())
        await waitUntil { controller.isPresented }
        #expect(controller.selectedItem?.label == "ToString")
        #expect(controller.selectedIndex == 1)
    }

    @Test("Expression receivers survive acceptance and filterText can differ from the label")
    func expressions() async {
        let service = FixedCompletionLspService(items: [
            CompletionItem(label: "Name", kind: .property, filterText: "DisplayName")
        ])
        for receiver in ["customer", "customer?", "GetCustomer()", "customers[0]", "Find(list[0])", "customer\n    ", "GetCustomer()\r\n    ?"] {
            let controller = CompletionController(service: service, debounce: .zero)
            let text = receiver + ".Di"
            controller.update(document: makeLspDocument(text), caretUTF16Location: text.utf16.count)
            await waitUntil { controller.isPresented }
            #expect(controller.accept()?.resultingText == receiver + ".Name")
        }
    }

    @Test("Provider results remain reachable past the initial window")
    func moreResults() async {
        var items = (0..<203).map { CompletionItem(label: "Candidate\($0)", kind: .type) }
        items.append(CompletionItem(label: "Console", kind: .type))
        let controller = CompletionController(service: FixedCompletionLspService(items: items), debounce: .zero)
        controller.update(document: makeLspDocument("C"), caretUTF16Location: 1)
        await waitUntil { controller.isPresented }
        for _ in 0..<203 { controller.moveSelectionDown() }
        #expect(controller.selectedItem?.label == "Console")
    }
}
