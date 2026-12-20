import AppKit
import CoreGraphics
import Foundation
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("Editor assistance popovers")
@MainActor
struct LspPopoverLayoutTests {
    // MARK: - Completion popover

    @Test("Completion popover matches the Pencil member-suggestions geometry")
    func completionLayoutMatchesPencil() throws {
        #expect(CompletionPopoverLayout.width == 214)
        #expect(CompletionPopoverLayout.cornerRadius == 7)
        #expect(CompletionPopoverLayout.popoverTextSize == 12)
        #expect(CompletionPopoverLayout.rowHeight == 22)
        #expect(CompletionPopoverLayout.selectedRowHeight == 21)
        #expect(CompletionPopoverLayout.headerDividerY == 25)
        #expect(CompletionPopoverLayout.firstRowY == 29)
        #expect(CompletionPopoverLayout.rowPitch == 22)
        #expect(CompletionPopoverLayout.height(forRowCount: 7) == 185)
        #expect(CompletionPopoverLayout.rowY(0) == 29)
        #expect(CompletionPopoverLayout.rowY(6) == 161)

        let items = MockLspService.orderMembers
        #expect(items.map(\.label) == [
            "Total", "Subtotal", "Id", "Equals", "GetHashCode", "GetType", "ToString",
        ])
        #expect(items.map(\.detail) == [
            "decimal", "decimal", "Guid", "bool", "int", "Type", "string",
        ])
        #expect(items[0].kind == .method)
        #expect(items[1].kind == .property)
        #expect(items[2].kind == .property)

        let view = CompletionPopoverView(
            receiver: "Order",
            items: items,
            selectedIndex: 0
        )
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        #expect(abs(size.width - 214) <= 1)
        #expect(abs(size.height - 185) <= 1)
    }

    @Test("Completion popover height follows the visible member count")
    func completionHeightScalesWithVisibleRows() {
        #expect(CompletionPopoverLayout.height(forRowCount: 1) == 53)
        #expect(CompletionPopoverLayout.height(forRowCount: 2) == 75)
        #expect(CompletionPopoverLayout.height(forRowCount: 9) == 229)
        // Beyond the visible cap the list scrolls inside the popover.
        #expect(CompletionPopoverView.size(itemCount: 50).height == 229)
        #expect(CompletionPopoverView.size(itemCount: 50).width == 214)
    }

    @Test("Long type names and namespaces expand the completion menu")
    func longTypeNames() {
        let item = CompletionItem(label: "StringComparison", kind: .type, detail: "System.Collections.Generic")
        let view = CompletionPopoverView(receiver: "new", items: [item], selectedIndex: 0)
        let size = NSHostingView(rootView: view).fittingSize
        #expect(size.width > 310)
        #expect(size.height == 53)

        let narrow = CompletionPopoverView.Metrics(
            receiver: "new", items: [item], maxRows: 9, viewport: CGSize(width: 270, height: 400)
        )
        #expect(narrow.size.width == 270)
        #expect(narrow.size.height > size.height)
        #expect(narrow.detailOffsets[0] > 0)
    }

    @Test("Quick Info grows for full summaries and long signatures")
    func longDocumentation() {
        let info = QuickInfo(
            signature: "class System.StringComparer",
            documentation: "Represents a string comparison operation that uses specific case and culture-based or ordinal comparison rules.",
            kind: .type
        )
        let size = NSHostingView(rootView: QuickInfoPopoverView(info: info)).fittingSize
        #expect(size.height > 53)
        let method = QuickInfo(signature: String(repeating: "VeryLongMethod", count: 8),
                               parameters: [.init(name: "cancellationToken", documentation: String(repeating: "detail ", count: 30))],
                               kind: .method)
        let methodSize = NSHostingView(rootView: QuickInfoPopoverView(info: method)).fittingSize
        #expect(methodSize.height > 130)
    }

    // MARK: - Quick Info popover

    @Test("Method Quick Info matches the Pencil method documentation geometry")
    func methodQuickInfoLayout() throws {
        let info = MockLspService.methodQuickInfo
        let layout = QuickInfoPopoverLayout.layout(for: info)
        #expect(QuickInfoPopoverLayout.signatureSize == 13)
        #expect(QuickInfoPopoverLayout.bodySize == 12)
        #expect(layout.width == 382)
        #expect(layout.height == 166)
        #expect(layout.dividerY == 140)
        #expect(layout.footerY == 146)
        #expect(layout.showsMethodSections)
        #expect(info.sourceFooterText == "Harbor.Api.Models · Order.cs:19")
        #expect(info.sourceLocation?.fileLabel == "Order.cs:19")
        #expect(info.hasMethodSections)

        let hosting = NSHostingView(rootView: QuickInfoPopoverView(info: info))
        let size = hosting.fittingSize
        #expect(abs(size.width - 382) <= 1)
        #expect(abs(size.height - 166) <= 1)
    }

    @Test("Property Quick Info shows only the accessors, summary and source footer")
    func propertyQuickInfoLayout() throws {
        let info = MockLspService.propertyQuickInfo
        let layout = QuickInfoPopoverLayout.layout(for: info)
        #expect(layout.width == 342)
        #expect(layout.height == 78)
        #expect(layout.dividerY == 52)
        #expect(layout.footerY == 58)
        #expect(!layout.showsMethodSections)
        #expect(!info.hasMethodSections)
        #expect(info.sourceFooterText == "Harbor.Api.Models · Order.cs:11")
        #expect(QuickInfoPopoverView.size(for: info) == CGSize(width: 342, height: 78))

        let hosting = NSHostingView(rootView: QuickInfoPopoverView(info: info))
        let size = hosting.fittingSize
        #expect(abs(size.width - 342) <= 1)
        #expect(abs(size.height - 78) <= 1)
    }

    @Test("A method without parameters, returns or exceptions omits empty sections")
    func methodWithoutSections() {
        let info = QuickInfo(
            signature: "void Order.Run()",
            documentation: "Runs the order.",
            sourceLocation: QuickInfo.SourceLocation(
                namespace: "Harbor.Api.Models",
                fileName: "Order.cs",
                line: 24
            ),
            kind: .method
        )
        let layout = QuickInfoPopoverLayout.layout(for: info)
        #expect(layout.width == 382)
        #expect(layout.height == 78)
        #expect(layout.dividerY == 52)
        #expect(layout.footerY == 58)
        #expect(!layout.showsMethodSections)

        let propertyWithStraySections = QuickInfo(
            signature: "decimal Order.Subtotal { get; init; }",
            documentation: "The order amount before discounts and tax.",
            parameters: [QuickInfo.Parameter(name: "unused")],
            returns: "Should not render",
            kind: .property
        )
        let propertyLayout = QuickInfoPopoverLayout.layout(for: propertyWithStraySections)
        #expect(!propertyLayout.showsMethodSections)
        #expect(propertyLayout.height == 53)
        #expect(propertyLayout.dividerY == nil)
        #expect(propertyLayout.footerY == nil)
    }

    // MARK: - Placement

    @Test("Popovers anchor above the caret and clamp inside the viewport")
    func placement() {
        let caret = CGRect(x: 100, y: 400, width: 2, height: 18)
        let size = CGSize(width: 214, height: 185)
        #expect(
            EditorPopoverPlacement.place(
                anchor: caret,
                size: size,
                in: CGSize(width: 800, height: 600)
            ) == CGPoint(x: 100, y: 207)
        )

        // No room above: flips below the anchor.
        let nearTop = CGRect(x: 100, y: 50, width: 2, height: 18)
        #expect(
            EditorPopoverPlacement.place(
                anchor: nearTop,
                size: size,
                in: CGSize(width: 800, height: 600)
            ) == CGPoint(x: 100, y: 76)
        )

        // Trailing overflow clamps to the viewport edge.
        let nearRight = CGRect(x: 750, y: 400, width: 2, height: 18)
        #expect(
            EditorPopoverPlacement.place(
                anchor: nearRight,
                size: size,
                in: CGSize(width: 800, height: 600)
            ) == CGPoint(x: 586, y: 207)
        )
    }

    @Test("Mock service resolves Order members and hover fixtures deterministically")
    func mockServiceFixtures() async throws {
        let service = MockLspService()
        let text = "var total = order."
        let members = try await service.completion(
            at: 0,
            character: utf16Length(text),
            in: makeLspDocument(text), reason: .memberAccess
        )
        #expect(members.items.map(\.label) == MockLspService.orderMembers.map(\.label))

        let orderText = "var total = Order.Total(discount);"
        let totalOffset = utf16Offset(of: "Total", in: orderText)
        let methodInfo = try await service.hover(
            at: 0,
            character: totalOffset,
            in: makeLspDocument(orderText)
        )
        #expect(methodInfo == MockLspService.methodQuickInfo)

        let propertyText = "var sub = Order.Subtotal;"
        let subtotalOffset = utf16Offset(of: "Subtotal", in: propertyText)
        let propertyInfo = try await service.hover(
            at: 0,
            character: subtotalOffset,
            in: makeLspDocument(propertyText)
        )
        #expect(propertyInfo == MockLspService.propertyQuickInfo)
    }
}
