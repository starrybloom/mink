import AppKit
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI

// MARK: - Operation identity and safe cancellation (#800)

public extension WorkbenchTransitionState {
    /// Whether the transition requires an explicit consequential decision that
    /// is presented as a window-owned native sheet. Bounded progress is not a
    /// decision and stays inline.
    var requiresDecisionSheet: Bool {
        switch self {
        case .openingWorkspace:
            return false
        case .saveBeforeClosing, .saveBeforeQuitting, .recoverUnsavedEdits, .workspaceUnavailable:
            return true
        }
    }

    /// Stable operation identity kept with the sheet request so duplicate
    /// observations never stack duplicate sheets.
    var sheetOperationIdentifier: String {
        switch self {
        case let .saveBeforeClosing(documentId, _):
            return "saveBeforeClosing:\(documentId)"
        case let .saveBeforeQuitting(documentId, _, _, _, _):
            return "saveBeforeQuitting:\(documentId)"
        case let .recoverUnsavedEdits(documentId, _, _):
            return "recoverUnsavedEdits:\(documentId)"
        case let .openingWorkspace(operationId, _, _, _, _):
            return "openingWorkspace:\(operationId.uuidString)"
        case let .workspaceUnavailable(targetName, targetPath, _, _, _, _, _):
            return "workspaceUnavailable:\(targetPath)|\(targetName)"
        }
    }

    /// Explicit safe choice used when Escape cancels the sheet. Never resolves
    /// to a destructive action.
    var escapeChoice: WorkbenchTransitionSheetChoice? {
        switch self {
        case .saveBeforeClosing, .saveBeforeQuitting:
            return .cancel
        case .recoverUnsavedEdits:
            return .notNow
        case .workspaceUnavailable:
            return .stayInWorkspace
        case .openingWorkspace:
            return .cancelOpening
        }
    }
}

/// Explicit choices a window-owned transition sheet can perform.
public enum WorkbenchTransitionSheetChoice: String, Sendable, Equatable {
    case save
    case dontSave
    case cancel
    case discardEdits
    case notNow
    case reviewCopy
    case cancelOpening
    case stayInWorkspace
    case locateWorkspace
    case tryAgainOpen
}

private extension WorkbenchTransitionActions {
    func handler(
        for choice: WorkbenchTransitionSheetChoice,
        transition: WorkbenchTransitionState
    ) -> (@MainActor @Sendable () -> Void)? {
        switch transition {
        case .saveBeforeClosing, .saveBeforeQuitting:
            switch choice {
            case .save:
                return onSaveAndClose
            case .dontSave:
                return onDontSave
            case .cancel:
                return onCancelClose
            default:
                return nil
            }
        case .recoverUnsavedEdits:
            switch choice {
            case .discardEdits:
                return onDiscardEdits
            case .notNow:
                return onNotNow
            case .reviewCopy:
                return onReviewCopy
            default:
                return nil
            }
        case .workspaceUnavailable:
            switch choice {
            case .stayInWorkspace:
                return onStayInWorkspace
            case .locateWorkspace:
                return onLocateWorkspace
            case .tryAgainOpen:
                return onTryAgainOpen
            default:
                return nil
            }
        case .openingWorkspace:
            return choice == .cancelOpening ? onCancelOpening : nil
        }
    }
}

// MARK: - Sheet requests

/// A decision attached to the window and operation that requested it.
public struct WorkbenchTransitionSheetRequest: Identifiable, Sendable {
    public let id: String
    public let transition: WorkbenchTransitionState
    public let actions: WorkbenchTransitionActions
    public let backgroundActiveDocumentName: String?

    public init(
        transition: WorkbenchTransitionState,
        actions: WorkbenchTransitionActions,
        backgroundActiveDocumentName: String? = nil
    ) {
        self.id = transition.sheetOperationIdentifier
        self.transition = transition
        self.actions = actions
        self.backgroundActiveDocumentName = backgroundActiveDocumentName
    }
}

// MARK: - Invoking control restoration

/// Captures the control that invoked a transition sheet so dismissing the
/// sheet restores it, or reports that a valid replacement is required.
@MainActor
public final class WorkbenchTransitionInvoker {
    private weak var responder: NSResponder?
    private weak var owningWindow: NSWindow?

    public init(responder: NSResponder?, window: NSWindow?) {
        self.responder = responder
        self.owningWindow = window
    }

    public var isRestorable: Bool {
        guard let owningWindow, let responder else { return false }
        if let view = responder as? NSView {
            guard view.window === owningWindow else { return false }
            var current: NSView? = view
            while let candidate = current {
                if candidate.isHidden { return false }
                current = candidate.superview
            }
            return true
        }
        if let controller = responder as? NSViewController {
            return controller.view.window === owningWindow
        }
        if let window = responder as? NSWindow {
            return window === owningWindow
        }
        return owningWindow.firstResponder === responder
    }

    @discardableResult
    public func restore() -> Bool {
        guard isRestorable, let owningWindow, let responder else { return false }
        if responder is NSWindow { return false }
        return owningWindow.makeFirstResponder(responder)
    }
}

// MARK: - Window-owned sheet window

@MainActor
private final class WorkbenchTransitionSheetWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    var onEscape: (() -> Void)?
    var onExternalClose: (() -> Void)?
    private var isProgrammaticClose = false

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performClose(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func close() {
        super.close()
        if !isProgrammaticClose {
            onExternalClose?()
        }
    }

    func closeProgrammatically() {
        isProgrammaticClose = true
        super.close()
        isProgrammaticClose = false
    }
}

@MainActor
private struct WorkbenchTransitionSheetRoot: View {
    let transition: WorkbenchTransitionState
    let actions: WorkbenchTransitionActions
    let backgroundActiveDocumentName: String?
    let onCancel: @MainActor @Sendable () -> Void

    var body: some View {
        WorkbenchTransitionSheetSurface(
            transition: transition,
            actions: actions,
            backgroundActiveDocumentName: backgroundActiveDocumentName,
            onCancel: onCancel
        )
    }
}

// MARK: - Presenter

/// Serializes consequential transition decisions for one window and presents
/// each as a native sheet attached to that window (`#800`).
@MainActor
public final class WorkbenchTransitionSheetPresenter {
    public enum RestorationOutcome: Equatable, Sendable {
        case none
        case invokingControl
        case replacement
    }

    public private(set) var activeRequest: WorkbenchTransitionSheetRequest?
    public private(set) var pendingRequests: [WorkbenchTransitionSheetRequest] = []
    public private(set) var lastRestorationOutcome: RestorationOutcome = .none
    public private(set) var activeSheetWindow: NSWindow?

    /// Invoked when the invoking control no longer exists or cannot receive
    /// focus again, so the window can focus a valid replacement.
    public var restoreFallback: (@MainActor () -> Void)?

    private weak var hostWindow: NSWindow?
    private var activeInvoker: WorkbenchTransitionInvoker?
    private var hostingView: NSHostingView<WorkbenchTransitionSheetRoot>?

    public init() {}

    /// Attaches the presenter to the owning window. Only titled app windows
    /// present native sheets; offscreen/borderless hosts keep inline fixtures.
    public func attach(to window: NSWindow?) {
        let eligible = window.flatMap { $0.styleMask.contains(.titled) ? $0 : nil }
        guard eligible !== hostWindow else { return }
        if activeSheetWindow != nil {
            let invoker = activeInvoker
            activeInvoker = nil
            dismissSheet()
            restoreFocus(from: invoker)
        }
        hostWindow = eligible
        if eligible != nil {
            presentActiveIfPossible()
        }
    }

    /// Reflects the live transition for this window. Later decisions observed
    /// while a sheet is active wait in order until the active sheet resolves.
    public func sync(
        transition: WorkbenchTransitionState?,
        actions: WorkbenchTransitionActions,
        backgroundActiveDocumentName: String? = nil,
        restoreFallback: (@MainActor () -> Void)? = nil
    ) {
        if let restoreFallback {
            self.restoreFallback = restoreFallback
        }
        guard let transition, transition.requiresDecisionSheet else {
            if activeRequest != nil || !pendingRequests.isEmpty || activeSheetWindow != nil {
                let invoker = activeInvoker
                activeInvoker = nil
                activeRequest = nil
                pendingRequests.removeAll()
                dismissSheet()
                restoreFocus(from: invoker)
            }
            return
        }

        let request = WorkbenchTransitionSheetRequest(
            transition: transition,
            actions: actions,
            backgroundActiveDocumentName: backgroundActiveDocumentName
        )
        enqueueOrUpdate(request)
    }

    @discardableResult
    public func invoke(_ choice: WorkbenchTransitionSheetChoice) -> Bool {
        guard let request = activeRequest,
              let handler = request.actions.handler(for: choice, transition: request.transition) else {
            return false
        }
        let invoker = activeInvoker
        activeInvoker = nil
        activeRequest = nil
        dismissSheet()
        handler()
        restoreFocus(from: invoker)
        presentNextPendingIfNeeded()
        return true
    }

    /// Escape cancels the active sheet through its safe cancellation route.
    @discardableResult
    public func handleEscape() -> Bool {
        guard let request = activeRequest,
              let choice = request.transition.escapeChoice else {
            return false
        }
        return invoke(choice)
    }

    // MARK: - Queue

    private func enqueueOrUpdate(_ request: WorkbenchTransitionSheetRequest) {
        if let active = activeRequest, active.id == request.id {
            let contentChanged = active.transition != request.transition
                || active.backgroundActiveDocumentName != request.backgroundActiveDocumentName
            activeRequest = request
            if contentChanged || (activeSheetWindow == nil && hostWindow != nil) {
                presentActiveIfPossible()
            }
            return
        }
        if let index = pendingRequests.firstIndex(where: { $0.id == request.id }) {
            pendingRequests[index] = request
            return
        }
        if activeRequest == nil {
            activeRequest = request
            presentActiveIfPossible()
        } else {
            pendingRequests.append(request)
        }
    }

    private func presentNextPendingIfNeeded() {
        guard activeRequest == nil, !pendingRequests.isEmpty else { return }
        let next = pendingRequests.removeFirst()
        activeRequest = next
        presentActiveIfPossible()
    }

    // MARK: - Presentation

    private func presentActiveIfPossible() {
        guard let request = activeRequest, let window = hostWindow else { return }
        if activeSheetWindow != nil {
            updateSheetContent(for: request)
            return
        }

        let invoker = WorkbenchTransitionInvoker(
            responder: window.firstResponder,
            window: window
        )
        activeInvoker = invoker

        let hosting = NSHostingView(rootView: makeRoot(for: request))
        let size = fittedContentSize(for: hosting)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]

        let sheet = WorkbenchTransitionSheetWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.isMovableByWindowBackground = false
        sheet.isOpaque = false
        sheet.backgroundColor = .clear
        sheet.hasShadow = true
        sheet.isReleasedWhenClosed = false
        sheet.contentView = hosting
        sheet.onEscape = { [weak self] in
            _ = self?.handleEscape()
        }
        sheet.onExternalClose = { [weak self] in
            self?.handleExternalSheetDismissal()
        }

        hostingView = hosting
        activeSheetWindow = sheet
        window.beginSheet(sheet)
    }

    private func updateSheetContent(for request: WorkbenchTransitionSheetRequest) {
        guard let hosting = hostingView, let sheet = activeSheetWindow else { return }
        hosting.rootView = makeRoot(for: request)
        let size = fittedContentSize(for: hosting)
        hosting.frame = NSRect(origin: .zero, size: size)
        sheet.setContentSize(size)
    }

    private func makeRoot(for request: WorkbenchTransitionSheetRequest) -> WorkbenchTransitionSheetRoot {
        WorkbenchTransitionSheetRoot(
            transition: request.transition,
            actions: wrappedActions(),
            backgroundActiveDocumentName: request.backgroundActiveDocumentName,
            onCancel: { [weak self] in
                _ = self?.handleEscape()
            }
        )
    }

    private func wrappedActions() -> WorkbenchTransitionActions {
        WorkbenchTransitionActions(
            onDontSave: { [weak self] in _ = self?.invoke(.dontSave) },
            onCancelClose: { [weak self] in _ = self?.invoke(.cancel) },
            onSaveAndClose: { [weak self] in _ = self?.invoke(.save) },
            onDiscardEdits: { [weak self] in _ = self?.invoke(.discardEdits) },
            onNotNow: { [weak self] in _ = self?.invoke(.notNow) },
            onReviewCopy: { [weak self] in _ = self?.invoke(.reviewCopy) },
            onCancelOpening: { [weak self] in _ = self?.invoke(.cancelOpening) },
            onStayInWorkspace: { [weak self] in _ = self?.invoke(.stayInWorkspace) },
            onLocateWorkspace: { [weak self] in _ = self?.invoke(.locateWorkspace) },
            onTryAgainOpen: { [weak self] in _ = self?.invoke(.tryAgainOpen) }
        )
    }

    private func fittedContentSize(
        for hosting: NSHostingView<WorkbenchTransitionSheetRoot>
    ) -> CGSize {
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let fallback = MinkMetrics.dialogReferenceSize
        let width = fitting.width > 0 ? ceil(fitting.width) : fallback.width
        let height = fitting.height > 0 ? ceil(fitting.height) : fallback.height
        return CGSize(width: max(width, fallback.width), height: max(height, 1))
    }

    private func dismissSheet() {
        guard let sheet = activeSheetWindow else {
            hostingView = nil
            return
        }
        let typedSheet = sheet as? WorkbenchTransitionSheetWindow
        typedSheet?.onEscape = nil
        typedSheet?.onExternalClose = nil
        if let parent = sheet.sheetParent, parent.attachedSheet === sheet {
            parent.endSheet(sheet)
        }
        sheet.orderOut(nil)
        activeSheetWindow = nil
        hostingView = nil
        if let typedSheet {
            typedSheet.closeProgrammatically()
        } else {
            sheet.close()
        }
    }

    private func handleExternalSheetDismissal() {
        guard let request = activeRequest else { return }
        let handler = request.transition.escapeChoice.flatMap {
            request.actions.handler(for: $0, transition: request.transition)
        }
        let invoker = activeInvoker
        activeInvoker = nil
        activeRequest = nil
        if let sheet = activeSheetWindow {
            (sheet as? WorkbenchTransitionSheetWindow)?.onEscape = nil
            (sheet as? WorkbenchTransitionSheetWindow)?.onExternalClose = nil
            if let parent = sheet.sheetParent, parent.attachedSheet === sheet {
                parent.endSheet(sheet)
            }
        }
        activeSheetWindow = nil
        hostingView = nil
        handler?()
        restoreFocus(from: invoker)
        presentNextPendingIfNeeded()
    }

    private func restoreFocus(from invoker: WorkbenchTransitionInvoker?) {
        guard let invoker else {
            lastRestorationOutcome = .none
            return
        }
        if invoker.restore() {
            lastRestorationOutcome = .invokingControl
        } else if let restoreFallback {
            restoreFallback()
            lastRestorationOutcome = .replacement
        } else {
            lastRestorationOutcome = .none
        }
    }
}

// MARK: - SwiftUI host

/// Zero-hit-test AppKit bridge that attaches a per-window sheet presenter to
/// the hosting window from `RootView`.
@MainActor
public struct WorkbenchTransitionSheetHost: NSViewRepresentable {
    public let transition: WorkbenchTransitionState?
    public let actions: WorkbenchTransitionActions
    public let backgroundActiveDocumentName: String?
    public let restoreFallback: @MainActor () -> Void

    public init(
        transition: WorkbenchTransitionState?,
        actions: WorkbenchTransitionActions,
        backgroundActiveDocumentName: String? = nil,
        restoreFallback: @escaping @MainActor () -> Void = {}
    ) {
        self.transition = transition
        self.actions = actions
        self.backgroundActiveDocumentName = backgroundActiveDocumentName
        self.restoreFallback = restoreFallback
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> WorkbenchTransitionSheetTrackerView {
        let view = WorkbenchTransitionSheetTrackerView()
        let coordinator = context.coordinator
        view.onWindowChange = { [weak coordinator] window in
            coordinator?.attach(window: window)
        }
        coordinator.sync(
            transition: transition,
            actions: actions,
            backgroundActiveDocumentName: backgroundActiveDocumentName,
            restoreFallback: restoreFallback
        )
        return view
    }

    public func updateNSView(
        _ nsView: WorkbenchTransitionSheetTrackerView,
        context: Context
    ) {
        context.coordinator.sync(
            transition: transition,
            actions: actions,
            backgroundActiveDocumentName: backgroundActiveDocumentName,
            restoreFallback: restoreFallback
        )
    }

    @MainActor
    public final class Coordinator {
        public let presenter = WorkbenchTransitionSheetPresenter()

        public init() {}

        public func attach(window: NSWindow?) {
            presenter.attach(to: window)
        }

        public func sync(
            transition: WorkbenchTransitionState?,
            actions: WorkbenchTransitionActions,
            backgroundActiveDocumentName: String?,
            restoreFallback: @escaping @MainActor () -> Void
        ) {
            presenter.sync(
                transition: transition,
                actions: actions,
                backgroundActiveDocumentName: backgroundActiveDocumentName,
                restoreFallback: restoreFallback
            )
        }
    }
}

@MainActor
public final class WorkbenchTransitionSheetTrackerView: NSView {
    public var onWindowChange: ((NSWindow?) -> Void)?

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
