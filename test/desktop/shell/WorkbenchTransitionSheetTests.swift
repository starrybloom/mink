import AppKit
import Foundation
import MinkFeatures
import MinkShell
import Testing

private final class SheetEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func record(_ event: String) {
        lock.withLock { events.append(event) }
    }

    var recorded: [String] {
        lock.withLock { events }
    }
}

@MainActor
private final class SheetTestResponder: NSView {
    override var acceptsFirstResponder: Bool { true }
}

extension DesktopAppKitTestSuite {
    @Suite("Window-owned transition sheets (#800)")
    @MainActor
    struct WorkbenchTransitionSheetTests {
        private func makeWindow() -> NSWindow {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(x: -14000, y: -14000, width: 640, height: 420),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSView(
                frame: NSRect(x: 0, y: 0, width: 640, height: 420)
            )
            return window
        }

        @Test("Operation identity, sheet eligibility, and safe Escape routes (#800)")
        func operationIdentityAndEscapeRoutes() {
            let closing = WorkbenchTransitionState.saveBeforeClosing(
                documentId: "Models/Order.cs",
                documentName: "Order.cs"
            )
            #expect(closing.requiresDecisionSheet)
            #expect(closing.sheetOperationIdentifier == "saveBeforeClosing:Models/Order.cs")
            #expect(closing.escapeChoice == .cancel)

            let quitting = WorkbenchTransitionState.saveBeforeQuitting(
                documentId: "Order.cs",
                documentName: "Order.cs",
                relativePath: "Models/Order.cs",
                remainingDirtyCount: 1,
                workspaceName: "Harbor"
            )
            #expect(quitting.requiresDecisionSheet)
            #expect(quitting.sheetOperationIdentifier == "saveBeforeQuitting:Order.cs")
            #expect(quitting.escapeChoice == .cancel)

            let recovery = WorkbenchTransitionState.recoverUnsavedEdits(
                documentId: "Order.cs",
                documentName: "Order.cs",
                timestamp: "10:42 AM"
            )
            #expect(recovery.requiresDecisionSheet)
            #expect(recovery.sheetOperationIdentifier == "recoverUnsavedEdits:Order.cs")
            #expect(recovery.escapeChoice == .notNow)

            let unavailable = WorkbenchTransitionState.workspaceUnavailable(
                targetName: "Atlas.sln",
                targetPath: "/tmp/Atlas.sln",
                currentWorkspaceName: "Harbor.sln"
            )
            #expect(unavailable.requiresDecisionSheet)
            #expect(unavailable.escapeChoice == .stayInWorkspace)

            let operationId = UUID()
            let progress = WorkbenchTransitionState.openingWorkspace(
                operationId: operationId,
                targetName: "Atlas.sln",
                completedProjects: 1,
                totalProjects: 4
            )
            #expect(!progress.requiresDecisionSheet)
            #expect(progress.escapeChoice == .cancelOpening)
            #expect(progress.sheetOperationIdentifier == "openingWorkspace:\(operationId.uuidString)")
        }

        @Test("Queued decisions share one sheet in order and restore the invoking control (#800)")
        func sequentialSheetsAndInvokingControlRestoration() {
            let window = makeWindow()
            defer { window.close() }
            let control = SheetTestResponder(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
            window.contentView?.addSubview(control)
            #expect(window.makeFirstResponder(control))

            let recorder = SheetEventRecorder()
            let actionsA = WorkbenchTransitionActions(
                onDontSave: { recorder.record("A.dontSave") },
                onCancelClose: { recorder.record("A.cancel") },
                onSaveAndClose: { recorder.record("A.save") }
            )
            let actionsB = WorkbenchTransitionActions(
                onDontSave: { recorder.record("B.dontSave") },
                onCancelClose: { recorder.record("B.cancel") },
                onSaveAndClose: { recorder.record("B.save") }
            )
            let presenter = WorkbenchTransitionSheetPresenter()
            presenter.attach(to: window)

            let first = WorkbenchTransitionState.saveBeforeClosing(
                documentId: "Order.cs",
                documentName: "Order.cs"
            )
            let second = WorkbenchTransitionState.saveBeforeClosing(
                documentId: "Invoice.cs",
                documentName: "Invoice.cs"
            )

            presenter.sync(transition: first, actions: actionsA)
            #expect(presenter.activeRequest?.id == first.sheetOperationIdentifier)
            #expect(presenter.pendingRequests.isEmpty)
            let firstSheet = presenter.activeSheetWindow
            #expect(firstSheet != nil)

            presenter.sync(transition: second, actions: actionsB)
            #expect(presenter.activeRequest?.id == first.sheetOperationIdentifier)
            #expect(presenter.pendingRequests.map(\.id) == [second.sheetOperationIdentifier])
            #expect(presenter.activeSheetWindow === firstSheet)

            // Duplicate observations of a held operation update in place.
            presenter.sync(transition: second, actions: actionsB)
            #expect(presenter.pendingRequests.count == 1)

            // Escape cancels the active decision only, without destructive work.
            #expect(presenter.handleEscape())
            #expect(recorder.recorded == ["A.cancel"])
            #expect(window.firstResponder === control)
            #expect(presenter.lastRestorationOutcome == .invokingControl)

            // The later decision becomes the one active sheet, in order.
            #expect(presenter.activeRequest?.id == second.sheetOperationIdentifier)
            #expect(presenter.pendingRequests.isEmpty)
            #expect(presenter.activeSheetWindow != nil)
            #expect(presenter.activeSheetWindow !== firstSheet)

            #expect(presenter.invoke(.save))
            #expect(recorder.recorded == ["A.cancel", "B.save"])
            #expect(presenter.activeRequest == nil)
            #expect(presenter.activeSheetWindow == nil)
            #expect(window.firstResponder === control)
        }

        @Test("Escape uses each dialog's safe route and falls back when the invoker is gone (#800)")
        func escapeSafeRouteAndFallbackReplacement() throws {
            let window = makeWindow()
            defer { window.close() }
            let control = SheetTestResponder(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
            window.contentView?.addSubview(control)
            #expect(window.makeFirstResponder(control))

            let recorder = SheetEventRecorder()
            let actions = WorkbenchTransitionActions(
                onDontSave: { recorder.record("dontSave") },
                onCancelClose: { recorder.record("cancelClose") },
                onSaveAndClose: { recorder.record("save") },
                onDiscardEdits: { recorder.record("discardEdits") },
                onNotNow: { recorder.record("notNow") },
                onReviewCopy: { recorder.record("reviewCopy") },
                onStayInWorkspace: { recorder.record("stay") },
                onLocateWorkspace: { recorder.record("locate") },
                onTryAgainOpen: { recorder.record("tryAgain") }
            )
            let presenter = WorkbenchTransitionSheetPresenter()
            presenter.attach(to: window)

            // Recovery: Escape defers ("Not Now") instead of discarding edits.
            presenter.sync(
                transition: .recoverUnsavedEdits(
                    documentId: "Order.cs",
                    documentName: "Order.cs",
                    timestamp: "10:42 AM"
                ),
                actions: actions
            )
            let sheet = try #require(presenter.activeSheetWindow)
            #expect(sheet.canBecomeKey)
            let escape = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: sheet.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
            ))
            sheet.sendEvent(escape)
            #expect(recorder.recorded == ["notNow"])
            #expect(window.firstResponder === control)
            #expect(presenter.lastRestorationOutcome == .invokingControl)

            // Unavailable workspace: Escape stays in the current workspace.
            var fallbackCalls = 0
            presenter.restoreFallback = { fallbackCalls += 1 }
            presenter.sync(
                transition: .workspaceUnavailable(
                    targetName: "Atlas.sln",
                    targetPath: "/tmp/Atlas.sln",
                    currentWorkspaceName: "Harbor.sln"
                ),
                actions: actions
            )
            #expect(window.makeFirstResponder(control))
            control.removeFromSuperview()
            #expect(presenter.handleEscape())
            #expect(recorder.recorded == ["notNow", "stay"])
            #expect(fallbackCalls == 1)
            #expect(presenter.lastRestorationOutcome == .replacement)
            #expect(presenter.activeRequest == nil)
        }

        @Test("Native close sheet Escape cancels without saving and restores the invoker (#803)")
        func closeSheetEscapeViaAttachedSheet() throws {
            let window = makeWindow()
            defer { window.close() }
            let control = SheetTestResponder(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
            window.contentView?.addSubview(control)
            #expect(window.makeFirstResponder(control))

            let recorder = SheetEventRecorder()
            let actions = WorkbenchTransitionActions(
                onDontSave: { recorder.record("dontSave") },
                onCancelClose: { recorder.record("cancelClose") },
                onSaveAndClose: { recorder.record("save") }
            )
            let presenter = WorkbenchTransitionSheetPresenter()
            presenter.attach(to: window)
            presenter.sync(
                transition: .saveBeforeClosing(
                    documentId: "Order.cs",
                    documentName: "Order.cs"
                ),
                actions: actions
            )

            let sheet = try #require(window.attachedSheet)
            #expect(sheet === presenter.activeSheetWindow)
            let escape = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: sheet.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
            ))
            sheet.sendEvent(escape)

            #expect(recorder.recorded == ["cancelClose"])
            #expect(presenter.activeRequest == nil)
            #expect(presenter.activeSheetWindow == nil)
            #expect(presenter.lastRestorationOutcome == .invokingControl)
            #expect(window.firstResponder === control)
        }

        @Test("Sheets stay attached to their own window and never block another window (#800)")
        func independentWindowsRemainInteractive() {
            let windowA = makeWindow()
            let windowB = makeWindow()
            defer {
                windowA.close()
                windowB.close()
            }
            let recorder = SheetEventRecorder()
            let presenterA = WorkbenchTransitionSheetPresenter()
            let presenterB = WorkbenchTransitionSheetPresenter()
            presenterA.attach(to: windowA)
            presenterB.attach(to: windowB)

            presenterA.sync(
                transition: .saveBeforeClosing(documentId: "A.cs", documentName: "A.cs"),
                actions: WorkbenchTransitionActions(
                    onCancelClose: { recorder.record("A.cancel") }
                )
            )
            presenterB.sync(
                transition: .saveBeforeClosing(documentId: "B.cs", documentName: "B.cs"),
                actions: WorkbenchTransitionActions(
                    onCancelClose: { recorder.record("B.cancel") }
                )
            )
            #expect(presenterA.activeSheetWindow != nil)
            #expect(presenterB.activeSheetWindow != nil)
            #expect(presenterA.activeSheetWindow !== presenterB.activeSheetWindow)

            #expect(presenterA.handleEscape())
            #expect(recorder.recorded == ["A.cancel"])
            #expect(presenterA.activeRequest == nil)
            #expect(presenterB.activeRequest?.id == "saveBeforeClosing:B.cs")
            #expect(presenterB.activeSheetWindow != nil)

            #expect(presenterB.handleEscape())
            #expect(recorder.recorded == ["A.cancel", "B.cancel"])
            #expect(presenterB.activeRequest == nil)
        }

        @Test("Bounded opening progress stays inline and is never a sheet (#800)")
        func progressTransitionIsNotSheeted() {
            let window = makeWindow()
            defer { window.close() }
            let presenter = WorkbenchTransitionSheetPresenter()
            presenter.attach(to: window)
            presenter.sync(
                transition: .openingWorkspace(
                    operationId: UUID(),
                    targetName: "Atlas.sln",
                    completedProjects: 2,
                    totalProjects: 5
                ),
                actions: WorkbenchTransitionActions()
            )
            #expect(presenter.activeRequest == nil)
            #expect(presenter.activeSheetWindow == nil)
            #expect(presenter.pendingRequests.isEmpty)
        }
    }
}
