import Foundation
@testable import MinkFeatures
import Testing

@Suite("Quick Info controller (#71)")
@MainActor
struct QuickInfoControllerTests {
    private let methodText = "var total = Order.Total(discount);"
    private let propertyText = "var subtotal = Order.Subtotal;"

    @Test("Pointer hover resolves the symbol under the pointer and presents its Quick Info")
    func hoverPresentsAnchoredInfo() async throws {
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)

        controller.pointerDidHover(characterOffset: total.location, document: document)
        await service.waitForHoverRequests(1)
        await waitUntil { controller.isPresented }

        #expect(controller.presentation?.anchor == SymbolAnchor(symbol: "Total", range: total))
        #expect(controller.anchor == SymbolAnchor(symbol: "Total", range: total))
        #expect(controller.symbolRange == total)
        #expect(controller.info?.signature == "decimal Order.Total(decimal discount)")
        #expect(controller.info?.sourceFooterText == "Harbor.Api.Models · Order.cs:19")

        let request = try #require(await service.hoverRequests.first)
        #expect(request.line == 0)
        #expect(request.character == total.location)
        #expect(request.document.text == methodText)
    }

    @Test("Property Quick Info shows accessors and a source footer without method sections")
    func propertyQuickInfoShape() async throws {
        let service = ControllableLspService(hoverResult: MockLspService.propertyQuickInfo)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(propertyText)
        let subtotal = utf16Range(of: "Subtotal", in: propertyText)

        controller.pointerDidHover(characterOffset: subtotal.location, document: document)
        await service.waitForHoverRequests(1)
        await waitUntil { controller.isPresented }

        let info = try #require(controller.info)
        #expect(info.kind == .property)
        #expect(info.signature == "decimal Order.Subtotal { get; init; }")
        #expect(info.signature.contains("{ get; init; }"))
        #expect(info.documentation == "The order amount before discounts and tax.")
        #expect(!info.hasMethodSections)
        #expect(info.sourceFooterText == "Harbor.Api.Models · Order.cs:11")
        #expect(controller.presentation?.anchor.range == subtotal)
    }

    @Test("Moving to another symbol cancels the first request and ignores its delayed response")
    func delayedResponseNeverCoversAnotherSymbol() async throws {
        let service = ControllableLspService(holdsResponses: true)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let bothText = "var total = Order.Total(discount) + Order.Subtotal;"
        let document = makeLspDocument(bothText)
        let total = utf16Range(of: "Total", in: bothText)
        let subtotal = utf16Range(of: "Subtotal", in: bothText)

        controller.pointerDidHover(characterOffset: total.location, document: document)
        await service.waitForHoverRequests(1)
        await service.waitForPendingHovers(1)

        controller.pointerDidHover(characterOffset: subtotal.location, document: document)
        await service.waitForHoverRequests(2)
        await service.waitForCancellations(1)
        #expect(controller.anchor == SymbolAnchor(symbol: "Subtotal", range: subtotal))
        #expect(!controller.isPresented)

        // The response for Total arrives late; it must not be shown for Subtotal.
        await service.resumeHover(at: 0, with: MockLspService.methodQuickInfo)
        await Task.yield()
        #expect(!controller.isPresented)
        #expect(controller.anchor == SymbolAnchor(symbol: "Subtotal", range: subtotal))

        // The current request for Subtotal presents anchored to Subtotal.
        await service.resumeHover(at: 0, with: MockLspService.propertyQuickInfo)
        await waitUntil { controller.isPresented }
        #expect(controller.info?.kind == .property)
        #expect(controller.presentation?.anchor == SymbolAnchor(symbol: "Subtotal", range: subtotal))
    }

    @Test("Moving to an unrelated position clears the popover and cancels pending work")
    func unrelatedPositionClears() async {
        let service = ControllableLspService(holdsResponses: true)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)
        let spaceOffset = utf16Offset(of: " = ", in: methodText)

        controller.pointerDidHover(characterOffset: total.location, document: document)
        await service.waitForHoverRequests(1)

        controller.pointerDidHover(characterOffset: spaceOffset, document: document)
        #expect(!controller.isPresented)
        #expect(controller.anchor == nil)
        #expect(controller.symbolRange == nil)
        await service.waitForCancellations(1)

        // A presented popover also clears when the pointer leaves.
        await service.resumeHover(at: 0, with: MockLspService.methodQuickInfo)
        await Task.yield()
        #expect(!controller.isPresented)

        let immediate = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let presented = QuickInfoController(service: immediate, hoverDebounce: .zero)
        presented.pointerDidHover(characterOffset: total.location, document: document)
        await waitUntil { presented.isPresented }
        presented.pointerDidHover(characterOffset: nil, document: document)
        #expect(!presented.isPresented)
    }

    @Test("Escape dismissal and text edits clear Quick Info")
    func dismissAndTextChangeClear() async {
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)

        controller.pointerDidHover(characterOffset: total.location, document: document)
        await waitUntil { controller.isPresented }
        controller.dismiss()
        #expect(!controller.isPresented)
        #expect(controller.info == nil)
        #expect(controller.anchor == nil)

        controller.pointerDidHover(characterOffset: total.location, document: document)
        await waitUntil { controller.isPresented }
        controller.textDidChange()
        #expect(!controller.isPresented)
    }

    @Test("Caret movement within the same symbol keeps Quick Info; moving away clears it")
    func caretMovementClearsUnrelated() async {
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)

        controller.requestAtCaret(
            caretUTF16Location: total.end,
            document: document
        )
        await service.waitForHoverRequests(1)
        await waitUntil { controller.isPresented }
        #expect(controller.anchor == SymbolAnchor(symbol: "Total", range: total))

        controller.caretDidMove(
            toUTF16Location: total.location + 2,
            document: document
        )
        #expect(controller.isPresented)

        controller.caretDidMove(
            toUTF16Location: 0,
            document: document
        )
        #expect(!controller.isPresented)
    }

    @Test("Keyboard Quick Info resolves the identifier at the caret immediately")
    func keyboardShortcutRequestsAtCaret() async throws {
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let controller = QuickInfoController(service: service, hoverDebounce: .milliseconds(500))
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)

        controller.requestAtCaret(caretUTF16Location: total.end, document: document)
        await service.waitForHoverRequests(1)
        await waitUntil { controller.isPresented }
        let request = try #require(await service.hoverRequests.first)
        #expect(request.line == 0)
        #expect(request.character == total.location)
    }

    @Test("Repeated hover on the same symbol does not re-request")
    func sameSymbolReusesRequest() async {
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)

        controller.pointerDidHover(characterOffset: total.location, document: document)
        await waitUntil { controller.isPresented }
        controller.pointerDidHover(characterOffset: total.location + 1, document: document)
        await Task.yield()
        #expect(await service.hoverRequests.count == 1)
        #expect(controller.isPresented)
    }

    @Test("A delayed hover response is ignored after the document text changes")
    func documentChangeInvalidatesDelayedResponse() async {
        let service = ControllableLspService(holdsResponses: true)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)

        controller.pointerDidHover(characterOffset: total.location, document: document)
        await service.waitForHoverRequests(1)
        await service.waitForPendingHovers(1)
        controller.textDidChange()
        await service.waitForCancellations(1)

        await service.resumeHover(at: 0, with: MockLspService.methodQuickInfo)
        await Task.yield()
        #expect(!controller.isPresented)
        #expect(controller.anchor == nil)
    }

    @Test("Anchor rect is stored for popover placement")
    func anchorRectUpdates() async {
        let service = ControllableLspService(hoverResult: MockLspService.methodQuickInfo)
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        let document = makeLspDocument(methodText)
        let total = utf16Range(of: "Total", in: methodText)

        controller.updateAnchorRect(CGRect(x: 10, y: 20, width: 45, height: 18))
        controller.pointerDidHover(characterOffset: total.location, document: document)
        await waitUntil { controller.isPresented }
        #expect(controller.anchorRect == CGRect(x: 10, y: 20, width: 45, height: 18))
    }

    @Test("CSS and HTML hover resolve full hyphenated identifiers while C# stops at minus")
    func hyphenatedLanguageAnchors() async throws {
        let cssText = "background-color: var(--brand);"
        let cssDoc = makeLspDocument(cssText, uri: "file:///app.css", languageId: "css")
        let bgRange = utf16Range(of: "background-color", in: cssText)
        let brandRange = utf16Range(of: "--brand", in: cssText)
        let bgHyphen = utf16Offset(of: "-", in: cssText)
        let colorOffset = utf16Offset(of: "color", in: cssText)
        let brandHyphen = utf16Offset(of: "--brand", in: cssText)

        let service = ControllableLspService(hoverResult: QuickInfo(signature: "background-color", kind: .other))
        let controller = QuickInfoController(service: service, hoverDebounce: .zero)
        controller.pointerDidHover(characterOffset: bgHyphen, document: cssDoc)
        await waitUntil { controller.isPresented }
        #expect(controller.anchor == SymbolAnchor(symbol: "background-color", range: bgRange))

        controller.pointerDidHover(characterOffset: colorOffset, document: cssDoc)
        #expect(controller.anchor == SymbolAnchor(symbol: "background-color", range: bgRange))

        controller.pointerDidHover(characterOffset: brandHyphen, document: cssDoc)
        await waitUntil { controller.anchor == SymbolAnchor(symbol: "--brand", range: brandRange) && controller.isPresented }
        #expect(controller.anchor == SymbolAnchor(symbol: "--brand", range: brandRange))

        let htmlText = "<div aria-label=\"menu\">"
        let htmlDoc = makeLspDocument(htmlText, uri: "file:///index.html", languageId: "html")
        let ariaRange = utf16Range(of: "aria-label", in: htmlText)
        let ariaHyphen = utf16Offset(of: "-", in: htmlText)
        controller.pointerDidHover(characterOffset: ariaHyphen, document: htmlDoc)
        await waitUntil { controller.anchor == SymbolAnchor(symbol: "aria-label", range: ariaRange) && controller.isPresented }
        #expect(controller.anchor == SymbolAnchor(symbol: "aria-label", range: ariaRange))

        let csharpText = "var x = a-b;"
        let csharpDoc = makeLspDocument(csharpText)
        let aRange = UTF16Range(location: utf16Offset(of: "a-b", in: csharpText), length: 1)
        let minusOffset = utf16Offset(of: "-", in: csharpText)
        #expect(SymbolAnchorResolver.anchor(containingUTF16Offset: minusOffset, in: csharpText) == nil)
        #expect(SymbolAnchorResolver.anchor(containingUTF16Offset: aRange.location, in: csharpText) == SymbolAnchor(symbol: "a", range: aRange))
        _ = csharpDoc
    }
}
