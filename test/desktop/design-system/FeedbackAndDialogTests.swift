import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import SwiftUI
import Testing

private final class CallbackTracker: @unchecked Sendable {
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
    @Suite("Feedback and dialog components")
    @MainActor
    struct FeedbackAndDialogTests {
        private let harness = VisualSnapshotHarness()

        // MARK: - Board 05 Feedback Templates

        @Test("Feedback template defaults match Board 05 copy, icons, and tokens")
        func feedbackTemplateDefaultsMatchBoard05() {
            let empty = MinkFeedbackTemplateView(kind: .empty)
            #expect(empty.title == "No recent projects")
            #expect(empty.message == "Open a project to see it here.")
            #expect(empty.icon == .history)
            #expect(empty.iconTint == MinkPalette.sub)
            #expect(empty.primaryActionTitle == "Open Project…")
            #expect(empty.surfaceBackground == MinkPalette.console)

            let loading = MinkFeedbackTemplateView(kind: .loading)
            #expect(loading.title == "Loading recent projects…")
            #expect(loading.message == "Reading your workspace history.")
            #expect(loading.icon == .loaderCircle)
            #expect(loading.iconTint == MinkPalette.link)
            #expect(loading.primaryActionTitle == nil)

            let error = MinkFeedbackTemplateView(kind: .recoverableError)
            #expect(error.title == "Can’t load recent projects")
            #expect(error.message == "You can still open a project directly.")
            #expect(error.icon == .triangleAlert)
            #expect(error.iconTint == MinkPalette.warn)
            #expect(error.primaryActionTitle == "Try Again")
        }

        @Test("Feedback template invokes primary and secondary callbacks and exposes VoiceOver hierarchy")
        func feedbackTemplateCallbacksAndAccessibility() throws {
            let tracker = CallbackTracker()
            let view = MinkFeedbackTemplateView(
                kind: .recoverableError,
                onPrimaryAction: { tracker.record("retry") },
                secondaryActionTitle: "Open Project…",
                onSecondaryAction: { tracker.record("open") },
                accessibilityIdentifierPrefix: "home.historyError"
            )

            view.onPrimaryAction?()
            view.onSecondaryAction?()
            #expect(tracker.recorded == ["retry", "open"])

            let elements = AccessibilityAuditHelper.audit(
                view,
                size: MinkMetrics.feedbackCardSize,
                appearance: .aqua
            )
            let identifiers = Set(elements.compactMap(\.identifier))
            #expect(identifiers.contains("home.historyError.title"))
            #expect(identifiers.contains("home.historyError.message"))
            #expect(identifiers.contains("home.historyError.primaryAction"))
            #expect(identifiers.contains("home.historyError.secondaryAction"))

            let retryButton = try #require(
                elements.first { $0.identifier == "home.historyError.primaryAction" }
            )
            #expect(retryButton.role == "AXButton")
            #expect(retryButton.label == "Try Again" || retryButton.title == "Try Again")
            #expect(retryButton.isEnabled)

            let loadingView = MinkFeedbackTemplateView(
                kind: .loading,
                accessibilityIdentifierPrefix: "home.historyLoading"
            )
            let loadingElements = AccessibilityAuditHelper.audit(
                loadingView,
                size: MinkMetrics.feedbackCardSize,
                appearance: .darkAqua
            )
            let progressElem = try #require(
                loadingElements.first { $0.identifier == "home.historyLoading.progress" }
            )
            #expect(progressElem.value == "In progress")
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        @Test("Feedback templates render distinct Light and Dark @2x surfaces at 398x216")
        func feedbackTemplatesRenderDistinctLightAndDark() throws {
            for kind in MinkFeedbackKind.allCases {
                let view = MinkFeedbackTemplateView(kind: kind, onPrimaryAction: {})
                let lightImage = try harness.renderView(
                    view,
                    size: MinkMetrics.feedbackCardSize,
                    appearance: .aqua
                )
                let darkImage = try harness.renderView(
                    view,
                    size: MinkMetrics.feedbackCardSize,
                    appearance: .darkAqua
                )

                #expect(lightImage.width == Int(MinkMetrics.feedbackCardSize.width * harness.scaleFactor))
                #expect(lightImage.height == Int(MinkMetrics.feedbackCardSize.height * harness.scaleFactor))

                let lightPixels = try RGBAImage(image: lightImage)
                let darkPixels = try RGBAImage(image: darkImage)
                #expect(lightPixels.pixels != darkPixels.pixels)

                // Sample interior background (20pt, 20pt -> 40px, 40px) matches $mink-console.
                let lightSample = rgb(at: (40, 40), in: lightPixels)
                let darkSample = rgb(at: (40, 40), in: darkPixels)
                #expect(luminance(lightSample) > 220.0)
                #expect(luminance(darkSample) < 55.0)
            }
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        // MARK: - Board 08 Window-Owned Dialogs

        @Test("Window dialog presets invoke callbacks, honor disabled state, and separate destructive actions")
        func windowDialogPresetsCallbacksAndLayout() throws {
            let tracker = CallbackTracker()

            let confirmClose = MinkWindowDialogView.confirmClose(
                documentName: "Order.cs",
                onDontSave: { tracker.record("dontSave") },
                onCancel: { tracker.record("cancel") },
                onSave: { tracker.record("save") }
            )
            #expect(confirmClose.title == "Save changes to “Order.cs”?")
            #expect(confirmClose.leadingAction?.role == .destructive)
            #expect(confirmClose.leadingAction?.invoke() == true)
            #expect(confirmClose.secondaryAction?.invoke() == true)
            #expect(confirmClose.primaryAction.invoke() == true)
            #expect(tracker.recorded == ["dontSave", "cancel", "save"])

            let disabledAction = MinkWindowDialogAction(
                title: "Locked",
                role: .secondary,
                isEnabled: false
            ) {
                tracker.record("shouldNotFire")
            }
            #expect(disabledAction.invoke() == false)
            #expect(tracker.recorded == ["dontSave", "cancel", "save"])

            let elements = AccessibilityAuditHelper.audit(
                confirmClose,
                size: CGSize(width: 440, height: 200),
                appearance: .aqua
            )
            let dontSave = try #require(
                elements.first { $0.identifier == "dialog.confirmClose.dontSave" }
            )
            let cancel = try #require(
                elements.first { $0.identifier == "dialog.confirmClose.cancel" }
            )
            let save = try #require(
                elements.first { $0.identifier == "dialog.confirmClose.save" }
            )

            #expect(dontSave.role == "AXButton")
            #expect(cancel.role == "AXButton")
            #expect(save.role == "AXButton")
            // Destructive choice is separated on the leading edge from Cancel and Save.
            #expect(dontSave.frame.maxX < cancel.frame.minX)
            #expect(cancel.frame.maxX < save.frame.minX)
            #expect((cancel.frame.minX - dontSave.frame.maxX) > (save.frame.minX - cancel.frame.maxX))
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        @Test("Recover edits and Open failed presets render distinct Light/Dark @2x images and grow for long text")
        func dialogPresetsRenderLightDarkAndGrowForLongText() throws {
            let recover = MinkWindowDialogView.recoverEdits(
                documentName: "Order.cs",
                onDiscard: {},
                onNotNow: {},
                onReviewCopy: {}
            )
            let openFailed = MinkWindowDialogView.openFailed(
                targetName: "Atlas.sln",
                currentWorkspaceName: "Harbor.sln",
                onStay: {},
                onLocate: {},
                onTryAgain: {}
            )

            #expect(recover.leadingAction?.title == "Discard Edits")
            #expect(recover.secondaryAction?.title == "Not Now")
            #expect(recover.primaryAction.title == "Review Copy")
            #expect(openFailed.icon == .triangleAlert)
            #expect(openFailed.iconTint == MinkPalette.warn)
            #expect(openFailed.leadingAction?.title == "Stay in Harbor")
            #expect(openFailed.secondaryAction?.title == "Locate…")
            #expect(openFailed.primaryAction.title == "Try Again")

            let canvasSize = CGSize(width: 440, height: 200)
            for dialog in [recover, openFailed] {
                let lightImage = try harness.renderView(dialog, size: canvasSize, appearance: .aqua)
                let darkImage = try harness.renderView(dialog, size: canvasSize, appearance: .darkAqua)
                let lightPixels = try RGBAImage(image: lightImage)
                let darkPixels = try RGBAImage(image: darkImage)
                #expect(lightPixels.pixels != darkPixels.pixels)

                // Sample dialog surface interior near top-center.
                let lightSurface = rgb(at: (440, 70), in: lightPixels)
                let darkSurface = rgb(at: (440, 70), in: darkPixels)
                #expect(luminance(lightSurface) > 220.0)
                #expect(luminance(darkSurface) < 75.0)
            }

            // Long localized body text grows vertically beyond the 146pt reference height.
            let longDialog = MinkWindowDialogView(
                icon: .triangleAlert,
                iconTint: MinkPalette.warn,
                title: "Can’t open Enterprise.Distributed.Workspace.sln",
                message: String(
                    repeating: "Your previous workspace remains open and all pending changes remain safely preserved. ",
                    count: 4
                ),
                leadingAction: MinkWindowDialogAction(title: "Stay Here", role: .secondary) {},
                secondaryAction: MinkWindowDialogAction(title: "Locate…", role: .secondary) {},
                primaryAction: MinkWindowDialogAction(title: "Try Again", role: .primary) {}
            )
            let hosting = NSHostingView(rootView: longDialog.frame(width: MinkMetrics.dialogReferenceSize.width))
            let fitting = hosting.fittingSize
            #expect(fitting.width >= MinkMetrics.dialogReferenceSize.width)
            #expect(fitting.height > MinkMetrics.dialogReferenceSize.height)
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        // MARK: - Board 08 Progress Panel

        @Test("Progress panel clamps progress, exposes status & cancel in VoiceOver, and renders Light/Dark")
        func progressPanelBehaviorAccessibilityAndRendering() throws {
            let tracker = CallbackTracker()
            let panel = MinkProgressPanelView.openingWorkspace(
                name: "Atlas.sln",
                completedProjects: 3,
                totalProjects: 8,
                onCancel: { tracker.record("cancelled") }
            )

            #expect(panel.title == "Opening Atlas.sln…")
            #expect(panel.statusText == "Loading projects · 3 of 8")
            #expect(abs(panel.progressFraction - 0.375) < 0.0001)

            panel.onCancel?()
            #expect(tracker.recorded == ["cancelled"])

            // Boundary clamping: zero total and overflow completed units.
            let zeroTotal = MinkProgressPanelView(title: "Empty", completedUnits: 0, totalUnits: 0)
            #expect(zeroTotal.statusText == "Opening…")
            #expect(zeroTotal.progressFraction == 0.0)
            let overComplete = MinkProgressPanelView(title: "Done", completedUnits: 12, totalUnits: 8)
            #expect(overComplete.progressFraction == 1.0)

            let elements = AccessibilityAuditHelper.audit(
                panel,
                size: CGSize(width: 420, height: 140),
                appearance: .aqua
            )
            let cancel = try #require(
                elements.first { $0.identifier == "progressPanel.openWorkspace.cancel" }
            )
            #expect(cancel.role == "AXButton")
            #expect(cancel.label == "Cancel" || cancel.title == "Cancel")

            let progress = try #require(
                elements.first { $0.identifier == "progressPanel.openWorkspace.progress" }
            )
            #expect(progress.value == "3 of 8")

            let lightImage = try harness.renderView(
                panel,
                size: MinkMetrics.progressPanelReferenceSize,
                appearance: .aqua
            )
            let darkImage = try harness.renderView(
                panel,
                size: MinkMetrics.progressPanelReferenceSize,
                appearance: .darkAqua
            )
            #expect(lightImage.width == Int(MinkMetrics.progressPanelReferenceSize.width * harness.scaleFactor))
            #expect(lightImage.height == Int(MinkMetrics.progressPanelReferenceSize.height * harness.scaleFactor))

            let lightPixels = try RGBAImage(image: lightImage)
            let darkPixels = try RGBAImage(image: darkImage)
            #expect(lightPixels.pixels != darkPixels.pixels)
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        // MARK: - Board 05 Interaction States

        @Test("Board 05 control surface fills and focus ring tokens resolve distinctly across states")
        func board05ControlTokensResolveDistinctly() {
            #expect(MinkInteractionState.ordinary.appearance.controlSurfaceFill == MinkPalette.controlFace)
            #expect(MinkInteractionState.hovered.appearance.controlSurfaceFill == MinkPalette.controlHoverFill)
            #expect(MinkInteractionState.pressed.appearance.controlSurfaceFill == MinkPalette.controlPressedFill)
            #expect(MinkInteractionState.focused.appearance.focusRingColor == MinkPalette.controlFocusRing)
            #expect(MinkInteractionState.selectedAndFocused.appearance.focusRingColor == MinkPalette.controlFocusRing)
            #expect(MinkInteractionState.inactiveWindow.appearance.controlSurfaceFill == MinkPalette.controlInactiveFill)
            #expect(MinkInteractionState.disabled.appearance.controlSurfaceFill == MinkPalette.rail)
            #expect(abs(MinkInteractionState.disabled.appearance.contentOpacity - 0.46) < 0.0001)
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        // MARK: - Helpers

        private func rgb(at point: (x: Int, y: Int), in image: RGBAImage) -> (r: Int, g: Int, b: Int) {
            let base = (point.y * image.width + point.x) * 4
            return (
                r: Int(image.pixels[base]),
                g: Int(image.pixels[base + 1]),
                b: Int(image.pixels[base + 2])
            )
        }

        private func luminance(_ color: (r: Int, g: Int, b: Int)) -> Double {
            0.299 * Double(color.r) + 0.587 * Double(color.g) + 0.114 * Double(color.b)
        }
    }
}
