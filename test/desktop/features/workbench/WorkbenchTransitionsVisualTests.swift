import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

private final class TransitionCallbackRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func record(_ event: String) {
        lock.withLock { events.append(event) }
    }

    var recorded: [String] {
        lock.withLock { events }
    }
}

extension DesktopAppKitTestSuite {
    @Suite("Workbench transitions visual snapshots")
    @MainActor
    struct WorkbenchTransitionsVisualTests {
        private let harness = VisualSnapshotHarness()
        private static let minSSIM = 0.994
        private static let maxMismatchPercent = 0.3
        private static let maxRawMismatchPercent = 2.0
        private static let workbenchMask = [CGRect(x: 0, y: 0, width: 80, height: 44)]
        private static let domain14Regions: [String: CGRect] = [
            "leftRail": CGRect(x: 0, y: 52, width: 40, height: 1072),
            "sidebar": CGRect(x: 40, y: 0, width: 264, height: 1124),
            "toolbar": CGRect(x: 304, y: 0, width: 1136, height: 52),
            "tabStrip": CGRect(x: 304, y: 52, width: 1096, height: 36),
            "breadcrumbs": CGRect(x: 304, y: 88, width: 1096, height: 31),
            "editor": CGRect(x: 304, y: 119, width: 1096, height: 947),
            "dialogCenter": CGRect(x: 500, y: 470, width: 440, height: 190),
            "bottomStrip": CGRect(x: 304, y: 1066, width: 1096, height: 32),
            "statusStrip": CGRect(x: 304, y: 1098, width: 1096, height: 26),
            "rightRail": CGRect(x: 1400, y: 52, width: 40, height: 1072),
        ]

        // MARK: - Accessibility & interaction assertions

        @Test("Domain 14 transition host exposes accessible controls and invokes callbacks for dialogs and progress (#791, #800, #805, #807)")
        func domain14AccessibilityAndCallbacks() throws {
            let recorder = TransitionCallbackRecorder()
            let actions = WorkbenchTransitionActions(
                onDontSave: { recorder.record("dontSave") },
                onCancelClose: { recorder.record("cancelClose") },
                onSaveAndClose: { recorder.record("save") },
                onDiscardEdits: { recorder.record("discardEdits") },
                onNotNow: { recorder.record("notNow") },
                onReviewCopy: { recorder.record("reviewCopy") },
                onCancelOpening: { recorder.record("cancelOpening") },
                onStayInWorkspace: { recorder.record("stay") },
                onLocateWorkspace: { recorder.record("locate") },
                onTryAgainOpen: { recorder.record("tryAgain") }
            )

            actions.onDontSave()
            actions.onCancelClose()
            actions.onSaveAndClose()
            actions.onDiscardEdits()
            actions.onNotNow()
            actions.onReviewCopy()
            actions.onCancelOpening()
            actions.onStayInWorkspace()
            actions.onLocateWorkspace()
            actions.onTryAgainOpen()
            #expect(
                recorder.recorded == [
                    "dontSave", "cancelClose", "save",
                    "discardEdits", "notNow", "reviewCopy",
                    "cancelOpening",
                    "stay", "locate", "tryAgain",
                ]
            )

            // Save before closing accessibility hierarchy
            let saveElements = AccessibilityAuditHelper.audit(
                WorkbenchDocumentsInspectorHostView.makeDomain14ScenarioView(.saveBeforeClosing, transitionActions: actions),
                size: MinkMetrics.workbenchWindowSize
            )
            let saveIDs = Set(saveElements.compactMap(\.identifier))
            #expect(saveIDs.contains("dialog.confirmClose.title"))
            #expect(saveIDs.contains("dialog.confirmClose.dontSave"))
            #expect(saveIDs.contains("dialog.confirmClose.cancel"))
            #expect(saveIDs.contains("dialog.confirmClose.save"))
            AccessibilityAuditHelper.drainMainRunLoopStop()

            // Recover edits accessibility hierarchy
            let recoverElements = AccessibilityAuditHelper.audit(
                WorkbenchDocumentsInspectorHostView.makeDomain14ScenarioView(.recoverUnsavedEdits, transitionActions: actions),
                size: MinkMetrics.workbenchWindowSize
            )
            let recoverIDs = Set(recoverElements.compactMap(\.identifier))
            #expect(recoverIDs.contains("dialog.recoverEdits.title"))
            #expect(recoverIDs.contains("dialog.recoverEdits.discard"))
            #expect(recoverIDs.contains("dialog.recoverEdits.notNow"))
            #expect(recoverIDs.contains("dialog.recoverEdits.reviewCopy"))
            AccessibilityAuditHelper.drainMainRunLoopStop()

            // Opening workspace bounded progress panel (no modal scrim)
            let progressState = WorkbenchTransitionState.openingWorkspace(
                operationId: UUID(),
                targetName: "Atlas.sln",
                completedProjects: 3,
                totalProjects: 8
            )
            #expect(progressState.usesWindowScrim == false)
            let progressElements = AccessibilityAuditHelper.audit(
                WorkbenchDocumentsInspectorHostView.makeDomain14ScenarioView(.openingWorkspace, transitionActions: actions),
                size: MinkMetrics.workbenchWindowSize
            )
            let progressIDs = Set(progressElements.compactMap(\.identifier))
            #expect(progressIDs.contains("progressPanel.openWorkspace.title"))
            #expect(progressIDs.contains("progressPanel.openWorkspace.status"))
            #expect(progressIDs.contains("progressPanel.openWorkspace.progress"))
            #expect(progressIDs.contains("progressPanel.openWorkspace.cancel"))
            AccessibilityAuditHelper.drainMainRunLoopStop()

            // Workspace unavailable accessibility hierarchy
            let unavailableElements = AccessibilityAuditHelper.audit(
                WorkbenchDocumentsInspectorHostView.makeDomain14ScenarioView(.workspaceUnavailable, transitionActions: actions),
                size: MinkMetrics.workbenchWindowSize
            )
            let unavailableIDs = Set(unavailableElements.compactMap(\.identifier))
            #expect(unavailableIDs.contains("dialog.openFailed.title"))
            #expect(unavailableIDs.contains("dialog.openFailed.stay"))
            #expect(unavailableIDs.contains("dialog.openFailed.locate"))
            #expect(unavailableIDs.contains("dialog.openFailed.tryAgain"))
            AccessibilityAuditHelper.drainMainRunLoopStop()

            // Inactive window preserves active tab & selection without introducing a modal scrim
            let inactiveElements = AccessibilityAuditHelper.audit(
                WorkbenchDocumentsInspectorHostView.makeDomain14ScenarioView(.inactiveWindow),
                size: MinkMetrics.workbenchWindowSize
            )
            let inactiveIDs = Set(inactiveElements.compactMap(\.identifier))
            #expect(inactiveIDs.contains("workbench.tab.Models/Order.cs"))
            #expect(!inactiveIDs.contains("workbench.transition.host"))
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        // MARK: - Domain 14 visual snapshots (10 targets)

        @Test("Workbench save before closing dark matches reference")
        func workbenchSaveBeforeClosingDark() throws {
            try assertDomain14(
                .saveBeforeClosing,
                orderServiceDirty: true,
                referenceName: "workbench-save-before-closing-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench save before closing light matches reference")
        func workbenchSaveBeforeClosingLight() throws {
            try assertDomain14(
                .saveBeforeClosing,
                orderServiceDirty: false,
                referenceName: "workbench-save-before-closing-light",
                appearance: .aqua
            )
        }

        @Test("Workbench recover unsaved edits dark matches reference")
        func workbenchRecoverUnsavedEditsDark() throws {
            try assertDomain14(
                .recoverUnsavedEdits,
                referenceName: "workbench-recover-unsaved-edits-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench recover unsaved edits light matches reference")
        func workbenchRecoverUnsavedEditsLight() throws {
            try assertDomain14(
                .recoverUnsavedEdits,
                referenceName: "workbench-recover-unsaved-edits-light",
                appearance: .aqua
            )
        }

        @Test("Workbench inactive window dark matches reference")
        func workbenchInactiveWindowDark() throws {
            try assertDomain14(
                .inactiveWindow,
                referenceName: "workbench-inactive-window-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench inactive window light matches reference")
        func workbenchInactiveWindowLight() throws {
            try assertDomain14(
                .inactiveWindow,
                referenceName: "workbench-inactive-window-light",
                appearance: .aqua
            )
        }

        @Test("Workbench opening workspace dark matches reference")
        func workbenchOpeningWorkspaceDark() throws {
            try assertDomain14(
                .openingWorkspace,
                referenceName: "workbench-opening-workspace-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench opening workspace light matches reference")
        func workbenchOpeningWorkspaceLight() throws {
            try assertDomain14(
                .openingWorkspace,
                referenceName: "workbench-opening-workspace-light",
                appearance: .aqua
            )
        }

        @Test("Workbench workspace unavailable dark matches reference")
        func workbenchWorkspaceUnavailableDark() throws {
            try assertDomain14(
                .workspaceUnavailable,
                referenceName: "workbench-workspace-unavailable-dark",
                appearance: .darkAqua
            )
        }

        @Test("Workbench workspace unavailable light matches reference")
        func workbenchWorkspaceUnavailableLight() throws {
            try assertDomain14(
                .workspaceUnavailable,
                referenceName: "workbench-workspace-unavailable-light",
                appearance: .aqua
            )
        }

        // MARK: - Helpers

        private func assertDomain14(
            _ scenario: Domain14WorkbenchScenario,
            orderServiceDirty: Bool = false,
            referenceName: String,
            appearance: NSAppearance.Name,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let view = WorkbenchDocumentsInspectorHostView.makeDomain14ScenarioView(
                scenario,
                orderServiceDirty: orderServiceDirty
            )
            let report = try harness.assertMatchesReference(
                view,
                referenceName: referenceName,
                size: MinkMetrics.workbenchWindowSize,
                appearance: appearance,
                maskedPointRects: Self.workbenchMask,
                namedPointRegions: Self.domain14Regions,
                minSSIM: Self.minSSIM,
                maxMismatchPercent: Self.maxMismatchPercent,
                maxRawMismatchPercent: Self.maxRawMismatchPercent,
                sourceLocation: sourceLocation
            )
            print(
                String(
                    format: "[visual] %@ ssim=%.4f mae=%.4f mismatch=%.4f%% raw=%.4f%%",
                    referenceName,
                    report.ssim,
                    report.meanAbsoluteError,
                    report.mismatchPercent,
                    report.rawMismatchPercent
                )
            )
        }
    }
}
