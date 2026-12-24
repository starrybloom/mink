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
        var prefix: String
        var prefixRange: UTF16Range
        var document: LspDocument
        var requestedPrefix: String
        var allItems: [CompletionItem]
        var filteredItems: [CompletionItem]
        var selectedIndex: Int
        var requestCompleted: Bool
        var incomplete = false
        var preferredIndex: Int?
        var nextIndex = 0
        var manualID: String?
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
        return active.receiver.isEmpty ? (active.prefix.isEmpty ? "Suggestions" : active.prefix) : active.receiver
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
    public func update(document: LspDocument, caretUTF16Location: Int, typing: Bool = true, explicit: Bool = false) {
        let text = document.text
        let ns = text as NSString
        let caret = min(max(0, caretUTF16Location), ns.length)

        signatureHelp.update(document, caret: caret, service: service, delay: debounce)
        var reason: CompletionReason = explicit ? .explicit : .automatic
        var manualID: String?
        if !explicit, var session = active, session.document.uri == document.uri,
           isStillValid(session: session, text: text, caret: caret) {
            let start = session.prefixRange.location
            let range = UTF16Range(location: start, length: caret - start)
            let prefix = ns.substring(with: range.nsRange)
            if prefix == session.prefix { return }
            if session.incomplete {
                reason = .incomplete
                manualID = session.manualID
            } else {
                session.prefix = prefix
                session.prefixRange = range
                session.document = document
                if let id = session.manualID {
                    session.preferredIndex = session.allItems.firstIndex { $0.id == id }
                }
                filter(&session)
                active = session
                resolveSelection()
                return
            }
        }
        if active != nil { dismissMenu() }
        guard let trigger = CompletionTriggerParser.trigger(
            in: text, caretUTF16Location: caret, explicit: explicit, languageId: document.languageId
        ), typing || reason == .incomplete || !trigger.receiver.isEmpty else { return }
        if reason == .automatic,
           trigger.prefix.isEmpty,
           !trigger.receiver.isEmpty,
           trigger.separatorLocation >= 0,
           trigger.separatorLocation < ns.length,
           ns.character(at: trigger.separatorLocation) == 0x2E {
            reason = .memberAccess
        }
        active = ActiveSession(
            receiver: trigger.receiver,
            prefix: trigger.prefix,
            prefixRange: trigger.prefixRange,
            document: document,
            requestedPrefix: trigger.prefix,
            allItems: [],
            filteredItems: [],
            selectedIndex: 0,
            requestCompleted: false,
            incomplete: reason == .incomplete,
            manualID: manualID
        )

        request(reason: reason)
    }

    private func request(reason: CompletionReason) {
        generation += 1
        let token = generation
        let service = self.service
        let delay = reason == .explicit ? .zero : debounce
        requestTask?.cancel()
        requestTask = Task { [weak self] in
            do {
                if delay > .zero {
                    try await Task.sleep(for: delay)
                }
                try Task.checkCancellation()
                guard let current = self?.active else { return }
                let document = current.document
                let prefix = current.prefix
                let position = LspTextIndex.position(forUTF16Offset: current.prefixRange.end, in: document.text)
                let fetched = try await service.completion(
                    at: position.line,
                    character: position.character,
                    in: document, reason: reason == .memberAccess && !prefix.isEmpty ? .automatic : reason
                )
                try Task.checkCancellation()
                guard let self else { return }
                self.completeRequest(token: token, page: fetched, prefix: prefix)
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
        let start = session.prefixRange.location
        if session.document.text == text { return caret == session.prefixRange.end }
        guard caret >= start, caret != session.prefixRange.end,
              ns.length - caret == (session.document.text as NSString).length - session.prefixRange.end,
              caret > start || !session.receiver.isEmpty else { return false }
        let prefix = ns.substring(with: NSRange(location: start, length: caret - start))
        guard prefix.hasPrefix(session.requestedPrefix) || session.incomplete,
              CompletionTriggerParser.isValidPrefix(prefix, languageId: session.document.languageId) else { return false }
        let old = session.document.text.utf16
        return text.utf16.prefix(start).elementsEqual(old.prefix(start))
            && text.utf16.suffix(ns.length - caret).elementsEqual(old.suffix(ns.length - caret))
    }

    private func completeRequest(token: Int, page: CompletionPage, prefix: String) {
        guard token == generation, var session = active else { return }
        requestTask = nil
        session.requestedPrefix = prefix
        session.incomplete = page.isIncomplete
        if page.isIncomplete && prefix != session.prefix {
            active = session
            request(reason: .incomplete)
            return
        }
        session.allItems = page.items
        session.preferredIndex = session.manualID.flatMap { id in page.items.firstIndex { $0.id == id } }
            ?? page.items.indices.first { page.items[$0].preselect }
        session.requestCompleted = true
        filter(&session)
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

    private func filter(_ session: inout ActiveSession) {
        session.filteredItems = []
        session.nextIndex = 0
        session.selectedIndex = 0
        appendPage(&session)
    }

    private func appendPage(_ session: inout ActiveSession) {
        let needle = session.prefix.lowercased()
        let limit = session.filteredItems.count + maxResults
        let preferred = session.preferredIndex
        let through = preferred ?? -1
        while session.nextIndex < session.allItems.count,
              session.filteredItems.count < limit || session.nextIndex <= through {
            let index = session.nextIndex
            session.nextIndex += 1
            let item = session.allItems[index]
            guard needle.isEmpty || (item.filterText ?? item.label).lowercased().hasPrefix(needle) else { continue }
            if index == preferred { session.selectedIndex = session.filteredItems.count }
            session.filteredItems.append(item)
        }
    }

    func revealMore(after index: Int) {
        guard var session = active, index == session.filteredItems.count - 1,
              session.nextIndex < session.allItems.count else { return }
        appendPage(&session)
        active = session
    }

    // MARK: - Keyboard selection

    public func select(index: Int) {
        guard var session = active,
              session.filteredItems.indices.contains(index)
        else {
            return
        }
        session.manualID = session.filteredItems[index].id
        guard session.selectedIndex != index else { active = session; return }
        session.selectedIndex = index
        active = session
        resolveSelection()
    }

    public func moveSelectionDown() {
        revealMore(after: selectedIndex)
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
