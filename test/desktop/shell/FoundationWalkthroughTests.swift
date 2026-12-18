import AppKit
import CoreFoundation
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Foundation #811 walkthrough")
    @MainActor
    struct FoundationWalkthroughTests {
        private func clearPendingMainRunLoopStop() {
            _ = CFRunLoopRunInMode(.defaultMode, 0.001, false)
        }

        private func audit<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name = .aqua
        ) -> [AccessibleElementSnapshot] {
            clearPendingMainRunLoopStop()
            defer { clearPendingMainRunLoopStop() }
            return AccessibilityAuditHelper.audit(view, size: size, appearance: appearance)
        }

        private func makeWorkspaceFixture() throws -> URL {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("MinkWalkthrough-\(UUID().uuidString)", isDirectory: true)
            let models = root.appendingPathComponent("Models", isDirectory: true)
            let contracts = root.appendingPathComponent("Contracts", isDirectory: true)
            try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: contracts, withIntermediateDirectories: true)
            try "public class OrderService {}\n".write(
                to: models.appendingPathComponent("OrderService.cs"),
                atomically: true,
                encoding: .utf8
            )
            try "public class OrderService { }\n".write(
                to: contracts.appendingPathComponent("OrderService.cs"),
                atomically: true,
                encoding: .utf8
            )
            try "public static class Program { public static void Main() {} }\n".write(
                to: root.appendingPathComponent("Program.cs"),
                atomically: true,
                encoding: .utf8
            )
            return root
        }

        @Test("Cold launch, direct standalone/workspace opens, and cancelled/failed switch recovery (#804–#808, #811)")
        func foundationLaunchAndRecoveryWalkthrough() async throws {
            let root = try makeWorkspaceFixture()
            defer { try? FileManager.default.removeItem(at: root) }
            let standaloneFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("WalkthroughNote-\(UUID().uuidString).cs")
            try "// walkthrough note\n".write(
                to: standaloneFile,
                atomically: true,
                encoding: .utf8
            )
            defer { try? FileManager.default.removeItem(at: standaloneFile) }

            // 1. Cold launch starts on an empty Home with zero Harbor sample leakage.
            let coldState = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { CGRect(x: 0, y: 0, width: 2200, height: 1400) }
            )
            coldState.launch(request: LaunchRequest.parse(arguments: ["Mink"]))
            #expect(coldState.surface == .home)
            #expect(coldState.homeViewModel.recents.isEmpty)
            #expect(coldState.homeViewModel.visibleWorkspaces.isEmpty)
            #expect(coldState.workbenchViewModel.workspaceTitle.isEmpty)
            #expect(coldState.workbenchViewModel.documents.isEmpty)
            #expect(coldState.workbenchViewModel.solutionTree.isEmpty)
            #expect(coldState.workbenchViewModel.fileTree.isEmpty)
            let coldElements = audit(
                RootView(shellState: coldState),
                size: MinkMetrics.homeWindowSize
            )
            let coldLabels = coldElements.compactMap(\.label) + coldElements.compactMap(\.title)
            #expect(!coldLabels.contains { $0.localizedCaseInsensitiveContains("Harbor") })
            #expect(coldElements.contains { $0.identifier == "home.openProjectOrSolution" })

            // 2. Direct standalone file launch lands in the editor without Home or Harbor data.
            let standaloneRequest = LaunchRequest.parse(arguments: ["Mink", standaloneFile.path])
            #expect(standaloneRequest == .standaloneFile(path: standaloneFile.path))
            let standaloneState = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { CGRect(x: 0, y: 0, width: 2200, height: 1400) }
            )
            standaloneState.launch(request: standaloneRequest)
            #expect(standaloneState.surface == .workbench)
            #expect(standaloneState.workbenchViewModel.windowMode == .standalone)
            #expect(standaloneState.workbenchViewModel.focusedRegion == .editor)
            #expect(standaloneState.workbenchViewModel.activeDocument?.fileName == standaloneFile.lastPathComponent)
            #expect(standaloneState.workbenchViewModel.solutionTree.isEmpty)
            #expect(standaloneState.homeViewModel.recents.isEmpty)
            #expect(standaloneState.activeWindowTitle == "\(standaloneFile.lastPathComponent) — Mink")

            // 3. Direct workspace launch opens a real folder with zero documents focused in the navigator.
            let workspaceRequest = LaunchRequest.parse(arguments: ["Mink", root.path])
            #expect(workspaceRequest == .workspace(path: root.path))
            let workspaceState = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { CGRect(x: 0, y: 0, width: 2200, height: 1400) }
            )
            workspaceState.launch(request: workspaceRequest)
            #expect(workspaceState.surface == .workbench)
            #expect(workspaceState.workbenchViewModel.workspaceTitle == root.lastPathComponent)
            #expect(workspaceState.workbenchViewModel.focusedRegion == .sidebar)
            #expect(!workspaceState.workbenchViewModel.hasOpenDocuments)
            let rootNode = try #require(workspaceState.workbenchViewModel.solutionTree.first)
            #expect(rootNode.children.map(\.name).sorted() == ["Contracts", "Models", "Program.cs"])

            // 4. Cancelled and failed workspace switches preserve the current workspace + dirty edits.
            workspaceState.workbenchViewModel.setNodeExpanded(true, nodeId: "file.Models", in: .fileView)
            while workspaceState.workbenchViewModel.isExplorerLoading { await Task.yield() }
            workspaceState.workbenchViewModel.selectNode("file.Models/OrderService.cs", in: .fileView)
            #expect(workspaceState.workbenchViewModel.activeDocument?.fileName == "OrderService.cs")
            workspaceState.workbenchViewModel.markDocumentDirty(true, for: "file.Models/OrderService.cs")

            let opA = workspaceState.beginOpeningWorkspace(
                name: "Atlas.sln",
                path: "/tmp/Atlas.sln",
                kind: .solution,
                totalProjects: 8
            )
            workspaceState.updateOpeningProgress(completedProjects: 3, operationId: opA)
            #expect(
                workspaceState.activeTransition
                    == .openingWorkspace(
                        operationId: opA,
                        targetName: "Atlas.sln",
                        completedProjects: 3,
                        totalProjects: 8
                    )
            )
            workspaceState.cancelOpeningWorkspace()
            #expect(workspaceState.activeTransition == nil)
            #expect(workspaceState.workbenchViewModel.workspaceTitle == root.lastPathComponent)
            #expect(workspaceState.workbenchViewModel.documents["file.Models/OrderService.cs"]?.isDirty == true)
            #expect(workspaceState.completeOpeningWorkspace(operationId: opA) == false)

            let opB = workspaceState.beginOpeningWorkspace(
                name: "Atlas.sln",
                path: "/tmp/Atlas.sln",
                kind: .solution,
                totalProjects: nil
            )
            #expect(workspaceState.workspaceOpeningSession?.totalProjects == nil)
            workspaceState.handleWorkspaceOpenFailure(
                targetName: "Atlas.sln",
                targetPath: "/tmp/Atlas.sln",
                targetKind: .solution,
                reason: .volumeOffline,
                operationId: opB
            )
            #expect(workspaceState.workspaceOpenFailure?.reason == .volumeOffline)
            #expect(workspaceState.workbenchViewModel.workspaceTitle == root.lastPathComponent)
            #expect(workspaceState.workbenchViewModel.documents["file.Models/OrderService.cs"]?.isDirty == true)
            workspaceState.stayInCurrentWorkspace()
            #expect(workspaceState.workspaceOpenFailure == nil)

            // Failed picker revalidation rejects an offline folder on Home while preserving selection.
            let offlinePicker = MockWorkspacePickerService(result: root)
            let offlineState = DesktopShellState(
                pickerService: offlinePicker,
                visibleFrameProvider: { CGRect(x: 0, y: 0, width: 2200, height: 1400) },
                fileAccessChecker: { _ in .volumeOffline }
            )
            let recent = RecentWorkspace(
                name: "Current.sln",
                displayPath: "/tmp",
                fullPath: "/tmp/Current.sln",
                kind: .solution,
                lastOpenedLabel: "Today"
            )
            offlineState.homeViewModel.recents = [recent]
            offlineState.homeViewModel.selectedWorkspaceID = recent.id
            await offlineState.openFolder()
            #expect(offlineState.surface == .home)
            #expect(offlineState.homeViewModel.selectedWorkspaceID == recent.id)
            #expect(offlineState.fileAccessFailure?.status == .volumeOffline)
            #expect(offlineState.workbenchViewModel.documents.isEmpty)
        }

        @Test("Live Workbench keeps tabs and zoom controls reachable when panels collapse")
        func liveWorkbenchResizeAndZoom() throws {
            let state = DesktopShellState()
            state.launch(request: .demoHarbor)
            state.openWorkspace(try #require(state.homeViewModel.recents.first { $0.name == "Harbor.sln" }))
            let vm = state.workbenchViewModel
            let active = try #require(vm.activeDocumentId)
            vm.markDocumentDirty(true)
            vm.setSidebarWidth(310)
            vm.toggleInspector()
            vm.setInspectorWidth(300)
            vm.stepEditorZoom(delta: 10)
            vm.toggleZoomPopover()

            let narrow = audit(RootView(shellState: state), size: CGSize(width: 720, height: 480))
            let ids = Set(narrow.compactMap(\.identifier))
            #expect(ids.contains("workbench.compactToolbar.toggleSidebar"))
            #expect(ids.contains("workbench.tab.\(active)"))
            #expect(ids.contains("workbench.zoom.editor.reset"))
            #expect(ids.contains("workbench.zoom.app.increase"))
            #expect(!vm.isSidebarVisible && !vm.isInspectorVisible)
            vm.dismissZoomPopover()
            vm.toggleSidebar()
            let reopened = audit(RootView(shellState: state), size: CGSize(width: 720, height: 480))
            #expect(reopened.contains { $0.identifier == "workbench.explorer.fileView" })

            let wide = audit(RootView(shellState: state), size: CGSize(width: 1280, height: 800))
            #expect(wide.contains { $0.identifier == "workbench.properties.inspector" })
            #expect(vm.isSidebarVisible && vm.isInspectorVisible)
            #expect(vm.sidebarWidth == 310 && vm.inspectorWidth == 300)
            #expect(vm.activeDocumentId == active && vm.activeDocument?.isDirty == true)
            #expect(vm.displayedZoomPercent == 110 && vm.appZoomPercent == 100)
        }

        @Test("Keyboard-only shell walkthrough covers tabs, properties, panels, full screen, narrow windows, and Home return (#811)")
        func keyboardOnlyShellWalkthrough() async throws {
            let root = try makeWorkspaceFixture()
            defer { try? FileManager.default.removeItem(at: root) }

            let visibleFrame = CGRect(x: 0, y: 0, width: 2200, height: 1400)
            let state = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { visibleFrame }
            )
            let recent = RecentWorkspace(
                name: root.lastPathComponent,
                displayPath: root.deletingLastPathComponent().path,
                fullPath: root.path,
                kind: .folder,
                lastOpenedLabel: "Just now"
            )
            state.homeViewModel.recents = [recent]
            state.homeViewModel.selectWorkspace(id: recent.id)

            // Home -> open workspace with Return key.
            #expect(state.homeViewModel.handleReturnKey())
            #expect(state.surface == .workbench)
            #expect(state.workbenchViewModel.focusedRegion == .sidebar)
            #expect(state.homeViewModel.recents.map(\.id) == [recent.id])

            let vm = state.workbenchViewModel
            let modelsID = "file.Models/OrderService.cs"
            let contractsID = "file.Contracts/OrderService.cs"
            let programID = "file.Program.cs"

            vm.setNodeExpanded(true, nodeId: "file.Models", in: .fileView)
            vm.setNodeExpanded(true, nodeId: "file.Contracts", in: .fileView)
            while vm.isExplorerLoading { await Task.yield() }
            // Open duplicate-named tabs and switch between them.
            vm.selectNode(modelsID, in: .fileView)
            vm.selectNode(contractsID, in: .fileView)
            vm.selectNode(programID, in: .fileView)
            #expect(vm.openDocumentIds == [modelsID, contractsID, programID])
            #expect(vm.documents[modelsID]?.fileName == "OrderService.cs")
            #expect(vm.documents[contractsID]?.fileName == "OrderService.cs")

            vm.activateDocument(modelsID)
            #expect(vm.activeDocumentId == modelsID)
            vm.activateDocument(contractsID)
            #expect(vm.activeDocumentId == contractsID)
            vm.activateDocument(modelsID)

            // Duplicate tabs are distinguishable to VoiceOver by parent folder and active state.
            let duplicateElements = audit(
                RootView(shellState: state),
                size: MinkMetrics.workbenchWindowSize
            )
            let modelsTab = try #require(
                duplicateElements.first { $0.identifier == "workbench.tab.\(modelsID)" }
            )
            let contractsTab = try #require(
                duplicateElements.first { $0.identifier == "workbench.tab.\(contractsID)" }
            )
            #expect((modelsTab.label ?? "").contains("Models"))
            #expect((contractsTab.label ?? "").contains("Contracts"))

            // Pin/unpin and reorder inside pinned/unpinned segments.
            vm.togglePin(documentId: modelsID)
            vm.togglePin(documentId: programID)
            #expect(vm.openDocumentIds == [modelsID, programID, contractsID])
            #expect(vm.moveTabRight(documentId: modelsID))
            #expect(vm.openDocumentIds == [programID, modelsID, contractsID])
            #expect(vm.moveTabLeft(documentId: modelsID))
            #expect(vm.openDocumentIds == [modelsID, programID, contractsID])
            vm.togglePin(documentId: programID)
            #expect(vm.openDocumentIds == [modelsID, programID, contractsID])
            #expect(vm.documents[modelsID]?.isPinned == true)
            #expect(vm.documents[programID]?.isPinned == false)
            vm.togglePin(documentId: modelsID)
            #expect(vm.documents[modelsID]?.isPinned == false)

            // Request dirty close, then cancel; edits remain intact.
            vm.activateDocument(modelsID)
            vm.markDocumentDirty(true, for: modelsID)
            state.closeActiveTabOrWindow()
            #expect(
                state.activeTransition
                    == .saveBeforeClosing(documentId: modelsID, documentName: "OrderService.cs")
            )
            state.cancelDirtyTabClose()
            #expect(state.activeTransition == nil)
            #expect(vm.openDocumentIds.contains(modelsID))
            #expect(vm.documents[modelsID]?.isDirty == true)

            // Keyboard-resize Properties then cancel restores original width.
            state.toggleInspector()
            #expect(vm.isInspectorVisible)
            let initialWidth = vm.propertiesModel.inspectorWidth
            #expect(initialWidth == WorkbenchPropertiesModel.defaultWidth)
            vm.propertiesModel.beginKeyboardResize()
            #expect(vm.propertiesModel.isKeyboardResizing)
            vm.propertiesModel.adjustKeyboardResize(delta: WorkbenchPropertiesModel.keyboardResizeStep)
            #expect(vm.propertiesModel.inspectorWidth == initialWidth + WorkbenchPropertiesModel.keyboardResizeStep)
            vm.propertiesModel.cancelKeyboardResize()
            #expect(!vm.propertiesModel.isKeyboardResizing)
            #expect(vm.propertiesModel.inspectorWidth == initialWidth)

            // Issues <-> Output switching preserves the selected diagnostic.
            vm.issues = WorkbenchDiagnostic.harborSample
            let issue = try #require(vm.issues.first)
            vm.selectedIssueId = issue.id
            vm.bottomPanelVisible = true
            vm.activeBottomPanelTab = .issues
            vm.focusedRegion = .bottomPanel
            state.toggleOutputPanel()
            #expect(vm.bottomPanelVisible)
            #expect(vm.activeBottomPanelTab == .build)
            #expect(vm.selectedIssueId == issue.id)
            vm.selectBottomPanelTab(.issues)
            #expect(vm.activeBottomPanelTab == .issues)
            #expect(vm.selectedIssueId == issue.id)
            state.toggleOutputPanel()
            #expect(vm.activeBottomPanelTab == .build)
            #expect(vm.selectedIssueId == issue.id)

            // Full Screen enter/exit updates window mode and menu title.
            state.toggleFullScreen()
            #expect(state.isFullScreen)
            #expect(vm.windowMode == .fullScreen)
            #expect(state.commandAvailability.toggleFullScreenTitle == "Exit Full Screen")
            state.toggleFullScreen()
            #expect(!state.isFullScreen)
            #expect(vm.windowMode == .windowed)
            #expect(state.commandAvailability.toggleFullScreenTitle == "Enter Full Screen")

            // Narrow windows: 720x480 Workbench and 620x480 Home render their required controls.
            #expect(WindowChromeConfigurator.homeMinimumWindowSize == CGSize(width: 620, height: 480))
            #expect(WindowChromeConfigurator.workbenchMinimumWindowSize == CGSize(width: 720, height: 480))
            #expect(
                WindowChromeConfigurator.minimumWindowSize(for: .workbench)
                    == CGSize(width: 720, height: 480)
            )
            let narrowWorkbenchElements = audit(
                RootView(shellState: state),
                size: CGSize(width: 720, height: 480)
            )
            let narrowWorkbenchIDs = Set(narrowWorkbenchElements.compactMap(\.identifier))
            #expect(narrowWorkbenchIDs.contains { $0.hasPrefix("workbench.") })
            #expect(!narrowWorkbenchIDs.contains("workbench.toolbar.run") || narrowWorkbenchIDs.contains("workbench.narrow.tab.\(modelsID)") || narrowWorkbenchIDs.contains("workbench.narrow.tabChooser"))

            // Inactive window keeps selected item, active document, and edits unchanged.
            vm.activateDocument(modelsID)
            vm.focusRegion(.editor)
            let activeBefore = vm.activeDocumentId
            let selectedNodeBefore = vm.selectedNodeId(for: .fileView)
            state.setWindowActive(false)
            #expect(!state.isWindowActive)
            #expect(vm.activeDocumentId == activeBefore)
            #expect(vm.selectedNodeId(for: .fileView) == selectedNodeBefore)
            #expect(vm.documents[modelsID]?.isDirty == true)
            state.setWindowActive(true)
            #expect(state.isWindowActive)

            // Return to Home through the guarded close review (save the dirty document).
            #expect(state.requestCloseWorkspace() == false)
            #expect(
                state.activeTransition
                    == .saveBeforeClosing(documentId: modelsID, documentName: "OrderService.cs")
            )
            state.confirmReviewSave()
            #expect(state.surface == .home)
            #expect(state.workbenchViewModel.workspaceTitle.isEmpty)
            #expect(state.workbenchViewModel.documents.isEmpty)
            #expect(state.desiredWindowSize == CGSize(width: 866, height: 540))
            #expect(!state.isReviewActive)

            // Home renders cleanly in both Light and Dark appearances with zero stale panels.
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let homeElements = audit(
                    RootView(shellState: state),
                    size: MinkMetrics.homeWindowSize,
                    appearance: appearance
                )
                let homeIDs = Set(homeElements.compactMap(\.identifier))
                #expect(homeIDs.contains("home.openProjectOrSolution"))
                #expect(homeIDs.contains("home.settings"))
                #expect(!homeIDs.contains { $0.hasPrefix("workbench.") })
                let labels = homeElements.compactMap(\.label) + homeElements.compactMap(\.title)
                #expect(!labels.contains { $0.localizedCaseInsensitiveContains("Harbor") })
            }

            // 620x480 compact Home layout exposes its launch and search controls.
            let compactHome = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { visibleFrame }
            )
            compactHome.homeViewModel.recents = [recent]
            compactHome.homeViewModel.selectWorkspace(id: recent.id)
            let compactElements = audit(
                RootView(shellState: compactHome),
                size: CGSize(width: 620, height: 480)
            )
            let compactIDs = Set(compactElements.compactMap(\.identifier))
            #expect(compactIDs.contains("home.openProjectOrSolution"))
            #expect(compactIDs.contains("home.searchField"))
            #expect(compactIDs.contains("home.recentRow.\(recent.id.uuidString)"))
        }
    }
}
