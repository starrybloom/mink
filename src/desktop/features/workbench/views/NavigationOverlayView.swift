import AppKit
import MinkDesignSystem
import SwiftUI

/// Renders the navigation picker, peek preview and feedback toast inside an
/// active editor viewport, anchored to the caller's caret/selection (#72–#75, #77).
@MainActor
struct NavigationOverlayView: View {
    let model: WorkbenchViewModel
    let document: WorkbenchDocument

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                if let picker = model.navigationPicker {
                    let width = NavigationLocationPickerView.panelWidth(for: picker.kind, availableWidth: size.width)
                    let height = NavigationLocationPickerView.panelHeight(for: picker)
                    let origin = pickerOrigin(size: size, width: width, height: height)
                    NavigationLocationPickerView(model: model, state: picker, availableWidth: size.width)
                        .id(picker.id)
                        .offset(x: origin.x, y: origin.y)
                }
                if let peek = model.navigationPeek {
                    let width = max(280, min(PeekDefinitionView.panelWidth, size.width - 16))
                    let origin = peekOrigin(size: size, width: width)
                    PeekDefinitionView(model: model, peek: peek, availableWidth: size.width)
                        .id(peek.id)
                        .offset(x: origin.x, y: origin.y)
                }
                if let feedback = model.navigationFeedback {
                    let width = max(240, min(498, size.width - 16))
                    let origin = feedbackOrigin(size: size, width: width)
                    NavigationFeedbackView(
                        model: model,
                        feedback: feedback,
                        availableWidth: size.width
                    )
                    .offset(x: origin.x, y: origin.y)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    // MARK: - Anchors

    private var editorTextView: NativeDocumentTextView? {
        let session = model.editorSession(for: document.id)
        guard session.boundDocumentId == document.id else { return nil }
        return session.textView
    }

    private func selectionRect() -> CGRect? {
        guard let editor = editorTextView else { return nil }
        return viewportRect(for: editor.selectedRange(), in: editor)
    }

    private func lineStartRect() -> CGRect? {
        guard let editor = editorTextView else { return nil }
        let range = editor.selectedRange()
        let text = editor.string
        let starts = DocumentEditorText.lineStarts(in: text)
        guard !starts.isEmpty else { return nil }
        let line = DocumentEditorText.lineIndex(forUTF16Location: range.location, lineStarts: starts)
        let location = min(max(0, starts[min(line, starts.count - 1)]), (text as NSString).length)
        return viewportRect(for: NSRange(location: location, length: 0), in: editor)
    }

    private func viewportRect(for range: NSRange, in editor: NSTextView) -> CGRect? {
        guard let window = editor.window, let scroll = editor.enclosingScrollView else { return nil }
        let screen = editor.firstRect(forCharacterRange: range, actualRange: nil)
        let windowRect = window.convertFromScreen(screen)
        var local = scroll.convert(windowRect, from: nil)
        if !scroll.isFlipped {
            local.origin.y = scroll.bounds.height - local.maxY
        }
        return local
    }

    private func clampedOrigin(x: CGFloat, y: CGFloat, size: CGSize, width: CGFloat, height: CGFloat) -> CGPoint {
        let maxX = max(8, size.width - width - 8)
        let maxY = max(8, size.height - height - 8)
        return CGPoint(
            x: min(max(8, x), maxX),
            y: min(max(8, y), maxY)
        )
    }

    private func pickerOrigin(size: CGSize, width: CGFloat, height: CGFloat) -> CGPoint {
        guard let caret = selectionRect() else {
            return clampedOrigin(
                x: (size.width - width) / 2,
                y: 80,
                size: size,
                width: width,
                height: height
            )
        }
        let below = caret.maxY + 8
        let y = below + height <= size.height - 8 ? below : caret.minY - height - 8
        return clampedOrigin(x: caret.minX - 18, y: y, size: size, width: width, height: height)
    }

    private func peekOrigin(size: CGSize, width: CGFloat) -> CGPoint {
        let caret = selectionRect() ?? CGRect(x: 80, y: 80, width: 0, height: 21)
        let lineStart = lineStartRect() ?? caret
        let height = PeekDefinitionView.panelHeight
        let below = caret.maxY + 7
        let y = below + height <= size.height - 8 ? below : caret.minY - height - 7
        return clampedOrigin(x: lineStart.minX, y: y, size: size, width: width, height: height)
    }

    private func feedbackOrigin(size: CGSize, width: CGFloat) -> CGPoint {
        guard let caret = selectionRect() else {
            return clampedOrigin(
                x: (size.width - width) / 2,
                y: size.height - 70,
                size: size,
                width: width,
                height: 54
            )
        }
        let below = caret.maxY + 7
        let y = below + 54 <= size.height - 8 ? below : caret.minY - 54 - 7
        return clampedOrigin(x: caret.minX - 32, y: y, size: size, width: width, height: 54)
    }
}
