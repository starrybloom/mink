import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Workbench interaction visual snapshots (Sections 26–28 & 31)")
    @MainActor
    struct WorkbenchInteractionsVisualTests {
        private let harness = VisualSnapshotHarness()
        private static let minSSIM = 0.994
        private static let maxMismatchPercent = 0.3
        private static let fullSize = MinkMetrics.checkpointWorkbenchWindowSize
        private static let standaloneSize = WorkbenchWindowMode.standalone.referenceWindowSize
        private static let checkpointStatusHeight = MinkMetrics.checkpointStatusStripHeight

        // MARK: - 1. Workspace actions (#788)

        @Test("Workspace actions dark matches reference (#788)")
        func workspaceActionsDark() throws {
            try assertShellScene(
                makeWorkspaceActionsViewModel,
                referenceName: "workbench-workspace-actions-dark",
                appearance: .darkAqua,
                showsWorkspaceActionsOnEmpty: true
            )
        }

        @Test("Workspace actions light matches reference (#788)")
        func workspaceActionsLight() throws {
            try assertShellScene(
                makeWorkspaceActionsViewModel,
                referenceName: "workbench-workspace-actions-light",
                appearance: .aqua,
                showsWorkspaceActionsOnEmpty: true
            )
        }

        // MARK: - 2. Models document focus (#789)

        @Test("Models document focus dark matches reference (#789)")
        func modelsDocumentFocusDark() throws {
            try assertShellScene(
                makeModelsFocusViewModel,
                referenceName: "workbench-models-document-focus-dark",
                appearance: .darkAqua
            )
        }

        @Test("Models document focus light matches reference (#789)")
        func modelsDocumentFocusLight() throws {
            try assertShellScene(
                makeModelsFocusViewModel,
                referenceName: "workbench-models-document-focus-light",
                appearance: .aqua
            )
        }

        // MARK: - 3. Find among 30 documents (#793)

        @Test("Find among 30 documents dark matches reference (#793)")
        func find30Dark() throws {
            try assertShellScene(
                makeFind30ViewModel,
                referenceName: "workbench-find-30-documents-dark",
                appearance: .darkAqua
            )
        }

        @Test("Find among 30 documents light matches reference (#793)")
        func find30Light() throws {
            try assertShellScene(
                makeFind30ViewModel,
                referenceName: "workbench-find-30-documents-light",
                appearance: .aqua
            )
        }

        // MARK: - 4. Contracts document active (#790)

        @Test("Contracts document active dark matches reference (#790)")
        func contractsActiveDark() throws {
            try assertShellScene(
                makeContractsActiveViewModel,
                referenceName: "workbench-contracts-document-active-dark",
                appearance: .darkAqua
            )
        }

        @Test("Contracts document active light matches reference (#790)")
        func contractsActiveLight() throws {
            try assertShellScene(
                makeContractsActiveViewModel,
                referenceName: "workbench-contracts-document-active-light",
                appearance: .aqua
            )
        }

        // MARK: - 5. Models position restored (#789)

        @Test("Models position restored dark matches reference (#789)")
        func modelsRestoredDark() throws {
            try assertShellScene(
                makeModelsRestoredViewModel,
                referenceName: "workbench-models-position-restored-dark",
                appearance: .darkAqua
            )
        }

        @Test("Models position restored light matches reference (#789)")
        func modelsRestoredLight() throws {
            try assertShellScene(
                makeModelsRestoredViewModel,
                referenceName: "workbench-models-position-restored-light",
                appearance: .aqua
            )
        }

        // MARK: - 6. Navigator keyboard focus (#796)

        @Test("Navigator keyboard focus dark matches reference (#796)")
        func navigatorFocusDark() throws {
            try assertShellScene(
                makeNavigatorFocusViewModel,
                referenceName: "workbench-navigator-keyboard-focus-dark",
                appearance: .darkAqua
            )
        }

        @Test("Navigator keyboard focus light matches reference (#796)")
        func navigatorFocusLight() throws {
            try assertShellScene(
                makeNavigatorFocusViewModel,
                referenceName: "workbench-navigator-keyboard-focus-light",
                appearance: .aqua
            )
        }

        // MARK: - 7. Tab context actions (#792)

        @Test("Tab context actions dark matches reference (#792)")
        func tabContextActionsDark() throws {
            try assertShellScene(
                makeTabContextViewModel,
                referenceName: "workbench-tab-context-actions-dark",
                appearance: .darkAqua
            )
        }

        @Test("Tab context actions light matches reference (#792)")
        func tabContextActionsLight() throws {
            try assertShellScene(
                makeTabContextViewModel,
                referenceName: "workbench-tab-context-actions-light",
                appearance: .aqua
            )
        }

        // MARK: - 8. Background tab pinned (#792)

        @Test("Background tab pinned dark matches reference (#792)")
        func backgroundTabPinnedDark() throws {
            try assertShellScene(
                makePinnedViewModel,
                referenceName: "workbench-background-tab-pinned-dark",
                appearance: .darkAqua
            )
        }

        @Test("Background tab pinned light matches reference (#792)")
        func backgroundTabPinnedLight() throws {
            try assertShellScene(
                makePinnedViewModel,
                referenceName: "workbench-background-tab-pinned-light",
                appearance: .aqua
            )
        }

        // MARK: - 9. Tab moved with keyboard (#792)

        @Test("Tab moved with keyboard dark matches reference (#792)")
        func tabMovedDark() throws {
            try assertShellScene(
                makeTabMovedViewModel,
                referenceName: "workbench-tab-moved-keyboard-dark",
                appearance: .darkAqua
            )
        }

        @Test("Tab moved with keyboard light matches reference (#792)")
        func tabMovedLight() throws {
            try assertShellScene(
                makeTabMovedViewModel,
                referenceName: "workbench-tab-moved-keyboard-light",
                appearance: .aqua
            )
        }

        // MARK: - 10. Close dirty background tab (#791)

        @Test("Close dirty background tab dark matches reference (#791)")
        func closeDirtyDark() throws {
            try assertShellScene(
                makeCloseDirtyViewModel,
                referenceName: "workbench-close-dirty-background-tab-dark",
                appearance: .darkAqua
            )
        }

        @Test("Close dirty background tab light matches reference (#791)")
        func closeDirtyLight() throws {
            try assertShellScene(
                makeCloseDirtyViewModel,
                referenceName: "workbench-close-dirty-background-tab-light",
                appearance: .aqua
            )
        }

        // MARK: - 11. Pending background close (#791)

        @Test("Pending background close dark matches reference (#791)")
        func pendingBackgroundCloseDark() throws {
            try assertShellScene(
                makePendingBackgroundCloseViewModel,
                referenceName: "workbench-pending-background-close-dark",
                appearance: .darkAqua
            )
        }

        @Test("Pending background close light matches reference (#791)")
        func pendingBackgroundCloseLight() throws {
            try assertShellScene(
                makePendingBackgroundCloseViewModel,
                referenceName: "workbench-pending-background-close-light",
                appearance: .aqua
            )
        }

        // MARK: - 12. Background tab closed (#791)

        @Test("Background tab closed dark matches reference (#791)")
        func backgroundTabClosedDark() throws {
            try assertShellScene(
                makeBackgroundClosedViewModel,
                referenceName: "workbench-background-tab-closed-dark",
                appearance: .darkAqua
            )
        }

        @Test("Background tab closed light matches reference (#791)")
        func backgroundTabClosedLight() throws {
            try assertShellScene(
                makeBackgroundClosedViewModel,
                referenceName: "workbench-background-tab-closed-light",
                appearance: .aqua
            )
        }

        // MARK: - 13. Properties keyboard focus (#794)

        @Test("Properties keyboard focus dark matches reference (#794)")
        func propertiesFocusDark() throws {
            try assertShellScene(
                makePropertiesFocusViewModel,
                referenceName: "workbench-properties-keyboard-focus-dark",
                appearance: .darkAqua
            )
        }

        @Test("Properties keyboard focus light matches reference (#794)")
        func propertiesFocusLight() throws {
            try assertShellScene(
                makePropertiesFocusViewModel,
                referenceName: "workbench-properties-keyboard-focus-light",
                appearance: .aqua
            )
        }

        // MARK: - 14. Resize Properties with keyboard (#795)

        @Test("Resize Properties keyboard dark matches reference (#795)")
        func resizePropertiesDark() throws {
            try assertShellScene(
                makeResizePropertiesViewModel,
                referenceName: "workbench-resize-properties-keyboard-dark",
                appearance: .darkAqua
            )
        }

        @Test("Resize Properties keyboard light matches reference (#795)")
        func resizePropertiesLight() throws {
            try assertShellScene(
                makeResizePropertiesViewModel,
                referenceName: "workbench-resize-properties-keyboard-light",
                appearance: .aqua
            )
        }

        // MARK: - 15. Wider Properties (#795)

        @Test("Wider Properties dark matches reference (#795)")
        func widerPropertiesDark() throws {
            try assertShellScene(
                makeWiderPropertiesViewModel,
                referenceName: "workbench-wider-properties-dark",
                appearance: .darkAqua
            )
        }

        @Test("Wider Properties light matches reference (#795)")
        func widerPropertiesLight() throws {
            try assertShellScene(
                makeWiderPropertiesViewModel,
                referenceName: "workbench-wider-properties-light",
                appearance: .aqua
            )
        }

        // MARK: - 16. Issues keyboard focus (#794)

        @Test("Issues keyboard focus dark matches reference (#794)")
        func issuesFocusDark() throws {
            try assertShellScene(
                makeIssuesFocusViewModel,
                referenceName: "workbench-issues-keyboard-focus-dark",
                appearance: .darkAqua
            )
        }

        @Test("Issues keyboard focus light matches reference (#794)")
        func issuesFocusLight() throws {
            try assertShellScene(
                makeIssuesFocusViewModel,
                referenceName: "workbench-issues-keyboard-focus-light",
                appearance: .aqua
            )
        }

        // MARK: - 17. Output keyboard focus (#794, #796)

        @Test("Output keyboard focus dark matches reference (#794, #796)")
        func outputFocusDark() throws {
            try assertShellScene(
                makeOutputFocusViewModel,
                referenceName: "workbench-output-keyboard-focus-dark",
                appearance: .darkAqua
            )
        }

        @Test("Output keyboard focus light matches reference (#794, #796)")
        func outputFocusLight() throws {
            try assertShellScene(
                makeOutputFocusViewModel,
                referenceName: "workbench-output-keyboard-focus-light",
                appearance: .aqua
            )
        }

        // MARK: - 18. Standalone search focus (#796)

        @Test("Standalone search focus dark matches reference (#796)")
        func standaloneSearchFocusDark() throws {
            try assertStandalone(
                referenceName: "workbench-standalone-search-focus-dark",
                appearance: .darkAqua
            )
        }

        @Test("Standalone search focus light matches reference (#796)")
        func standaloneSearchFocusLight() throws {
            try assertStandalone(
                referenceName: "workbench-standalone-search-focus-light",
                appearance: .aqua
            )
        }

        // MARK: - 19–21. Quit review (#800, #801)

        @Test("Quit review active document dark matches reference (#800)")
        func quitReviewActiveDark() throws {
            try assertShellScene(
                makeQuitReviewActiveViewModel,
                referenceName: "workbench-quit-review-active-dark",
                appearance: .darkAqua
            )
        }

        @Test("Quit review active document light matches reference (#800)")
        func quitReviewActiveLight() throws {
            try assertShellScene(
                makeQuitReviewActiveViewModel,
                referenceName: "workbench-quit-review-active-light",
                appearance: .aqua
            )
        }

        @Test("Quit review next document dark matches reference (#800)")
        func quitReviewNextDark() throws {
            try assertShellScene(
                makeQuitReviewNextViewModel,
                referenceName: "workbench-quit-review-next-dark",
                appearance: .darkAqua
            )
        }

        @Test("Quit review next document light matches reference (#800)")
        func quitReviewNextLight() throws {
            try assertShellScene(
                makeQuitReviewNextViewModel,
                referenceName: "workbench-quit-review-next-light",
                appearance: .aqua
            )
        }

        @Test("Quit cancelled dark matches reference (#801)")
        func quitCancelledDark() throws {
            try assertShellScene(
                makeQuitCancelledViewModel,
                referenceName: "workbench-quit-cancelled-dark",
                appearance: .darkAqua
            )
        }

        @Test("Quit cancelled light matches reference (#801)")
        func quitCancelledLight() throws {
            try assertShellScene(
                makeQuitCancelledViewModel,
                referenceName: "workbench-quit-cancelled-light",
                appearance: .aqua
            )
        }

        // MARK: - Scene builders

        private func makeWorkspaceActionsViewModel() -> WorkbenchViewModel {
            WorkbenchCheckpointFixtures.makeNoDocumentViewModel()
        }

        private func makeModelsFocusViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: false,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.showsEditorCaret = true
            return vm
        }

        private func makeFind30ViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .thirtyDocumentsFind,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.toggleDocumentChooser()
            vm.documentChooserState.filterQuery = "Order"
            vm.documentChooserState.selectedDocumentId = vm.documentChooserState.filteredItems.last?.id
            return vm
        }

        private func makeContractsActiveViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .thirtyDocumentsContracts,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true,
                activeDocumentId: WorkbenchCheckpointFixtures.contractsOrderDocumentID
            )
            vm.showsEditorCaret = true
            return vm
        }

        private func makeModelsRestoredViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .pinnedThirty,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.showsEditorCaret = true
            return vm
        }

        private func makeNavigatorFocusViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: false,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.focusedRegion = .sidebar
            return vm
        }

        private func makeTabContextViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: false,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.openTabContextMenu(for: WorkbenchCheckpointFixtures.orderServiceDocumentID)
            return vm
        }

        private func makePinnedViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true
            )
            return vm
        }

        private func makeTabMovedViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.moveTabLeft(documentId: WorkbenchCheckpointFixtures.modelsOrderDocumentID)
            vm.keyboardFocusedTabId = WorkbenchCheckpointFixtures.modelsOrderDocumentID
            return vm
        }

        private func makeCloseDirtyViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.keyboardFocusedCloseTabId = WorkbenchCheckpointFixtures.orderServiceDocumentID
            return vm
        }

        private func makePendingBackgroundCloseViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.requestCloseTab(WorkbenchCheckpointFixtures.orderServiceDocumentID)
            return vm
        }

        private func makeBackgroundClosedViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: true,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.requestCloseTab(WorkbenchCheckpointFixtures.orderServiceDocumentID)
            vm.confirmDontSaveAndCloseTab()
            vm.showsEditorCaret = true
            return vm
        }

        private func makePropertiesFocusViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isInspectorVisible = true
            vm.setInspectorWidth(336)
            vm.propertiesModel.isFilterFocused = true
            vm.focusedRegion = .inspector
            return vm
        }

        private func makeResizePropertiesViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isInspectorVisible = true
            vm.setInspectorWidth(336)
            vm.propertiesModel.beginKeyboardResize()
            vm.focusedRegion = .inspector
            return vm
        }

        private func makeWiderPropertiesViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isInspectorVisible = true
            vm.setInspectorWidth(376)
            vm.showsEditorCaret = true
            return vm
        }

        private func makeIssuesFocusViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.bottomPanelVisible = true
            vm.bottomPanelHeight = WorkbenchViewModel.checkpointBottomPanelHeight
            vm.activeBottomPanelTab = .issues
            vm.issues = WorkbenchDiagnostic.harborSample
            vm.selectedIssueId = WorkbenchDiagnostic.harborSample.first?.id
            vm.focusedRegion = .bottomPanel
            return vm
        }

        private func makeOutputFocusViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.bottomPanelVisible = true
            vm.bottomPanelHeight = WorkbenchViewModel.checkpointBottomPanelHeight
            vm.activeBottomPanelTab = .build
            vm.outputLines = WorkbenchCheckpointFixtures.outputLines
            vm.focusedRegion = .bottomPanel
            return vm
        }

        private func makeQuitReviewActiveViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: false,
                modelsDirty: true,
                orderServiceDirty: true
            )
            vm.pendingTransition = .saveBeforeQuitting(
                documentId: WorkbenchCheckpointFixtures.modelsOrderDocumentID,
                documentName: "Order.cs",
                relativePath: "Models/Order.cs",
                remainingDirtyCount: 1,
                workspaceName: "Harbor"
            )
            return vm
        }

        private func makeQuitReviewNextViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: false,
                modelsDirty: false,
                orderServiceDirty: true
            )
            vm.pendingTransition = .saveBeforeQuitting(
                documentId: WorkbenchCheckpointFixtures.orderServiceDocumentID,
                documentName: "OrderService.cs",
                relativePath: "Services/OrderService.cs",
                remainingDirtyCount: 0,
                workspaceName: "Harbor"
            )
            return vm
        }

        private func makeQuitCancelledViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeInteractionViewModel(
                tabSet: .standard,
                pinnedOrderService: false,
                modelsDirty: false,
                orderServiceDirty: true
            )
            vm.showsEditorCaret = true
            return vm
        }

        // MARK: - Snapshot helpers

        private func shellView(
            _ viewModel: WorkbenchViewModel,
            showsWorkspaceActionsOnEmpty: Bool = false
        ) -> some View {
            WorkbenchView(
                viewModel: viewModel,
                showsWindowChrome: true,
                statusStripHeight: Self.checkpointStatusHeight,
                usesCheckpointChrome: true,
                onExitFullScreen: {},
                showsWorkspaceActionsOnEmpty: showsWorkspaceActionsOnEmpty,
                onFocusNavigator: { viewModel.focusRegion(.sidebar) }
            )
        }

        private func assertShellScene(
            _ makeViewModel: @MainActor () -> WorkbenchViewModel,
            referenceName: String,
            appearance: NSAppearance.Name,
            showsWorkspaceActionsOnEmpty: Bool = false,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let vm = makeViewModel()
            let report = try harness.assertMatchesReference(
                shellView(vm, showsWorkspaceActionsOnEmpty: showsWorkspaceActionsOnEmpty),
                referenceName: referenceName,
                size: Self.fullSize,
                appearance: appearance,
                minSSIM: Self.minSSIM,
                maxMismatchPercent: Self.maxMismatchPercent,
                sourceLocation: sourceLocation
            )
            printMetrics(referenceName, report)
        }

        private func assertStandalone(
            referenceName: String,
            appearance: NSAppearance.Name,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let view = WorkbenchStandaloneDocumentView(
                document: WorkbenchShellDocumentFixtures.orderDocument(),
                currentLineNumber: 8,
                showsWindowChrome: true,
                isFullScreen: false,
                isWindowActive: true,
                isSearchFocused: true
            )
            let report = try harness.assertMatchesReference(
                view,
                referenceName: referenceName,
                size: Self.standaloneSize,
                appearance: appearance,
                minSSIM: Self.minSSIM,
                maxMismatchPercent: Self.maxMismatchPercent,
                sourceLocation: sourceLocation
            )
            printMetrics(referenceName, report)
        }

        private func printMetrics(_ referenceName: String, _ report: PixelDiffReport) {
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
