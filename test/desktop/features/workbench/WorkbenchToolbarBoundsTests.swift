import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Workbench toolbar bounds, targetless placement and live 52pt mode")
    @MainActor
    struct WorkbenchToolbarBoundsTests {
        private static let targetlessExplanation =
            "Select an executable project to build and run this target."

        // MARK: - Helpers

        private func auditRelative<V: View>(
            _ view: V,
            size: CGSize
        ) -> (elements: [AccessibleElementSnapshot], windowFrame: CGRect) {
            let helper = AccessibilityAuditHelper(rootView: view, size: size)
            let windowFrame = helper.window.frame
            let elements = helper.snapshotElements()
            helper.window.orderOut(nil)
            helper.window.close()
            AccessibilityAuditHelper.drainMainRunLoopStop()
            return (elements, windowFrame)
        }

        private func byIdentifier(
            _ elements: [AccessibleElementSnapshot]
        ) -> [String: AccessibleElementSnapshot] {
            Dictionary(
                elements.compactMap { element in
                    element.identifier.map { ($0, element) }
                },
                uniquingKeysWith: { first, _ in first }
            )
        }

        private func relativeFrame(
            _ element: AccessibleElementSnapshot,
            in windowFrame: CGRect
        ) -> CGRect {
            CGRect(
                x: element.frame.minX - windowFrame.minX,
                y: element.frame.minY - windowFrame.minY,
                width: element.frame.width,
                height: element.frame.height
            )
        }

        private func assertWithinToolbar(
            _ element: AccessibleElementSnapshot,
            in windowFrame: CGRect,
            width: CGFloat,
            toolbarHeight: CGFloat = 52
        ) {
            let frame = relativeFrame(element, in: windowFrame)
            #expect(frame.minX >= -1, "\(element.identifier ?? "") overflows leading edge")
            #expect(frame.maxX <= width + 1, "\(element.identifier ?? "") overflows trailing edge")
            #expect(frame.minY >= -1, "\(element.identifier ?? "") overflows bottom edge")
            #expect(frame.maxY <= windowFrame.height + 1, "\(element.identifier ?? "") overflows top edge")
            #expect(
                abs(element.frame.midY - (windowFrame.maxY - toolbarHeight / 2)) <= 3,
                "\(element.identifier ?? "") is not vertically centered in the toolbar"
            )
        }

        private func targetlessViewModel() -> WorkbenchViewModel {
            let vm = WorkbenchViewModel()
            vm.workspaceTitle = "Scratch"
            vm.branchName = ""
            vm.targetName = ""
            vm.destinationName = ""
            return vm
        }

        // MARK: - #775 / #769: targetless and unavailable actions

        @Test("Targetless live 52pt toolbar disables Build and Run, explains why, and keeps trailing controls reachable (#775, #769, #778)")
        func targetlessWindowToolbarDisablesBuildAndRun() throws {
            let vm = targetlessViewModel()
            let width: CGFloat = 1080
            let result = auditRelative(
                WorkbenchToolbarView(
                    viewModel: vm,
                    showsShellToggles: true,
                    isWindowToolbar: true,
                    toolbarHeight: WorkbenchToolbarView.liveToolbarHeight
                ),
                size: CGSize(width: width, height: WorkbenchToolbarView.liveToolbarHeight)
            )
            let elements = byIdentifier(result.elements)
            let build = try #require(elements["workbench.toolbar.build"])
            let run = try #require(elements["workbench.toolbar.run"])
            let search = try #require(elements["workbench.toolbar.search"])
            let overflow = try #require(elements["workbench.toolbar.overflow"])

            #expect(byIdentifier(result.elements)["workbench.toolbar.branch"] == nil)
            #expect(byIdentifier(result.elements)["workbench.toolbar.target"] == nil)
            #expect(byIdentifier(result.elements)["workbench.toolbar.destination"] == nil)
            #expect(byIdentifier(result.elements)["workbench.toolbar.toggleSidebar"] == nil)
            #expect(byIdentifier(result.elements)["workbench.toolbar.toggleInspector"] == nil)

            #expect(!build.isEnabled)
            #expect(!run.isEnabled)
            #expect(search.isEnabled)
            #expect((build.value ?? "").contains(Self.targetlessExplanation))
            #expect((run.value ?? "").contains(Self.targetlessExplanation))

            let runFrame = relativeFrame(run, in: result.windowFrame)
            let searchFrame = relativeFrame(search, in: result.windowFrame)
            let overflowFrame = relativeFrame(overflow, in: result.windowFrame)

            // Targetless placement centers the compact configuration and run
            // group on the full window (#778).
            let expectedRunCenter = width / 2 + 146
            #expect(abs(runFrame.midX - expectedRunCenter) <= 4)
            #expect(runFrame.maxX <= searchFrame.minX)
            #expect(searchFrame.maxX <= overflowFrame.minX)

            for element in [build, run, search, overflow] {
                assertWithinToolbar(element, in: result.windowFrame, width: width)
            }
            #expect(WorkbenchToolbarView.liveToolbarHeight == 52)
        }

        @Test("Unavailable live toolbar disables Build and Run but keeps target metadata (#775, #769)")
        func unavailableRunStateDisablesActionsWithReason() throws {
            let vm = SampleHarborWorkspace.makeToolbarViewModel(runState: .ready)
            vm.setRunAvailable(false, reason: "No executable project in this solution.")
            let result = auditRelative(
                WorkbenchToolbarView(
                    viewModel: vm,
                    isWindowToolbar: true,
                    toolbarHeight: WorkbenchToolbarView.liveToolbarHeight
                ),
                size: CGSize(width: 1136, height: WorkbenchToolbarView.liveToolbarHeight)
            )
            let elements = byIdentifier(result.elements)
            let build = try #require(elements["workbench.toolbar.build"])
            let run = try #require(elements["workbench.toolbar.run"])
            let search = try #require(elements["workbench.toolbar.search"])
            let target = try #require(elements["workbench.toolbar.target"])

            #expect(!build.isEnabled)
            #expect(!run.isEnabled)
            #expect(search.isEnabled)
            #expect(target.isEnabled)
            #expect((build.value ?? "").contains("No executable project in this solution."))
            #expect((run.value ?? "").contains("No executable project in this solution."))

            let runFrame = relativeFrame(run, in: result.windowFrame)
            let searchFrame = relativeFrame(search, in: result.windowFrame)
            #expect(runFrame.maxX < searchFrame.minX)
            for element in [build, run, search, target] {
                assertWithinToolbar(element, in: result.windowFrame, width: 1136)
            }
        }

        @Test("Available 52pt live toolbar keeps Build and Run enabled and vertically centered (#775)")
        func live40PointToolbarKeepsActionsAvailable() throws {
            let vm = SampleHarborWorkspace.makeToolbarViewModel(runState: .ready)
            let result = auditRelative(
                WorkbenchToolbarView(
                    viewModel: vm,
                    showsShellToggles: true,
                    isWindowToolbar: true,
                    toolbarHeight: WorkbenchToolbarView.liveToolbarHeight
                ),
                size: CGSize(width: 1280, height: WorkbenchToolbarView.liveToolbarHeight)
            )
            let elements = byIdentifier(result.elements)
            let build = try #require(elements["workbench.toolbar.build"])
            let run = try #require(elements["workbench.toolbar.run"])
            let target = try #require(elements["workbench.toolbar.target"])
            let destination = try #require(elements["workbench.toolbar.destination"])
            let search = try #require(elements["workbench.toolbar.search"])

            #expect(build.isEnabled)
            #expect(run.isEnabled)
            #expect(target.isEnabled)
            #expect(destination.isEnabled)
            #expect((build.value ?? "").isEmpty)

            let targetFrame = relativeFrame(target, in: result.windowFrame)
            let searchFrame = relativeFrame(search, in: result.windowFrame)
            #expect(targetFrame.maxX < searchFrame.minX)
            for element in [build, run, target, destination, search] {
                assertWithinToolbar(element, in: result.windowFrame, width: 1280)
            }
        }

        // MARK: - #775 / #778: compact toolbar 40pt and targetless state

        @Test("Compact live 40pt toolbar disables targetless Build and Run and centers its controls (#775, #778)")
        func compactTargetlessToolbarDisablesBuildAndRun() throws {
            let width: CGFloat = 720
            let vm = targetlessViewModel()
            vm.setRunAvailable(false, reason: Self.targetlessExplanation)
            let compact = WorkbenchCheckpointCompactToolbarView(
                viewModel: vm,
                showsTrafficLights: false
            )
            let result = auditRelative(
                compact,
                size: CGSize(width: width, height: WorkbenchCheckpointCompactToolbarView.height)
            )
            let elements = byIdentifier(result.elements)
            let build = try #require(elements["workbench.compactToolbar.build"])
            let run = try #require(elements["workbench.compactToolbar.run"])
            let search = try #require(elements["workbench.compactToolbar.search"])
            let toggle = try #require(elements["workbench.compactToolbar.toggleSidebar"])
            let overflow = try #require(elements["workbench.compactToolbar.overflow"])
            let status = try #require(elements["workbench.compactToolbar.status"])

            #expect(!build.isEnabled)
            #expect(!run.isEnabled)
            #expect(search.isEnabled)
            #expect(toggle.isEnabled)
            #expect((build.value ?? "").contains(Self.targetlessExplanation))
            #expect((run.value ?? "").contains(Self.targetlessExplanation))
            #expect(status.label == "Run status Unavailable")
            #expect(elements["workbench.compactToolbar.branch"] == nil)

            let searchFrame = relativeFrame(search, in: result.windowFrame)
            let overflowFrame = relativeFrame(overflow, in: result.windowFrame)
            #expect(searchFrame.maxX <= overflowFrame.minX)
            for element in [build, run, search, toggle, overflow] {
                assertWithinToolbar(
                    element,
                    in: result.windowFrame,
                    width: width,
                    toolbarHeight: WorkbenchCheckpointCompactToolbarView.height
                )
            }
            #expect(WorkbenchCheckpointCompactToolbarView.height == 40)
            #expect(WorkbenchCompactToolbarView.liveToolbarHeight == 40)
        }

        @Test("Checkpoint compact toolbar disables targetless and unavailable Build and Run with a reason (#775, #769)")
        func checkpointCompactToolbarDisablesActions() throws {
            let targetless = WorkbenchCheckpointFixtures.makeCompactViewModel()
            targetless.targetName = ""
            let targetlessResult = auditRelative(
                WorkbenchCheckpointCompactToolbarView(viewModel: targetless),
                size: CGSize(width: 720, height: 40)
            )
            let targetlessElements = byIdentifier(targetlessResult.elements)
            let targetlessBuild = try #require(targetlessElements["workbench.compactToolbar.build"])
            let targetlessRun = try #require(targetlessElements["workbench.compactToolbar.run"])
            #expect(!targetlessBuild.isEnabled)
            #expect(!targetlessRun.isEnabled)
            #expect((targetlessBuild.value ?? "").contains(Self.targetlessExplanation))
            #expect((targetlessRun.value ?? "").contains(Self.targetlessExplanation))

            let unavailable = WorkbenchCheckpointFixtures.makeCompactViewModel()
            unavailable.setRunAvailable(false, reason: "No executable project in this solution.")
            let unavailableResult = auditRelative(
                WorkbenchCheckpointCompactToolbarView(viewModel: unavailable),
                size: CGSize(width: 720, height: 40)
            )
            let unavailableElements = byIdentifier(unavailableResult.elements)
            let unavailableBuild = try #require(unavailableElements["workbench.compactToolbar.build"])
            let unavailableRun = try #require(unavailableElements["workbench.compactToolbar.run"])
            #expect(!unavailableBuild.isEnabled)
            #expect(!unavailableRun.isEnabled)
            #expect((unavailableBuild.value ?? "").contains("No executable project in this solution."))
            #expect((unavailableRun.value ?? "").contains("No executable project in this solution."))

            let available = WorkbenchCheckpointFixtures.makeCompactViewModel()
            let availableResult = auditRelative(
                WorkbenchCheckpointCompactToolbarView(viewModel: available),
                size: CGSize(width: 720, height: 40)
            )
            let availableElements = byIdentifier(availableResult.elements)
            #expect(availableElements["workbench.compactToolbar.build"]?.isEnabled == true)
            #expect(availableElements["workbench.compactToolbar.run"]?.isEnabled == true)
        }

        // MARK: - #773: standalone title bounds

        @Test("Standalone long title stays clear of traffic lights, Search and More at minimum width (#773)")
        func standaloneLongTitleStaysBoundedAtMinimumWidth() throws {
            let longName = "HarborEnterpriseFulfillmentOrderProcessingService.cs"
            let document = WorkbenchDocument(
                id: longName,
                fileName: longName,
                iconKind: .fileCode,
                language: "C#"
            )
            let width: CGFloat = 720
            let result = auditRelative(
                WorkbenchStandaloneDocumentView(
                    document: document,
                    toolbarHeight: WorkbenchStandaloneDocumentView.liveToolbarHeight
                ),
                size: CGSize(width: width, height: 480)
            )
            let elements = byIdentifier(result.elements)
            let menu = try #require(elements["workbench.standalone.documentMenu"])
            let search = try #require(elements["workbench.standalone.search"])
            let overflow = try #require(elements["workbench.standalone.overflow"])

            #expect((menu.label ?? "").contains(longName))
            let menuFrame = relativeFrame(menu, in: result.windowFrame)
            let searchFrame = relativeFrame(search, in: result.windowFrame)
            let overflowFrame = relativeFrame(overflow, in: result.windowFrame)

            // Window buttons occupy x = 19...71; the document menu hover/hit
            // target starts at x = 84 and the title is truncated before Search.
            #expect(menuFrame.minX >= 80)
            #expect(menuFrame.maxX <= searchFrame.minX)
            #expect(searchFrame.maxX <= overflowFrame.minX)
            #expect(menuFrame.width <= width - 160)
            for element in [menu, search, overflow] {
                assertWithinToolbar(element, in: result.windowFrame, width: width)
            }
            #expect(WorkbenchStandaloneDocumentView.liveToolbarHeight == 52)
        }

        @Test("Standalone full-screen long title clears Exit Full Screen and trailing controls (#773)")
        func standaloneLongTitleStaysBoundedInFullScreen() throws {
            let longName = "HarborEnterpriseFulfillmentOrderProcessingService.cs"
            let document = WorkbenchDocument(
                id: longName,
                fileName: longName,
                iconKind: .fileCode,
                language: "C#"
            )
            let width: CGFloat = 720
            let result = auditRelative(
                WorkbenchStandaloneDocumentView(
                    document: document,
                    showsWindowChrome: true,
                    isFullScreen: true,
                    toolbarHeight: WorkbenchStandaloneDocumentView.liveToolbarHeight
                ),
                size: CGSize(width: width, height: 480)
            )
            let elements = byIdentifier(result.elements)
            let exit = try #require(elements["workbench.standalone.exitFullScreen"])
            let menu = try #require(elements["workbench.standalone.documentMenu"])
            let search = try #require(elements["workbench.standalone.search"])
            let overflow = try #require(elements["workbench.standalone.overflow"])

            let exitFrame = relativeFrame(exit, in: result.windowFrame)
            let menuFrame = relativeFrame(menu, in: result.windowFrame)
            let searchFrame = relativeFrame(search, in: result.windowFrame)
            let overflowFrame = relativeFrame(overflow, in: result.windowFrame)

            #expect(exitFrame.maxX <= menuFrame.minX + 1)
            #expect(menuFrame.maxX <= searchFrame.minX)
            #expect(searchFrame.maxX <= overflowFrame.minX)
            for element in [exit, menu, search, overflow] {
                assertWithinToolbar(element, in: result.windowFrame, width: width)
            }
        }

        @Test("Standalone Order.cs reference layout keeps its 52pt geometry (#773)")
        func standaloneReferenceGeometryPreserved() throws {
            let width: CGFloat = 940
            let result = auditRelative(
                WorkbenchStandaloneDocumentView(),
                size: CGSize(width: width, height: 660)
            )
            let elements = byIdentifier(result.elements)
            let menu = try #require(elements["workbench.standalone.documentMenu"])
            let search = try #require(elements["workbench.standalone.search"])
            let overflow = try #require(elements["workbench.standalone.overflow"])

            let menuFrame = relativeFrame(menu, in: result.windowFrame)
            let searchFrame = relativeFrame(search, in: result.windowFrame)
            let overflowFrame = relativeFrame(overflow, in: result.windowFrame)

            #expect(abs(menuFrame.minX - 401) <= 2)
            #expect(abs(menuFrame.maxX - 531) <= 2)
            #expect(abs(searchFrame.minX - 855) <= 2)
            #expect(abs(overflowFrame.minX - 893) <= 2)
        }
    }
}
