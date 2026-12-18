import CoreGraphics
import Foundation
import Observation

/// Owns the Quick Info popover: resolves the symbol range under the pointer or
/// caret, debounces and cancels async hover requests, and only presents a
/// response when it still belongs to the current symbol anchor.
@Observable
@MainActor
public final class QuickInfoController {
    public static let defaultHoverDebounce: Duration = .milliseconds(250)

    @ObservationIgnored private var service: any LspService
    @ObservationIgnored private let hoverDebounce: Duration
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    private var currentAnchor: SymbolAnchor?
    public private(set) var presentation: QuickInfoPresentation?
    /// Symbol range in editor viewport coordinates, supplied by the host view.
    public private(set) var anchorRect: CGRect = .zero

    public init(
        service: any LspService,
        hoverDebounce: Duration = QuickInfoController.defaultHoverDebounce
    ) {
        self.service = service
        self.hoverDebounce = hoverDebounce
    }

    /// Swaps the underlying language service and clears stale documentation.
    public func setService(_ service: any LspService) {
        self.service = service
        dismiss()
    }

    // MARK: - Presentation state

    public var isPresented: Bool {
        presentation != nil
    }

    public var info: QuickInfo? {
        presentation?.info
    }

    /// Anchor of the presented or still-pending symbol.
    public var anchor: SymbolAnchor? {
        currentAnchor
    }

    public var symbolRange: UTF16Range? {
        currentAnchor?.range
    }

    public func updateAnchorRect(_ rect: CGRect) {
        anchorRect = rect
    }

    // MARK: - Pointer and keyboard requests

    /// Requests Quick Info for the symbol containing the pointer character
    /// offset. Passing `nil` (pointer left the editor or moved to an unrelated
    /// position) dismisses the popover.
    public func pointerDidHover(
        characterOffset: Int?,
        document: LspDocument
    ) {
        guard let characterOffset,
              let anchor = SymbolAnchorResolver.anchor(
                  containingUTF16Offset: characterOffset,
                  in: document.text
              )
        else {
            dismiss()
            return
        }
        guard anchor != currentAnchor else { return }
        beginRequest(anchor: anchor, document: document, delay: hoverDebounce)
    }

    /// Keyboard Quick Info resolves the identifier at the caret immediately.
    public func requestAtCaret(
        caretUTF16Location: Int,
        document: LspDocument
    ) {
        guard let anchor = SymbolAnchorResolver.anchor(
            forCaretUTF16Offset: caretUTF16Location,
            in: document.text
        ) else {
            dismiss()
            return
        }
        guard anchor != currentAnchor || presentation == nil else { return }
        beginRequest(anchor: anchor, document: document, delay: .zero)
    }

    /// Keeps the popover only while the caret stays within the same symbol.
    public func caretDidMove(
        toUTF16Location offset: Int,
        document: LspDocument
    ) {
        guard let currentAnchor else { return }
        let newAnchor = SymbolAnchorResolver.anchor(
            forCaretUTF16Offset: offset,
            in: document.text
        )
        if newAnchor != currentAnchor {
            dismiss()
        }
    }

    /// Editing the document invalidates both pending and presented hover
    /// information because its ranges no longer match the text.
    public func textDidChange() {
        guard currentAnchor != nil || presentation != nil || requestTask != nil else {
            return
        }
        dismiss()
    }

    private func beginRequest(
        anchor: SymbolAnchor,
        document: LspDocument,
        delay: Duration
    ) {
        requestTask?.cancel()
        generation += 1
        let token = generation
        currentAnchor = anchor
        presentation = nil

        let position = LspTextIndex.position(
            forUTF16Offset: anchor.range.location,
            in: document.text
        )
        let service = self.service
        requestTask = Task { [weak self] in
            do {
                if delay > .zero {
                    try await Task.sleep(for: delay)
                }
                try Task.checkCancellation()
                let info = try await service.hover(
                    at: position.line,
                    character: position.character,
                    in: document
                )
                try Task.checkCancellation()
                guard let self else { return }
                self.completeRequest(token: token, anchor: anchor, info: info)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.failRequest(token: token)
            }
        }
    }

    private func completeRequest(
        token: Int,
        anchor: SymbolAnchor,
        info: QuickInfo?
    ) {
        guard token == generation, currentAnchor == anchor else { return }
        requestTask = nil
        if let info {
            presentation = QuickInfoPresentation(info: info, anchor: anchor)
        } else {
            presentation = nil
        }
    }

    private func failRequest(token: Int) {
        guard token == generation else { return }
        requestTask = nil
        presentation = nil
    }

    /// Clears the popover and cancels any in-flight hover request.
    public func dismiss() {
        guard requestTask != nil || currentAnchor != nil || presentation != nil else {
            return
        }
        requestTask?.cancel()
        requestTask = nil
        generation += 1
        currentAnchor = nil
        presentation = nil
    }
}
