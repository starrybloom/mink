import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Workbench shell modes & Domain 12 visual snapshots")
    @MainActor
    struct WorkbenchShellModesVisualTests {
        private let harness = VisualSnapshotHarness()
        private static let minSSIM = 0.994
        private static let maxMismatchPercent = 0.3
        private static let maxRawMismatchPercent = 2.0

        // MARK: - Domain 12 Visual Snapshots

        @Test("Narrow workbench dark matches reference (#778)")
        func narrowDark() throws {
            try assertSnapshot(
                WorkbenchNarrowShellView(isOverflowMenuOpen: false),
                referenceName: "workbench-narrow-dark",
                size: WorkbenchWindowMode.narrow.referenceWindowSize,
                appearance: .darkAqua
            )
        }

        @Test("Narrow workbench light matches reference (#778)")
        func narrowLight() throws {
            try assertSnapshot(
                WorkbenchNarrowShellView(isOverflowMenuOpen: false),
                referenceName: "workbench-narrow-light",
                size: WorkbenchWindowMode.narrow.referenceWindowSize,
                appearance: .aqua
            )
        }

        @Test("Narrow workbench overflow dark matches reference (#775-778)")
        func narrowOverflowDark() throws {
            try assertSnapshot(
                WorkbenchNarrowShellView(isOverflowMenuOpen: true),
                referenceName: "workbench-narrow-overflow-dark",
                size: WorkbenchWindowMode.narrow.referenceWindowSize,
                appearance: .darkAqua
            )
        }

        @Test("Narrow workbench overflow light matches reference (#775-778)")
        func narrowOverflowLight() throws {
            try assertSnapshot(
                WorkbenchNarrowShellView(isOverflowMenuOpen: true),
                referenceName: "workbench-narrow-overflow-light",
                size: WorkbenchWindowMode.narrow.referenceWindowSize,
                appearance: .aqua
            )
        }

        @Test("Standalone document dark matches reference (#772, #777, #804)")
        func standaloneDocumentDark() throws {
            try assertSnapshot(
                WorkbenchStandaloneDocumentView(),
                referenceName: "workbench-standalone-document-dark",
                size: WorkbenchWindowMode.standalone.referenceWindowSize,
                appearance: .darkAqua
            )
        }

        @Test("Standalone document light matches reference (#772, #777, #804)")
        func standaloneDocumentLight() throws {
            try assertSnapshot(
                WorkbenchStandaloneDocumentView(),
                referenceName: "workbench-standalone-document-light",
                size: WorkbenchWindowMode.standalone.referenceWindowSize,
                appearance: .aqua
            )
        }

        @Test("Empty workspace dark matches reference (#775-776)")
        func emptyWorkspaceDark() throws {
            try assertSnapshot(
                WorkbenchEmptyWorkspaceView(),
                referenceName: "workbench-empty-workspace-dark",
                size: WorkbenchWindowMode.emptyWorkspace.referenceWindowSize,
                appearance: .darkAqua
            )
        }

        @Test("Empty workspace light matches reference (#775-776)")
        func emptyWorkspaceLight() throws {
            try assertSnapshot(
                WorkbenchEmptyWorkspaceView(),
                referenceName: "workbench-empty-workspace-light",
                size: WorkbenchWindowMode.emptyWorkspace.referenceWindowSize,
                appearance: .aqua
            )
        }

        // MARK: - Unit tests: WorkbenchWindowMode

        @Test("WorkbenchWindowMode encodes DESIGN.md reference sizes and chrome rules")
        func windowModeGeometryAndChromeRules() {
            #expect(WorkbenchWindowMode.allCases.count == 6)

            #expect(WorkbenchWindowMode.windowed.referenceWindowSize == CGSize(width: 1440, height: 1124))
            #expect(WorkbenchWindowMode.narrow.referenceWindowSize == CGSize(width: 720, height: 480))
            #expect(WorkbenchWindowMode.zoom.referenceWindowSize == CGSize(width: 1792, height: 1124))
            #expect(WorkbenchWindowMode.zoom.referenceDisplaySize == CGSize(width: 1792, height: 1152))
            #expect(WorkbenchWindowMode.fullScreen.referenceWindowSize == CGSize(width: 1792, height: 1152))
            #expect(WorkbenchWindowMode.standalone.referenceWindowSize == CGSize(width: 940, height: 660))
            #expect(WorkbenchWindowMode.emptyWorkspace.referenceWindowSize == CGSize(width: 940, height: 560))

            // Full Screen hides menu bar & traffic lights at rest and exposes Exit Full Screen
            #expect(WorkbenchWindowMode.fullScreen.showsWindowChrome == false)
            #expect(WorkbenchWindowMode.fullScreen.showsTrafficLightsAtRest == false)
            #expect(WorkbenchWindowMode.fullScreen.showsMenuBarAtRest == false)
            #expect(WorkbenchWindowMode.fullScreen.showsExitFullScreenControl == true)
            #expect(WorkbenchWindowMode.fullScreen.menuBarHeight == 0)
            #expect(WorkbenchWindowMode.fullScreen.cornerRadius == 0)
            #expect(WorkbenchWindowMode.fullScreen.showsStatusStrip == true)

            // Zoom retains menu bar & traffic lights
            #expect(WorkbenchWindowMode.zoom.showsWindowChrome == true)
            #expect(WorkbenchWindowMode.zoom.showsTrafficLightsAtRest == true)
            #expect(WorkbenchWindowMode.zoom.showsMenuBarAtRest == true)
            #expect(WorkbenchWindowMode.zoom.menuBarHeight == 28)
            #expect(WorkbenchWindowMode.zoom.referenceCenterWidth == 1448)

            // Narrow collapses side panels and switches to compact toolbar
            #expect(WorkbenchWindowMode.narrow.showsToolRails == false)
            #expect(WorkbenchWindowMode.narrow.showsNavigatorByDefault == false)
            #expect(WorkbenchWindowMode.narrow.usesCompactToolbar == true)
            #expect(WorkbenchWindowMode.narrow.showsBuildAndRunControls == true)
            #expect(WorkbenchWindowMode.narrow.showsDocumentTabStrip == true)

            // Standalone omits solution tree, sidebar toggle, and build/run controls
            #expect(WorkbenchWindowMode.standalone.supportsSolutionTree == false)
            #expect(WorkbenchWindowMode.standalone.showsLeadingSidebarToggle == false)
            #expect(WorkbenchWindowMode.standalone.showsBuildAndRunControls == false)
            #expect(WorkbenchWindowMode.standalone.showsDocumentTabStrip == false)
            #expect(WorkbenchWindowMode.standalone.showsStatusStrip == true)

            // Empty workspace omits solution tree, build controls, and status strip
            #expect(WorkbenchWindowMode.emptyWorkspace.supportsSolutionTree == false)
            #expect(WorkbenchWindowMode.emptyWorkspace.showsLeadingSidebarToggle == true)
            #expect(WorkbenchWindowMode.emptyWorkspace.showsBuildAndRunControls == false)
            #expect(WorkbenchWindowMode.emptyWorkspace.showsStatusStrip == false)
            #expect(WorkbenchWindowMode.emptyWorkspace.statusStripHeight == 0)

            // Mode recommendations
            #expect(
                WorkbenchWindowMode.recommendedMode(
                    forWidth: 1440,
                    hasWorkspace: true,
                    hasActiveDocument: true
                ) == .windowed
            )
            #expect(
                WorkbenchWindowMode.recommendedMode(
                    forWidth: 720,
                    hasWorkspace: true,
                    hasActiveDocument: true
                ) == .narrow
            )
            #expect(
                WorkbenchWindowMode.recommendedMode(
                    forWidth: 1792,
                    hasWorkspace: true,
                    hasActiveDocument: true,
                    isFullScreen: true
                ) == .fullScreen
            )
            #expect(
                WorkbenchWindowMode.recommendedMode(
                    forWidth: 1792,
                    hasWorkspace: true,
                    hasActiveDocument: true,
                    isZoomed: true
                ) == .zoom
            )
            #expect(
                WorkbenchWindowMode.recommendedMode(
                    forWidth: 940,
                    hasWorkspace: false,
                    hasActiveDocument: true
                ) == .standalone
            )
            #expect(
                WorkbenchWindowMode.recommendedMode(
                    forWidth: 940,
                    hasWorkspace: false,
                    hasActiveDocument: false
                ) == .emptyWorkspace
            )
        }

        // MARK: - Unit & Accessibility Tests: Toolbar Toggles & Full Screen Exit

        @Test("WorkbenchToolbarView exposes shell toggles, Full Screen exit, and invokes callbacks (#775-776)")
        func toolbarShellTogglesAndCallbacks() throws {
            let vm = SampleHarborWorkspace.makeToolbarViewModel(runState: .ready)
            var sidebarToggled = 0
            var inspectorToggled = 0
            var overflowTapped = 0
            var exitedFullScreen = 0

            let toolbar = WorkbenchToolbarView(
                viewModel: vm,
                showsShellToggles: true,
                isFullScreen: true,
                isInspectorVisible: true,
                onToggleSidebar: { sidebarToggled += 1 },
                onToggleInspector: { inspectorToggled += 1 },
                onOverflowTapped: { overflowTapped += 1 },
                onExitFullScreen: { exitedFullScreen += 1 }
            )

            let helper = AccessibilityAuditHelper(
                rootView: toolbar,
                size: CGSize(width: 1280, height: 52)
            )
            let elements = helper.snapshotElements()
            let ids = Set(elements.compactMap(\.identifier))

            #expect(ids.contains("workbench.toolbar.exitFullScreen"))
            #expect(ids.contains("workbench.toolbar.toggleSidebar"))
            #expect(ids.contains("workbench.toolbar.toggleInspector"))
            #expect(ids.contains("workbench.toolbar.overflow"))
            #expect(ids.contains("workbench.toolbar.search"))

            let byID = Dictionary(
                elements.compactMap { elem in elem.identifier.map { ($0, elem) } },
                uniquingKeysWith: { first, _ in first }
            )
            #expect(byID["workbench.toolbar.exitFullScreen"]?.label == "Exit Full Screen")
            #expect(byID["workbench.toolbar.toggleSidebar"]?.label == "Hide Navigator")
            #expect(byID["workbench.toolbar.toggleInspector"]?.label == "Hide Inspector")
            #expect(byID["workbench.toolbar.overflow"]?.label == "More Toolbar Actions")

            // Verify non-overlapping trailing order: search < toggleInspector < overflow
            let searchFrame = try #require(byID["workbench.toolbar.search"]?.frame)
            let inspectorFrame = try #require(byID["workbench.toolbar.toggleInspector"]?.frame)
            let overflowFrame = try #require(byID["workbench.toolbar.overflow"]?.frame)
            #expect(searchFrame.maxX <= inspectorFrame.minX)
            #expect(inspectorFrame.maxX <= overflowFrame.minX)

            // Verify callbacks fire cleanly
            toolbar.onToggleSidebar?()
            toolbar.onToggleInspector?()
            toolbar.onOverflowTapped?()
            toolbar.onExitFullScreen?()

            #expect(sidebarToggled == 1)
            #expect(inspectorToggled == 1)
            #expect(overflowTapped == 1)
            #expect(exitedFullScreen == 1)

            helper.window.orderOut(nil)
            helper.window.close()
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        // MARK: - Unit & Accessibility Tests: Overflow Menu & Shell Modes

        @Test("Overflow menu exposes all six commands, dynamic toggle labels, and callbacks")
        func overflowMenuActionsAndLabels() {
            #expect(WorkbenchOverflowAction.allCases == [
                .runDestination,
                .switchBranch,
                .toggleNavigator,
                .toggleInspector,
                .toggleTerminal,
                .customizeToolbar,
            ])

            #expect(WorkbenchOverflowAction.toggleNavigator.title(isNavigatorVisible: false) == "Show Navigator")
            #expect(WorkbenchOverflowAction.toggleNavigator.title(isNavigatorVisible: true) == "Hide Navigator")
            #expect(WorkbenchOverflowAction.toggleInspector.title(isInspectorVisible: false) == "Show Inspector")
            #expect(WorkbenchOverflowAction.toggleInspector.title(isInspectorVisible: true) == "Hide Inspector")
            #expect(WorkbenchOverflowAction.toggleTerminal.title(isTerminalVisible: false) == "Show Terminal")
            #expect(WorkbenchOverflowAction.toggleTerminal.title(isTerminalVisible: true) == "Hide Terminal")

            var selectedActions: [WorkbenchOverflowAction] = []
            let menu = WorkbenchToolbarOverflowMenuView(
                destinationName: "My Mac",
                onSelectAction: { selectedActions.append($0) }
            )

            #expect(menu.highlightedAction == nil)
            let elements = AccessibilityAuditHelper.audit(
                menu,
                size: WorkbenchToolbarOverflowMenuView.referenceSize
            )
            let ids = Set(elements.compactMap(\.identifier))
            for action in WorkbenchOverflowAction.allCases {
                #expect(ids.contains(action.accessibilityIdentifier))
                menu.onSelectAction?(action)
            }
            #expect(selectedActions == WorkbenchOverflowAction.allCases)
        }

        @Test("Domain 12 shell modes expose required controls and omit disallowed controls")
        func domain12ShellAccessibilityAudit() {
            // Narrow shell with overflow open
            let narrowElements = AccessibilityAuditHelper.audit(
                WorkbenchNarrowShellView(isOverflowMenuOpen: true),
                size: WorkbenchWindowMode.narrow.referenceWindowSize
            )
            let narrowIDs = Set(narrowElements.compactMap(\.identifier))
            #expect(narrowIDs.contains("workbench.compactToolbar.toggleSidebar"))
            #expect(narrowIDs.contains("workbench.compactToolbar.target"))
            #expect(narrowIDs.contains("workbench.compactToolbar.config"))
            #expect(narrowIDs.contains("workbench.compactToolbar.build"))
            #expect(narrowIDs.contains("workbench.compactToolbar.run"))
            #expect(narrowIDs.contains("workbench.compactToolbar.search"))
            #expect(narrowIDs.contains("workbench.compactToolbar.overflow"))
            #expect(narrowIDs.contains("workbench.narrow.tab.Order.cs"))
            #expect(narrowIDs.contains("workbench.overflow.runDestination"))
            #expect(narrowIDs.contains("workbench.overflow.switchBranch"))

            // Standalone document: no sidebar toggle, no build/run controls
            let standaloneElements = AccessibilityAuditHelper.audit(
                WorkbenchStandaloneDocumentView(),
                size: WorkbenchWindowMode.standalone.referenceWindowSize
            )
            let standaloneIDs = Set(standaloneElements.compactMap(\.identifier))
            #expect(standaloneIDs.contains("workbench.standalone.documentMenu"))
            #expect(standaloneIDs.contains("workbench.standalone.search"))
            #expect(standaloneIDs.contains("workbench.standalone.overflow"))
            #expect(standaloneIDs.contains("workbench.standalone.status.document"))
            #expect(standaloneIDs.contains("workbench.standalone.status.cursor"))
            #expect(!standaloneIDs.contains("workbench.compactToolbar.run"))
            #expect(!standaloneIDs.contains("workbench.toolbar.run"))

            // Empty workspace: offers Open Project, Open File, New File; no inactive build controls
            var openProjectCount = 0
            var openFileCount = 0
            var newFileCount = 0
            let emptyView = WorkbenchEmptyWorkspaceView(
                onOpenProject: { openProjectCount += 1 },
                onOpenFile: { openFileCount += 1 },
                onNewFile: { newFileCount += 1 }
            )
            let emptyElements = AccessibilityAuditHelper.audit(
                emptyView,
                size: WorkbenchWindowMode.emptyWorkspace.referenceWindowSize
            )
            let emptyIDs = Set(emptyElements.compactMap(\.identifier))
            #expect(emptyIDs.contains("workbench.emptyWorkspace.toggleSidebar"))
            #expect(emptyIDs.contains("workbench.emptyWorkspace.openProject"))
            #expect(emptyIDs.contains("workbench.emptyWorkspace.openFile"))
            #expect(emptyIDs.contains("workbench.emptyWorkspace.newFile"))
            #expect(emptyIDs.contains("workbench.emptyWorkspace.search"))
            #expect(emptyIDs.contains("workbench.emptyWorkspace.overflow"))
            #expect(!emptyIDs.contains("workbench.compactToolbar.build"))
            #expect(!emptyIDs.contains("workbench.compactToolbar.run"))

            emptyView.onOpenProject?()
            emptyView.onOpenFile?()
            emptyView.onNewFile?()
            #expect(openProjectCount == 1)
            #expect(openFileCount == 1)
            #expect(newFileCount == 1)
        }

        // MARK: - Helpers

        private func assertSnapshot<V: View>(
            _ view: V,
            referenceName: String,
            size: CGSize,
            appearance: NSAppearance.Name
        ) throws {
            let report = try harness.assertMatchesReference(
                view,
                referenceName: referenceName,
                size: size,
                appearance: appearance,
                minSSIM: Self.minSSIM,
                maxMismatchPercent: Self.maxMismatchPercent,
                maxRawMismatchPercent: Self.maxRawMismatchPercent
            )
            AccessibilityAuditHelper.drainMainRunLoopStop()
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
