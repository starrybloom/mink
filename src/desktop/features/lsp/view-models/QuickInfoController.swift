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
    public static let commandHoverDebounce: Duration = .milliseconds(60)

    @ObservationIgnored private var service: any LspService
    @ObservationIgnored private let hoverDebounce: Duration
    /// Readable so tests await the request itself instead of racing a deadline (#1037).
    @ObservationIgnored private(set) var requestTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    private var currentAnchor: SymbolAnchor?
    public private(set) var presentation: QuickInfoPresentation?
    public private(set) var isCommandHover = false
    public private(set) var definitionDestinationLabel: String?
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
        document: LspDocument,
        commandPressed: Bool = false
    ) {
        guard let characterOffset,
              let anchor = SymbolAnchorResolver.anchor(
                  containingUTF16Offset: characterOffset,
                  in: document.text,
                  languageId: document.languageId
              )
        else {
            dismiss()
            return
        }
        if anchor == currentAnchor {
            guard isCommandHover != commandPressed else { return }
            isCommandHover = commandPressed
            if commandPressed && (presentation == nil || definitionDestinationLabel == nil) {
                beginRequest(anchor: anchor, document: document, delay: .zero, commandPressed: true)
            }
            return
        }
        isCommandHover = commandPressed
        let delay = commandPressed ? min(hoverDebounce, Self.commandHoverDebounce) : hoverDebounce
        beginRequest(anchor: anchor, document: document, delay: delay, commandPressed: commandPressed)
    }

    /// Keyboard Quick Info resolves the identifier at the caret immediately.
    public func requestAtCaret(
        caretUTF16Location: Int,
        document: LspDocument
    ) {
        guard let anchor = SymbolAnchorResolver.anchor(
            forCaretUTF16Offset: caretUTF16Location,
            in: document.text,
            languageId: document.languageId
        ) else {
            dismiss()
            return
        }
        guard anchor != currentAnchor || presentation == nil else { return }
        isCommandHover = false
        beginRequest(anchor: anchor, document: document, delay: .zero, commandPressed: false)
    }

    /// Keeps the popover only while the caret stays within the same symbol.
    public func caretDidMove(
        toUTF16Location offset: Int,
        document: LspDocument
    ) {
        guard let currentAnchor else { return }
        let newAnchor = SymbolAnchorResolver.anchor(
            forCaretUTF16Offset: offset,
            in: document.text,
            languageId: document.languageId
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
        delay: Duration,
        commandPressed: Bool = false
    ) {
        requestTask?.cancel()
        generation += 1
        let token = generation
        let keepingInfo = (anchor == currentAnchor) ? presentation : nil
        currentAnchor = anchor
        presentation = keepingInfo
        if keepingInfo == nil {
            definitionDestinationLabel = nil
        }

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
                async let hoverResult = service.hover(
                    at: position.line,
                    character: position.character,
                    in: document
                )
                let destinationTarget: NavigationTarget?
                if commandPressed {
                    let defResult = try? await service.definition(
                        at: position.line,
                        character: position.character,
                        in: document
                    )
                    destinationTarget = defResult?.targets.first
                } else {
                    destinationTarget = nil
                }
                let hoverInfo = try await hoverResult
                let info: QuickInfo?
                if let hoverInfo {
                    info = hoverInfo
                } else if commandPressed, let destinationTarget {
                    info = QuickInfo(
                        signature: destinationTarget.detail ?? destinationTarget.symbol,
                        kind: .other
                    )
                } else {
                    info = nil
                }
                try Task.checkCancellation()
                guard let self else { return }
                self.completeRequest(
                    token: token,
                    anchor: anchor,
                    info: info,
                    destinationLabel: destinationTarget?.locationLabel
                )
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.failRequest(token: token)
            }
        }
    }

    private func completeRequest(
        token: Int,
        anchor: SymbolAnchor,
        info: QuickInfo?,
        destinationLabel: String?
    ) {
        guard token == generation, currentAnchor == anchor else { return }
        requestTask = nil
        if let info {
            presentation = QuickInfoPresentation(info: info, anchor: anchor)
            if let destinationLabel {
                definitionDestinationLabel = destinationLabel
            } else if let source = info.sourceLocation {
                let prefix = source.namespace.trimmingCharacters(in: .whitespacesAndNewlines)
                if prefix.isEmpty {
                    definitionDestinationLabel = "\(source.fileName) · \(source.line)"
                } else {
                    definitionDestinationLabel = "\(prefix) / \(source.fileName) · \(source.line)"
                }
            }
        } else {
            presentation = nil
            definitionDestinationLabel = nil
        }
    }

    private func failRequest(token: Int) {
        guard token == generation else { return }
        requestTask = nil
        presentation = nil
        definitionDestinationLabel = nil
    }

    /// Clears the popover and cancels any in-flight hover request.
    public func dismiss() {
        guard requestTask != nil || currentAnchor != nil || presentation != nil || isCommandHover else {
            return
        }
        requestTask?.cancel()
        requestTask = nil
        generation += 1
        currentAnchor = nil
        presentation = nil
        isCommandHover = false
        definitionDestinationLabel = nil
    }
}
