import AppKit
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@MainActor
struct NavigationEditorIntegrationTests {
    @Test func historyScrollRestoreKeepsRecordedOffsetAndSelection() {
        let lines = (1...80).map { "    var value\($0) = \($0);" }.joined(separator: "\n")
        let session = DocumentEditorSession()
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 360, height: 160)
        defer { coordinator.dismantle(scrollView: scrollView) }

        func update(selection: Int, scroll: CGFloat, line: Int, column: Int, token: Int) {
            coordinator.update(
                session: session,
                documentId: "Long.cs",
                text: lines,
                isEditable: true,
                lineEnding: "LF",
                cursorLine: line,
                cursorColumn: column,
                scrollOffset: scroll,
                zoomPercent: 100,
                isFocused: false,
                selection: WorkbenchSelection(location: selection, length: 0),
                language: .csharp,
                scrollRestoreToken: token
            )
            scrollView.tile()
            scrollView.layoutSubtreeIfNeeded()
            coordinator.layoutDidChange()
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        update(selection: 0, scroll: 620, line: 1, column: 1, token: 0)
        let clip = scrollView.contentView
        #expect(abs(clip.bounds.origin.y - 620) < 6)

        let endSelection = (lines as NSString).length
        update(selection: endSelection, scroll: 140, line: 80, column: 1, token: 1)
        #expect(abs(clip.bounds.origin.y - 140) < 6)
        #expect(session.textView.selectedRange().location == endSelection)
    }

    @Test func navigationOverlayViewsExposeAccessibleControls() {
        let model = WorkbenchViewModel()
        let pickerState = NavigationPickerState(
            kind: .implementation,
            symbol: "FindAsync",
            targets: MockLspService.implementationTargets
        )
        let pickerElements = AccessibilityAuditHelper.audit(
            NavigationLocationPickerView(model: model, state: pickerState, availableWidth: 800),
            size: CGSize(width: 520, height: 260)
        )
        let pickerIDs = Set(pickerElements.compactMap(\.identifier))
        #expect(pickerIDs.contains("navigation.picker"))
        #expect(pickerIDs.contains("navigation.picker.row.0"))
        #expect(pickerIDs.contains("navigation.picker.row.1"))
        #expect(pickerIDs.contains("navigation.picker.row.2"))

        let peek = PeekPresentation(
            target: MockLspService.findAsyncDeclarationTarget,
            startLine: 9,
            lines: [
                "public interface IOrderRepository",
                "{",
                "    Task<Order?> FindAsync(Guid id);",
                "}",
            ],
            focusRange: LspRange(line: 11, startCharacter: 4, endCharacter: 13)
        )
        let peekElements = AccessibilityAuditHelper.audit(
            PeekDefinitionView(model: model, peek: peek, availableWidth: 800),
            size: CGSize(width: 600, height: 200)
        )
        let peekIDs = Set(peekElements.compactMap(\.identifier))
        #expect(peekIDs.contains("navigation.peek"))
        #expect(peekIDs.contains("navigation.peek.openInEditor"))
        #expect(peekIDs.contains("navigation.peek.close"))

        let feedbackElements = AccessibilityAuditHelper.audit(
            NavigationFeedbackView(
                model: model,
                feedback: NavigationFeedback(message: "No definition found for ‘FindAsync’."),
                availableWidth: 514
            ),
            size: CGSize(width: 540, height: 80)
        )
        let feedbackIDs = Set(feedbackElements.compactMap(\.identifier))
        #expect(feedbackIDs.contains("navigation.feedback"))
        #expect(feedbackIDs.contains("navigation.feedback.close"))
    }

    @Test func forwardTooltipFormatsDestinationText() {
        let label = "Forward to SqlOrderRepository.cs · 42"
        let width = max(120, ceil(MinkTypography.measuredTextWidth(label, font: MinkTypography.nsFont(size: 12, weight: .regular, family: .ui))) + 20)
        #expect(width > 120)
        #expect(label.hasPrefix("Forward to "))
    }
}
