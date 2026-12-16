import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Application Shell checkpoint visual snapshots (Boards 10–12)")
    @MainActor
    struct WorkbenchShellCheckpointVisualTests {
        private let harness = VisualSnapshotHarness()
        private static let minSSIM = 0.994
        private static let maxMismatchPercent = 0.3
        private static let fullSize = MinkMetrics.checkpointWorkbenchWindowSize
        private static let compactSize = CGSize(width: 720, height: 480)
        private static let zoomSceneSize = CGSize(width: 720, height: 162)
        private static let checkpointStatusHeight = MinkMetrics.checkpointStatusStripHeight

        // MARK: - 1. Navigator only

        @Test("Shell navigator only dark matches reference (#772–778)")
        func navigatorOnlyDark() throws {
            try assertFullShell(
                WorkbenchCheckpointFixtures.makeViewModel(),
                referenceName: "shell-navigator-only-dark",
                appearance: .darkAqua
            )
        }

        @Test("Shell navigator only light matches reference (#772–778)")
        func navigatorOnlyLight() throws {
            try assertFullShell(
                WorkbenchCheckpointFixtures.makeViewModel(),
                referenceName: "shell-navigator-only-light",
                appearance: .aqua
            )
        }

        // MARK: - 2. Editor only

        @Test("Shell editor only dark matches reference (#776)")
        func editorOnlyDark() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isSidebarVisible = false
            try assertFullShell(vm, referenceName: "shell-editor-only-dark", appearance: .darkAqua)
        }

        @Test("Shell editor only light matches reference (#776)")
        func editorOnlyLight() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isSidebarVisible = false
            try assertFullShell(vm, referenceName: "shell-editor-only-light", appearance: .aqua)
        }

        // MARK: - 3. Inspector open

        @Test("Shell inspector open dark matches reference (#774)")
        func inspectorOpenDark() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isInspectorVisible = true
            vm.setInspectorWidth(WorkbenchPropertiesModel.expandedWidth)
            try assertFullShell(vm, referenceName: "shell-inspector-open-dark", appearance: .darkAqua)
        }

        @Test("Shell inspector open light matches reference (#774)")
        func inspectorOpenLight() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isInspectorVisible = true
            vm.setInspectorWidth(WorkbenchPropertiesModel.expandedWidth)
            try assertFullShell(vm, referenceName: "shell-inspector-open-light", appearance: .aqua)
        }

        // MARK: - 4. Output open

        @Test("Shell output open dark matches reference (#774)")
        func outputOpenDark() throws {
            try assertFullShell(
                makeOutputOpenViewModel(),
                referenceName: "shell-output-open-dark",
                appearance: .darkAqua
            )
        }

        @Test("Shell output open light matches reference (#774)")
        func outputOpenLight() throws {
            try assertFullShell(
                makeOutputOpenViewModel(),
                referenceName: "shell-output-open-light",
                appearance: .aqua
            )
        }

        // MARK: - 5. No document selected

        @Test("Shell no document selected dark matches reference (#777)")
        func noDocumentSelectedDark() throws {
            try assertFullShell(
                WorkbenchCheckpointFixtures.makeNoDocumentViewModel(),
                referenceName: "shell-no-document-selected-dark",
                appearance: .darkAqua
            )
        }

        @Test("Shell no document selected light matches reference (#777)")
        func noDocumentSelectedLight() throws {
            try assertFullShell(
                WorkbenchCheckpointFixtures.makeNoDocumentViewModel(),
                referenceName: "shell-no-document-selected-light",
                appearance: .aqua
            )
        }

        // MARK: - 6. Long workspace name

        @Test("Shell long workspace name dark matches reference (#773)")
        func longWorkspaceNameDark() throws {
            try assertFullShell(
                makeLongTitleViewModel(),
                referenceName: "shell-long-workspace-name-dark",
                appearance: .darkAqua
            )
        }

        @Test("Shell long workspace name light matches reference (#773)")
        func longWorkspaceNameLight() throws {
            try assertFullShell(
                makeLongTitleViewModel(),
                referenceName: "shell-long-workspace-name-light",
                appearance: .aqua
            )
        }

        // MARK: - 7. Status detail

        @Test("Shell status detail dark matches reference (#777)")
        func statusDetailDark() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isSidebarVisible = false
            vm.isStatusDetailOpen = true
            try assertFullShell(vm, referenceName: "shell-status-detail-dark", appearance: .darkAqua)
        }

        @Test("Shell status detail light matches reference (#777)")
        func statusDetailLight() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isSidebarVisible = false
            vm.isStatusDetailOpen = true
            try assertFullShell(vm, referenceName: "shell-status-detail-light", appearance: .aqua)
        }

        // MARK: - 8. Compact navigator

        @Test("Shell compact navigator dark matches reference (#776)")
        func compactNavigatorDark() throws {
            try assertCompact(
                makeCompactNavigatorViewModel(),
                referenceName: "shell-compact-navigator-dark",
                appearance: .darkAqua
            )
        }

        @Test("Shell compact navigator light matches reference (#776)")
        func compactNavigatorLight() throws {
            try assertCompact(
                makeCompactNavigatorViewModel(),
                referenceName: "shell-compact-navigator-light",
                appearance: .aqua
            )
        }

        // MARK: - 9. Compact editor

        @Test("Shell compact editor dark matches reference (#778)")
        func compactEditorDark() throws {
            let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
            vm.isSidebarVisible = false
            try assertCompact(vm, referenceName: "shell-compact-editor-dark", appearance: .darkAqua)
        }

        @Test("Shell compact editor light matches reference (#778)")
        func compactEditorLight() throws {
            let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
            vm.isSidebarVisible = false
            try assertCompact(vm, referenceName: "shell-compact-editor-light", appearance: .aqua)
        }

        // MARK: - 10. Compact actions

        @Test("Shell compact actions dark matches reference (#778)")
        func compactActionsDark() throws {
            let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
            vm.isSidebarVisible = false
            vm.isOverflowMenuOpen = true
            try assertCompact(
                vm,
                referenceName: "shell-compact-actions-dark",
                appearance: .darkAqua,
                highlightedOverflowAction: .runDestination
            )
        }

        @Test("Shell compact actions light matches reference (#778)")
        func compactActionsLight() throws {
            let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
            vm.isSidebarVisible = false
            vm.isOverflowMenuOpen = true
            try assertCompact(
                vm,
                referenceName: "shell-compact-actions-light",
                appearance: .aqua,
                highlightedOverflowAction: .runDestination
            )
        }

        // MARK: - 11. Run unavailable

        @Test("Shell run unavailable dark matches reference (#775)")
        func runUnavailableDark() throws {
            try assertCompact(
                makeRunUnavailableViewModel(),
                referenceName: "shell-run-unavailable-dark",
                appearance: .darkAqua
            )
        }

        @Test("Shell run unavailable light matches reference (#775)")
        func runUnavailableLight() throws {
            try assertCompact(
                makeRunUnavailableViewModel(),
                referenceName: "shell-run-unavailable-light",
                appearance: .aqua
            )
        }

        // MARK: - 12. Full Screen · Navigator

        @Test("Shell full screen navigator dark matches reference (#773)")
        func fullScreenNavigatorDark() throws {
            try assertFullShell(
                WorkbenchCheckpointFixtures.makeViewModel(),
                referenceName: "shell-fullscreen-navigator-dark",
                appearance: .darkAqua,
                isFullScreen: true
            )
        }

        @Test("Shell full screen navigator light matches reference (#773)")
        func fullScreenNavigatorLight() throws {
            try assertFullShell(
                WorkbenchCheckpointFixtures.makeViewModel(),
                referenceName: "shell-fullscreen-navigator-light",
                appearance: .aqua,
                isFullScreen: true
            )
        }

        // MARK: - 13. Full Screen · Editor only

        @Test("Shell full screen editor only dark matches reference (#773)")
        func fullScreenEditorOnlyDark() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isSidebarVisible = false
            try assertFullShell(
                vm,
                referenceName: "shell-fullscreen-editor-only-dark",
                appearance: .darkAqua,
                isFullScreen: true
            )
        }

        @Test("Shell full screen editor only light matches reference (#773)")
        func fullScreenEditorOnlyLight() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isSidebarVisible = false
            try assertFullShell(
                vm,
                referenceName: "shell-fullscreen-editor-only-light",
                appearance: .aqua,
                isFullScreen: true
            )
        }

        // MARK: - 14. Full Screen · Navigator and Output

        @Test("Shell full screen output dark matches reference (#773)")
        func fullScreenOutputDark() throws {
            try assertFullShell(
                makeOutputOpenViewModel(),
                referenceName: "shell-fullscreen-output-dark",
                appearance: .darkAqua,
                isFullScreen: true,
                chromeCornerRadius: 0
            )
        }

        @Test("Shell full screen output light matches reference (#773)")
        func fullScreenOutputLight() throws {
            try assertFullShell(
                makeOutputOpenViewModel(),
                referenceName: "shell-fullscreen-output-light",
                appearance: .aqua,
                isFullScreen: true,
                chromeCornerRadius: 0
            )
        }

        // MARK: - 15. Status / Zoom popover

        @Test("Status zoom popover dark matches reference (#775–777)")
        func statusZoomPopoverDark() throws {
            try assertZoomScene(
                makeZoomPopoverViewModel(),
                referenceName: "status-zoom-popover-dark",
                appearance: .darkAqua
            )
        }

        @Test("Status zoom popover light matches reference (#775–777)")
        func statusZoomPopoverLight() throws {
            try assertZoomScene(
                makeZoomPopoverViewModel(),
                referenceName: "status-zoom-popover-light",
                appearance: .aqua
            )
        }

        // MARK: - Scenario builders

        private func makeOutputOpenViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.bottomPanelVisible = true
            vm.bottomPanelHeight = WorkbenchViewModel.checkpointBottomPanelHeight
            vm.activeBottomPanelTab = .build
            vm.outputLines = WorkbenchCheckpointFixtures.outputLines
            return vm
        }

        private func makeLongTitleViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeViewModel(
                workspaceTitle: WorkbenchCheckpointFixtures.longWorkspaceTitle
            )
            vm.isWorkspaceTitleTooltipVisible = true
            return vm
        }

        private func makeCompactNavigatorViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
            vm.isSidebarVisible = true
            return vm
        }

        private func makeRunUnavailableViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
            vm.isSidebarVisible = false
            vm.setRunAvailable(false)
            vm.isRunUnavailablePopoverOpen = true
            return vm
        }

        private func makeZoomPopoverViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchCheckpointFixtures.makeCompactViewModel()
            vm.appZoomPercent = 110
            vm.editorZoomPercent = 125
            vm.isZoomPopoverOpen = true
            return vm
        }

        // MARK: - Snapshot helpers

        private func shellView(
            _ viewModel: WorkbenchViewModel,
            isFullScreen: Bool = false,
            chromeCornerRadius: CGFloat? = nil
        ) -> some View {
            WorkbenchView(
                viewModel: viewModel,
                showsWindowChrome: true,
                isFullScreen: isFullScreen,
                statusStripHeight: Self.checkpointStatusHeight,
                usesCheckpointChrome: true,
                chromeCornerRadius: chromeCornerRadius,
                onExitFullScreen: {}
            )
        }

        private func assertFullShell(
            _ viewModel: WorkbenchViewModel,
            referenceName: String,
            appearance: NSAppearance.Name,
            isFullScreen: Bool = false,
            chromeCornerRadius: CGFloat? = nil,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let report = try harness.assertMatchesReference(
                shellView(
                    viewModel,
                    isFullScreen: isFullScreen,
                    chromeCornerRadius: chromeCornerRadius
                ),
                referenceName: referenceName,
                size: Self.fullSize,
                appearance: appearance,
                minSSIM: Self.minSSIM,
                maxMismatchPercent: Self.maxMismatchPercent,
                sourceLocation: sourceLocation
            )
            printMetrics(referenceName, report)
        }

        private func assertCompact(
            _ viewModel: WorkbenchViewModel,
            referenceName: String,
            appearance: NSAppearance.Name,
            highlightedOverflowAction: WorkbenchOverflowAction? = .runDestination,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let report = try harness.assertMatchesReference(
                WorkbenchCheckpointNarrowShellView(
                    viewModel: viewModel,
                    showsWindowChrome: true,
                    highlightedOverflowAction: highlightedOverflowAction
                ),
                referenceName: referenceName,
                size: Self.compactSize,
                appearance: appearance,
                minSSIM: Self.minSSIM,
                maxMismatchPercent: Self.maxMismatchPercent,
                sourceLocation: sourceLocation
            )
            printMetrics(referenceName, report)
        }

        private func assertZoomScene(
            _ viewModel: WorkbenchViewModel,
            referenceName: String,
            appearance: NSAppearance.Name,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws {
            let report = try harness.assertMatchesReference(
                WorkbenchZoomPopoverSceneView(viewModel: viewModel),
                referenceName: referenceName,
                size: Self.zoomSceneSize,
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
