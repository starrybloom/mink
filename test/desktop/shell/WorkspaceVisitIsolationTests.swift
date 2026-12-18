import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import MinkShell
import Testing

@Suite("Workspace visit isolation (#3)")
@MainActor
struct WorkspaceVisitIsolationTests {
    private let largeVisibleFrame = CGRect(x: 0, y: 0, width: 2200, height: 1400)

    private func makeState(loader: ControlledWorkspaceLoader) -> DesktopShellState {
        DesktopShellState(
            pickerService: MockWorkspacePickerService(),
            visibleFrameProvider: { largeVisibleFrame },
            fileAccessChecker: { _ in .accessible },
            openingMode: .asynchronous,
            workspaceLoader: loader
        )
    }

    private func payload(title: String, files: [String]) -> WorkspaceLoadPayload {
        let children = files.map { name in
            WorkspaceTreeNode(
                id: "file.\(name)",
                name: name,
                iconKind: .fileText,
                tint: .project,
                depth: 1
            )
        }
        let root = WorkspaceTreeNode(
            id: "workspace.root",
            name: title,
            iconKind: .folderOpen,
            tint: .project,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: children
        )
        return WorkspaceLoadPayload(
            title: title,
            branchName: "",
            solutionTree: [root],
            fileTree: [root]
        )
    }

    private func seedWorkbench(_ state: DesktopShellState, title: String) {
        let doc = WorkbenchDocument(id: "Order.cs", fileName: "Order.cs")
        let root = WorkspaceTreeNode(
            id: "workspace.root",
            name: title,
            iconKind: .solution,
            tint: .solution,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: []
        )
        state.surface = .workbench
        state.workbenchViewModel.workspaceTitle = title
        state.workbenchViewModel.branchName = "main"
        state.workbenchViewModel.configureWorkspace(
            solutionTree: [root],
            fileTree: [root],
            documents: ["Order.cs": doc]
        )
        state.workbenchViewModel.openDocument("Order.cs")
    }

    private func waitUntil(
        timeoutIterations: Int = 2000,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<timeoutIterations {
            if condition() { return true }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return condition()
    }

    private func waitForWorkspaceRequest(
        _ loader: ControlledWorkspaceLoader,
        count: Int
    ) async -> ControlledWorkspaceLoader.WorkspaceRequest? {
        let ready = await waitUntil {
            loader.workspaceRequests().count >= count
        }
        guard ready else { return nil }
        let requests = loader.workspaceRequests()
        return requests.indices.contains(count - 1) ? requests[count - 1] : nil
    }

    @Test("Switching from A to B lets only B contribute content and status (#3)")
    func switchingFromAToBRejectsLateAResultAndProgress() async throws {
        let loader = ControlledWorkspaceLoader(honorsCancellation: false)
        let state = makeState(loader: loader)
        seedWorkbench(state, title: "Harbor")

        let taskA = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/VisitA", kind: .folder)
        }
        let requestA = try #require(await waitForWorkspaceRequest(loader, count: 1))
        let operationA = try #require(state.workspaceOpeningSession?.operationId)

        let taskB = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/VisitB", kind: .folder)
        }
        let requestB = try #require(await waitForWorkspaceRequest(loader, count: 2))
        let operationB = try #require(state.workspaceOpeningSession?.operationId)
        #expect(operationA != operationB)
        #expect(state.workspaceOpeningSession?.targetName == "VisitB")

        // Stale stage updates from A are ignored while B owns the progress surface.
        let stageBefore = state.workspaceOpeningSession?.stage
        state.updateOpeningStage(.preparing, operationId: operationA)
        #expect(state.workspaceOpeningSession?.operationId == operationB)
        #expect(state.workspaceOpeningSession?.stage == stageBefore)

        // A finishes after B started: its content must not be installed.
        #expect(
            loader.completeWorkspace(
                id: requestA.id,
                with: payload(title: "VisitA", files: ["FromA.cs"])
            )
        )
        let resultA = await taskA.value
        #expect(resultA == false)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")
        #expect(state.workbenchViewModel.solutionTree.first?.children.contains {
            $0.name == "FromA.cs"
        } == false)
        #expect(state.workspaceOpeningSession?.operationId == operationB)
        #expect(state.workspaceOpeningSession?.targetName == "VisitB")
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.activeWindowTitle == "Harbor — Mink")

        // B completes and becomes the only committed workspace.
        #expect(
            loader.completeWorkspace(
                id: requestB.id,
                with: payload(title: "VisitB", files: ["FromB.cs"])
            )
        )
        let resultB = await taskB.value
        #expect(resultB == true)
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "VisitB")
        #expect(state.workbenchViewModel.solutionTree.first?.children.map(\.name) == ["FromB.cs"])
        #expect(state.workbenchViewModel.fileTree.first?.children.map(\.name) == ["FromB.cs"])
        #expect(state.activeWindowTitle == "VisitB — Mink")
    }

    @Test("A late failure from A does not replace B's status or surface an error (#3)")
    func lateFailureFromAIsIgnoredAfterSwitchingToB() async throws {
        let loader = ControlledWorkspaceLoader(honorsCancellation: false)
        let state = makeState(loader: loader)
        seedWorkbench(state, title: "Harbor")

        let taskA = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/FailA", kind: .folder)
        }
        let requestA = try #require(await waitForWorkspaceRequest(loader, count: 1))
        let operationA = try #require(state.workspaceOpeningSession?.operationId)

        let taskB = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/FailB", kind: .folder)
        }
        let requestB = try #require(await waitForWorkspaceRequest(loader, count: 2))
        let operationB = try #require(state.workspaceOpeningSession?.operationId)
        #expect(operationA != operationB)

        #expect(
            loader.failWorkspace(
                id: requestA.id,
                with: .permissionDenied
            )
        )
        let resultA = await taskA.value
        #expect(resultA == false)
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.fileAccessFailure == nil)
        #expect(state.workspaceOpeningSession?.operationId == operationB)
        #expect(state.workbenchViewModel.workspaceTitle == "Harbor")

        #expect(
            loader.completeWorkspace(
                id: requestB.id,
                with: payload(title: "VisitB", files: ["OnlyB.cs"])
            )
        )
        #expect(await taskB.value == true)
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.workspaceOpenFailure == nil)
        #expect(state.workbenchViewModel.workspaceTitle == "VisitB")
        #expect(state.workbenchViewModel.solutionTree.first?.children.map(\.name) == ["OnlyB.cs"])
    }

    @Test("Closing and reopening the same folder rejects results from the first visit (#3)")
    func closingAndReopeningSameFolderRejectsFirstVisit() async throws {
        let loader = ControlledWorkspaceLoader(honorsCancellation: false)
        let state = makeState(loader: loader)

        let firstTask = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/SameFolder", kind: .folder)
        }
        let firstRequest = try #require(await waitForWorkspaceRequest(loader, count: 1))
        let firstOperation = try #require(state.workspaceOpeningSession?.operationId)

        // Close the visit before it finishes, as closing a window/workspace does.
        state.closeWorkspace()
        #expect(state.surface == .home)
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.workbenchViewModel.workspaceTitle.isEmpty)

        // Reopen the exact same location; the new visit has a distinct identity.
        let secondTask = Task { @MainActor in
            await state.openWorkspaceAsync(at: "/tmp/SameFolder", kind: .folder)
        }
        let secondRequest = try #require(await waitForWorkspaceRequest(loader, count: 2))
        let secondOperation = try #require(state.workspaceOpeningSession?.operationId)
        #expect(firstOperation != secondOperation)
        #expect(secondRequest.url.path == firstRequest.url.path)

        #expect(
            loader.completeWorkspace(
                id: secondRequest.id,
                with: payload(title: "SecondVisit", files: ["NewFile.cs"])
            )
        )
        #expect(await secondTask.value == true)
        #expect(state.workbenchViewModel.workspaceTitle == "SecondVisit")
        #expect(state.workbenchViewModel.solutionTree.first?.children.map(\.name) == ["NewFile.cs"])

        // The first visit now returns stale content for the same path; it is rejected.
        #expect(
            loader.completeWorkspace(
                id: firstRequest.id,
                with: payload(title: "FirstVisit", files: ["OldFile.cs"])
            )
        )
        let firstResult = await firstTask.value
        #expect(firstResult == false)
        #expect(state.workbenchViewModel.workspaceTitle == "SecondVisit")
        #expect(state.workbenchViewModel.solutionTree.first?.children.map(\.name) == ["NewFile.cs"])
        #expect(state.workspaceOpeningSession == nil)
        #expect(state.activeWindowTitle == "SecondVisit — Mink")
    }

    @Test("Closing one window's opening leaves another window's visit intact (#3)")
    func closingOneWindowDoesNotAffectAnotherWindowVisit() async throws {
        let loader = ControlledWorkspaceLoader(honorsCancellation: false)
        let stateA = makeState(loader: loader)
        let stateB = makeState(loader: loader)

        let taskA = Task { @MainActor in
            await stateA.openWorkspaceAsync(at: "/tmp/WindowA", kind: .folder)
        }
        let requestA = try #require(await waitForWorkspaceRequest(loader, count: 1))

        let taskB = Task { @MainActor in
            await stateB.openWorkspaceAsync(at: "/tmp/WindowB", kind: .folder)
        }
        let requestB = try #require(await waitForWorkspaceRequest(loader, count: 2))

        stateA.closeWorkspace()
        #expect(stateA.surface == .home)
        #expect(stateA.workspaceOpeningSession == nil)
        #expect(stateB.workspaceOpeningSession != nil)
        #expect(stateB.workspaceOpeningSession?.targetName == "WindowB")

        #expect(
            loader.completeWorkspace(
                id: requestA.id,
                with: payload(title: "WindowA", files: ["A.cs"])
            )
        )
        #expect(await taskA.value == false)
        #expect(stateA.surface == .home)
        #expect(stateA.workbenchViewModel.workspaceTitle.isEmpty)
        #expect(stateB.workspaceOpeningSession != nil)

        #expect(
            loader.completeWorkspace(
                id: requestB.id,
                with: payload(title: "WindowB", files: ["B.cs"])
            )
        )
        #expect(await taskB.value == true)
        #expect(stateB.surface == .workbench)
        #expect(stateB.workbenchViewModel.workspaceTitle == "WindowB")
        #expect(stateB.workbenchViewModel.solutionTree.first?.children.map(\.name) == ["B.cs"])
        #expect(stateA.surface == .home)
        #expect(stateA.workbenchViewModel.workspaceTitle.isEmpty)
    }
}

extension DesktopAppKitTestSuite {
    @Suite("Window chrome subscription isolation (#3)")
    @MainActor
    struct WindowChromeSubscriptionIsolationTests {
        @Test("Closing one window releases its chrome subscriptions without affecting another window (#3)")
        func closingOneWindowReleasesSubscriptionsOnlyForThatWindow() throws {
            _ = NSApplication.shared
            let screen = try #require(NSScreen.main ?? NSScreen.screens.first)
            let visibleFrame = screen.visibleFrame

            let stateA = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { visibleFrame }
            )
            let stateB = DesktopShellState(
                pickerService: MockWorkspacePickerService(),
                visibleFrameProvider: { visibleFrame }
            )
            stateA.openWorkspace(at: "/tmp/WindowA.sln")
            stateB.openWorkspace(at: "/tmp/WindowB.sln")

            func makeWindow() -> NSWindow {
                let window = NSWindow(
                    contentRect: NSRect(
                        x: visibleFrame.minX + 20,
                        y: visibleFrame.minY + 20,
                        width: 800,
                        height: 520
                    ),
                    styleMask: [.titled, .closable, .miniaturizable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                return window
            }

            let windowA = makeWindow()
            let windowB = makeWindow()
            let windowC = makeWindow()
            defer {
                windowA.close()
                windowB.close()
                windowC.close()
            }

            let coordinatorA = WindowChromeConfigurator.Coordinator()
            let coordinatorB = WindowChromeConfigurator.Coordinator()
            coordinatorA.sync(
                window: windowA,
                shellState: stateA,
                title: stateA.activeWindowTitle,
                surface: .workbench,
                desiredSize: stateA.desiredWindowSize
            )
            coordinatorB.sync(
                window: windowB,
                shellState: stateB,
                title: stateB.activeWindowTitle,
                surface: .workbench,
                desiredSize: stateB.desiredWindowSize
            )

            var closeRequestsA = 0
            var closeRequestsB = 0
            stateA.onRequestWindowClose = { closeRequestsA += 1 }
            stateB.onRequestWindowClose = { closeRequestsB += 1 }

            let closeA = try #require(windowA.standardWindowButton(.closeButton))
            let closeB = try #require(windowB.standardWindowButton(.closeButton))
            closeA.performClick(nil)
            #expect(closeRequestsA == 1)
            #expect(closeRequestsB == 0)
            closeRequestsA = 0
            closeB.performClick(nil)
            #expect(closeRequestsA == 0)
            #expect(closeRequestsB == 1)
            closeRequestsB = 0

            // Fullscreen notifications stay scoped to their own window.
            NotificationCenter.default.post(
                name: NSWindow.didEnterFullScreenNotification,
                object: windowA
            )
            #expect(stateA.isFullScreen)
            #expect(!stateB.isFullScreen)
            NotificationCenter.default.post(
                name: NSWindow.didExitFullScreenNotification,
                object: windowA
            )
            #expect(!stateA.isFullScreen)

            // Closing window A releases its observer subscriptions and close routing.
            windowA.close()
            #expect(closeA.target == nil)
            #expect(closeA.action == nil)
            NotificationCenter.default.post(
                name: NSWindow.didEnterFullScreenNotification,
                object: windowA
            )
            #expect(!stateA.isFullScreen)
            closeA.performClick(nil)
            #expect(closeRequestsA == 0)

            // Window B keeps its own subscriptions and close routing untouched.
            NotificationCenter.default.post(
                name: NSWindow.didEnterFullScreenNotification,
                object: windowB
            )
            #expect(stateB.isFullScreen)
            #expect(!stateA.isFullScreen)
            closeB.performClick(nil)
            #expect(closeRequestsB == 1)
            #expect(closeRequestsA == 0)
            NotificationCenter.default.post(
                name: NSWindow.didExitFullScreenNotification,
                object: windowB
            )
            #expect(!stateB.isFullScreen)

            // The same coordinator can attach to a new window after teardown
            // without touching B's subscriptions.
            coordinatorA.sync(
                window: windowC,
                shellState: stateA,
                title: stateA.activeWindowTitle,
                surface: .workbench,
                desiredSize: stateA.desiredWindowSize
            )
            NotificationCenter.default.post(
                name: NSWindow.didEnterFullScreenNotification,
                object: windowC
            )
            #expect(stateA.isFullScreen)
            #expect(!stateB.isFullScreen)
            NotificationCenter.default.post(
                name: NSWindow.didEnterFullScreenNotification,
                object: windowB
            )
            #expect(stateB.isFullScreen)
        }
    }
}
