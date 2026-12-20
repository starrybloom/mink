import CoreGraphics
import Foundation
import Observation

/// Owns member-completion presentation for the active editor: parsing the
/// receiver/prefix trigger, cancelling and debouncing async language-service
/// requests, filtering by the typed prefix, keyboard selection, and producing
/// one receiver-safe acceptance edit.
@Observable
@MainActor
public final class CompletionController {
    public static let defaultMaxResults = 50
    public static let defaultDebounce: Duration = .milliseconds(120)

    private struct ActiveSession {
        let receiver: String
        let receiverRange: UTF16Range
        let separatorLocation: Int
        var prefix: String
        var prefixRange: UTF16Range
        var document: LspDocument
        let requestedPrefix: String
        var allItems: [CompletionItem]
        var filteredItems: [CompletionItem]
        var selectedIndex: Int
        var requestCompleted: Bool
    }

    @ObservationIgnored private var service: any LspService
    @ObservationIgnored private let maxResults: Int
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    let signatureHelp = SignatureHelpController()
    @ObservationIgnored private var resolution: Task<Void, Never>?
    @ObservationIgnored private var pendingAcceptance: ((CompletionAcceptance) -> Void)?
    private(set) var selectedInfo: QuickInfo?
    private var active: ActiveSession?
    /// Caret anchor in editor viewport coordinates, supplied by the host view.
    public private(set) var anchorRect: CGRect = .zero

    public init(
        service: any LspService,
        maxResults: Int = CompletionController.defaultMaxResults,
        debounce: Duration = CompletionController.defaultDebounce
    ) {
        self.service = service
        self.maxResults = max(1, maxResults)
        self.debounce = debounce
    }

    /// Swaps the underlying language service and dismisses stale suggestions.
    public func setService(_ service: any LspService) {
        self.service = service
        dismiss()
    }

    // MARK: - Presentation state

    public var isPresented: Bool {
        guard let active else { return false }
        return active.requestCompleted && !active.filteredItems.isEmpty
    }

    /// True while a trigger session exists, including while the first request
    /// is still in flight or the prefix has no matches.
    public var hasActiveSession: Bool {
        active != nil
    }

    public var receiver: String {
        guard let active else { return "" }
        return active.receiver.isEmpty ? active.prefix : active.receiver
    }

    public var prefix: String {
        active?.prefix ?? ""
    }

    public var items: [CompletionItem] {
        active?.filteredItems ?? []
    }

    public var selectedIndex: Int {
        active?.selectedIndex ?? 0
    }

    public var selectedItem: CompletionItem? {
        guard let active, active.filteredItems.indices.contains(active.selectedIndex) else {
            return nil
        }
        return active.filteredItems[active.selectedIndex]
    }

    public var memberCountText: String {
        let count = active?.filteredItems.count ?? 0
        return count == 1 ? "1 member" : "\(count) members"
    }

    public func updateAnchorRect(_ rect: CGRect) {
        anchorRect = rect
    }

    // MARK: - Caret/text updates

    /// Updates completion state for the caret position. A valid active session
    /// narrows its prefix without changing the receiver or re-requesting; a
    /// moved caret or new separator dismisses the old request and starts over.
    public func update(document: LspDocument, caretUTF16Location: Int, typing: Bool = true) {
        let text = document.text
        let ns = text as NSString
        let caret = min(max(0, caretUTF16Location), ns.length)

        signatureHelp.update(document, caret: caret, service: service, delay: debounce)
        if var session = active {
            if session.document.uri == document.uri,
               isStillValid(session: session, text: text, caret: caret),
               session.document.text == text || (session.receiver != "new" && caret != session.prefixRange.end) {
                let oldPrefix = session.prefix
                let prefixStart = session.separatorLocation + 1
                let newPrefix = ns.substring(
                    with: NSRange(location: prefixStart, length: caret - prefixStart)
                )
                session.prefix = newPrefix
                session.prefixRange = UTF16Range(
                    location: prefixStart,
                    length: caret - prefixStart
                )
                session.document = document
                if newPrefix != oldPrefix {
                    session.filteredItems = filter(items: session.allItems, prefix: newPrefix)
                    session.selectedIndex = 0
                }
                active = session
                if newPrefix != oldPrefix { resolveSelection() }
                return
            }
            dismissMenu()
        }

        guard let trigger = CompletionTriggerParser.trigger(
            in: text,
            caretUTF16Location: caret
        ), typing || !trigger.receiver.isEmpty else { return }
        active = ActiveSession(
            receiver: trigger.receiver,
            receiverRange: trigger.receiverRange,
            separatorLocation: trigger.separatorLocation,
            prefix: trigger.prefix,
            prefixRange: trigger.prefixRange,
            document: document,
            requestedPrefix: trigger.prefix,
            allItems: [],
            filteredItems: [],
            selectedIndex: 0,
            requestCompleted: false
        )

        generation += 1
        let token = generation
        let service = self.service
        let delay = debounce
        requestTask?.cancel()
        requestTask = Task { [weak self] in
            do {
                if delay > .zero {
                    try await Task.sleep(for: delay)
                }
                try Task.checkCancellation()
                let position = LspTextIndex.position(forUTF16Offset: caret, in: text)
                let fetched = try await service.completion(
                    at: position.line,
                    character: position.character,
                    in: document
                )
                try Task.checkCancellation()
                guard let self else { return }
                self.completeRequest(token: token, items: fetched)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.failRequest(token: token)
            }
        }
    }

    private func isStillValid(
        session: ActiveSession,
        text: String,
        caret: Int
    ) -> Bool {
        let ns = text as NSString
        // Global lists can be incomplete. Requery as the prefix changes.
        if session.receiver.isEmpty {
            return caret == session.prefixRange.end && text == session.document.text
        }
        let start = session.prefixRange.location
        guard caret >= start + session.requestedPrefix.utf16.count,
              ns.substring(with: NSRange(location: start, length: session.requestedPrefix.utf16.count)) == session.requestedPrefix,
              ns.length - caret == (session.document.text as NSString).length - session.prefixRange.end,
              caret <= ns.length,
              session.receiverRange.end <= ns.length,
              session.separatorLocation < ns.length,
              ns.character(at: session.separatorLocation) == (session.receiver == "new" ? 0x20 : 0x2E),
              ns.substring(with: session.receiverRange.nsRange) == session.receiver
        else {
            return false
        }
        var prefixStart = caret
        while prefixStart > session.separatorLocation + 1,
              CompletionTriggerParser.isIdentifierUnit(ns.character(at: prefixStart - 1)) {
            prefixStart -= 1
        }
        return prefixStart == session.separatorLocation + 1
    }

    private func completeRequest(token: Int, items: [CompletionItem]) {
        guard token == generation, var session = active else { return }
        requestTask = nil
        session.allItems = items
        session.filteredItems = filter(items: session.allItems, prefix: session.prefix)
        session.selectedIndex = 0
        session.requestCompleted = true
        active = session
        resolveSelection()
    }

    private func resolveSelection() {
        resolution?.cancel()
        resolution = nil
        pendingAcceptance = nil
        selectedInfo = nil
        guard let item = selectedItem, let document = active?.document else { return }
        guard item.resolveData != nil else {
            selectedInfo = item.quickInfo
            return
        }
        let service = self.service
        resolution = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            let result = try? await service.resolve(item, in: document)
            guard !Task.isCancelled, let self, var session = active else { return }
            resolution = nil
            guard let result, result.label == item.label else {
                if pendingAcceptance != nil || item.detail != nil { dismissMenu() }
                return
            }
            session.filteredItems[session.selectedIndex] = result
            active = session
            selectedInfo = result.quickInfo
            if let apply = pendingAcceptance, let edit = accept() { apply(edit) }
        }
    }

    private func failRequest(token: Int) {
        guard token == generation else { return }
        requestTask = nil
        active = nil
    }

    private func filter(items: [CompletionItem], prefix: String) -> [CompletionItem] {
        guard !prefix.isEmpty else { return Array(items.prefix(maxResults)) }
        let needle = prefix.lowercased()
        return Array(items.lazy.filter { $0.label.lowercased().hasPrefix(needle) }.prefix(maxResults))
    }

    // MARK: - Keyboard selection

    public func select(index: Int) {
        guard var session = active,
              session.filteredItems.indices.contains(index)
        else {
            return
        }
        guard session.selectedIndex != index else { return }
        session.selectedIndex = index
        active = session
        resolveSelection()
    }

    public func moveSelectionDown() {
        guard let session = active, !session.filteredItems.isEmpty else { return }
        select(index: (session.selectedIndex + 1) % session.filteredItems.count)
    }

    public func moveSelectionUp() {
        guard let session = active, !session.filteredItems.isEmpty else { return }
        let count = session.filteredItems.count
        select(index: (session.selectedIndex - 1 + count) % count)
    }

    // MARK: - Acceptance and dismissal

    @discardableResult
    func acceptWhenReady(_ apply: @escaping (CompletionAcceptance) -> Void) -> Bool {
        guard isPresented else { return false }
        if resolution != nil {
            pendingAcceptance = apply
        } else if let edit = accept() {
            apply(edit)
        }
        return true
    }

    func matches(text: String, selection: NSRange) -> Bool {
        guard let active else { return false }
        return selection.length == 0 && selection.location == active.prefixRange.end && active.document.text == text
    }

    public func accept() -> CompletionAcceptance? {
        guard resolution == nil else { return nil }
        guard let session = active,
              session.filteredItems.indices.contains(session.selectedIndex)
        else {
            dismiss()
            return nil
        }
        let item = session.filteredItems[session.selectedIndex]
        let acceptance = CompletionEditBuilder.acceptance(
            for: item,
            text: session.document.text,
            prefixRange: session.prefixRange
        )
        dismissMenu()
        return acceptance
    }

    /// Closes the menu without editing and cancels any in-flight request.
    public func dismiss() {
        signatureHelp.dismiss()
        dismissMenu()
    }

    func dismissMenu() {
        resolution?.cancel()
        resolution = nil
        pendingAcceptance = nil
        selectedInfo = nil
        requestTask?.cancel()
        requestTask = nil
        generation += 1
        active = nil
    }
}
