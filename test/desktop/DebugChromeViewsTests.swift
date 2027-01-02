import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
@testable import MinkShell
import SwiftUI
import Testing

private func makeDebuggerSettingsTestDefaults() -> (defaults: UserDefaults, suiteName: String) {
    let suiteName = "mink.tests.debug-chrome-views.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return (defaults, suiteName)
}

private func makeChromeSession(
    id: UInt64,
    projectName: String = "Harbor.Api",
    processName: String = "Harbor.Api.dll",
    pid: UInt32? = 4821,
    ownership: DebugSessionOwnership = .launched,
    stage: DebugSessionStage = .paused,
    stopGeneration: UInt64 = 1,
    stopReason: DebugStopReason? = .breakpoint,
    currentFile: String? = "/ws/OrderService.cs",
    currentLine: UInt32? = 42,
    inFlightCommand: String? = nil,
    hotReloadSupported: Bool = true,
    hasUnseenBackgroundStop: Bool = false
) -> DebugSessionSnapshot {
    DebugSessionSnapshot(
        workspacePath: "/ws",
        sessionId: id,
        projectName: projectName,
        processName: processName,
        pid: pid,
        ownership: ownership,
        stage: stage,
        stopGeneration: stopGeneration,
        stopReason: stopReason,
        activeThreadId: stage == .paused ? 1 : nil,
        activeFrameId: stage == .paused ? 10 : nil,
        currentFile: currentFile,
        currentLine: currentLine,
        currentColumn: 5,
        elapsedSinceResumeMs: stage == .paused ? 18 : nil,
        inFlightCommand: inFlightCommand,
        hotReloadSupported: hotReloadSupported,
        functionBreakpointsSupported: true,
        exceptionFiltersSupported: true,
        setVariableSupported: true,
        summaryMessage: "\(projectName) (\(stage.displayName))",
        errorMessage: stage == .failed ? "Process terminated unexpectedly." : nil,
        hasUnseenBackgroundStop: hasUnseenBackgroundStop
    )
}

@MainActor
private func makeControllerWithBackend() -> (controller: DebugController, backend: MockDebugBackend) {
    let backend = MockDebugBackend()
    let controller = DebugController()
    controller.attachBackend(backend, workspaceRoot: "/ws")
    return (controller, backend)
}

@MainActor
private func activateSession(
    _ snapshot: DebugSessionSnapshot,
    in controller: DebugController,
    backend: MockDebugBackend
) {
    backend.setSession(snapshot)
    controller.selectSession(sessionID: snapshot.sessionId)
}

extension DesktopAppKitTestSuite {
    @Suite("Debug Chrome Views (Wave 2B-1: #116, #117, #122, #126, #259, #490)")
    @MainActor
    struct DebugChromeViewsTests {
        private let toolbarSize = CGSize(width: 980, height: 52)
        private let sheetSize = CGSize(width: 820, height: 560)
        private let sidebarSize = CGSize(width: 300, height: 760)
        private let diagnosticSize = CGSize(width: 640, height: 520)
        private let bannerSize = CGSize(width: 1400, height: 56)
        private let settingsSize = CGSize(width: 832, height: 701)

        @Test("Toolbar thread selector follows the controller selection and only shows when paused (#881)")
        func toolbarThreadSelector() {
            let (controller, backend) = makeControllerWithBackend()
            let threads = [
                DebugThreadInfo(id: 1, name: "Kestrel Worker", topFrameLocation: nil, isActive: true),
                DebugThreadInfo(id: 2, name: "", topFrameLocation: nil, isActive: false),
                DebugThreadInfo(id: 3, name: String(repeating: "Long ", count: 12), topFrameLocation: nil, isActive: false),
            ]
            backend.setThreads(threads)
            activateSession(makeChromeSession(id: 1), in: controller, backend: backend)
            let toolbar = DebugToolbarClusterView(controller: controller)

            #expect(toolbar.showsThreadSelector)
            #expect(toolbar.threadSelectorTitle == "#1 · Kestrel Worker")
            controller.selectThread(3)
            controller.selectThread(2)
            #expect(DebugToolbarClusterView.threadLabel(id: 7, name: "<No name>") == "#7")
            #expect(toolbar.threadSelectorTitle == "#2")
            controller.selectThread(3)
            #expect(toolbar.threadSelectorShortTitle.count == 28)
            #expect(toolbar.threadSelectorShortTitle.hasSuffix("…"))

            activateSession(makeChromeSession(id: 2, stage: .running), in: controller, backend: backend)
            #expect(toolbar.showsThreadSelector == false)
        }

        private func audit<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name = .darkAqua
        ) -> [AccessibleElementSnapshot] {
            AccessibilityAuditHelper.drainMainRunLoopStop()
            defer { AccessibilityAuditHelper.drainMainRunLoopStop() }
            return AccessibilityAuditHelper.audit(
                view,
                size: size,
                appearance: appearance
            )
        }

        private func allText(in elements: [AccessibleElementSnapshot]) -> String {
            (elements.compactMap(\.label) + elements.compactMap(\.title) + elements.compactMap(\.value))
                .joined(separator: "\n")
        }

        private func drainMainActorEvents() async {
            for _ in 0..<8 {
                await Task.yield()
            }
        }

        // MARK: - 1. DebugToolbarClusterView (8 Pencil variants, multi-session, attached, Hot Reload)

        @Test("PerfTip exact interval renders in both appearances")
        func perfTipVisualEvidence() throws {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1), in: controller, backend: backend)
            #expect(DiagnosticFormatting.formatTimelineTime(8378) == "00:08.378")
            #expect(DiagnosticFormatting.formatTimelineTime(8420) == "00:08.420")
            backend.setHistoricalSnapshots([DebugHistoricalSnapshot(snapshotID: 99, sessionID: 1, stopGeneration: 1, timestampMs: 8420, reason: .breakpoint)], for: 1)
            backend.setTimelineEvents([DiagnosticTimelineEvent(id: 7, sessionId: 1, timestampMs: 8420, relativeMs: 8420, elapsedMs: 42, category: .breakpoint, title: "Breakpoint hit", detail: "OrderService.cs:25", sourceFile: "/ws/OrderService.cs", sourceLine: 25, snapshotId: 99, stopGeneration: 1)], for: 1)
            controller.focusDiagnosticToolsForPerfTip()
            let rendered = allText(in: audit(DebugDiagnosticToolsView(controller: controller), size: CGSize(width: 1080, height: 600)))
            #expect(rendered.contains("Events · CPU · Memory scoped to 42 ms interval"))
            #expect(rendered.contains("00:08.420"))
            #expect(rendered.contains("· 42 ms"))
            #expect(!rendered.contains("(42 ms)"))
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let image = try VisualSnapshotHarness().renderView(DebugDiagnosticToolsView(controller: controller), size: CGSize(width: 1080, height: 600), appearance: appearance)
                let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                let directory = VisualSnapshotHarness.artifactsDirectory.appendingPathComponent("m19-wave1")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: directory.appendingPathComponent("253-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }

        @Test("Selected Event pane stays beside the list at narrow widths (#849)")
        func selectedEventPaneWidths() {
            #expect(DebugDiagnosticToolsView.selectedEventPaneWidth(panelWidth: 480, hasSelection: true) == 192)
            #expect(DebugDiagnosticToolsView.selectedEventPaneWidth(panelWidth: 480, hasSelection: false) == 0)
            #expect(DebugDiagnosticToolsView.selectedEventPaneWidth(panelWidth: 1080, hasSelection: false) == 300)
        }

        @Test("The first Escape after a row click clears the selection from any focus (#849)")
        func escapeAfterRowClick() throws {
            func key(_ code: UInt16) throws -> NSEvent {
                try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            }
            let monitor = DiagnosticEscapeMonitor()
            defer { monitor.disarm() }
            var cleared = 0
            monitor.arm(in: nil) { cleared += 1; return true }
            #expect(monitor.consumes(try key(53)))
            #expect(cleared == 1)
            #expect(!monitor.consumes(try key(53)))

            monitor.arm(in: nil) { cleared += 1; return true }
            #expect(!monitor.consumes(try key(0)))
            #expect(!monitor.consumes(try key(53)))
            #expect(cleared == 1)
        }

        @Test("Breakpoint Settings peek is only as tall as its content (#868)")
        func breakpointPeekSizesToContent() throws {
            let (controller, _) = makeControllerWithBackend()
            let elements = audit(DebugBreakpointSettingsPeekView(controller: controller, maxHeight: 760), size: CGSize(width: 560, height: 800))
            let container = try #require(elements.first { $0.identifier == "debug.bpPeek.container" })
            #expect(container.frame.height < 400, "peek is \(container.frame.height) pt tall")
        }

        @Test("A filter with no matches says so, not that nothing was collected (#997)")
        func eventsFilterWithNoMatches() {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1), in: controller, backend: backend)
            backend.setTimelineEvents([DiagnosticTimelineEvent(id: 1, sessionId: 1, timestampMs: 10, relativeMs: 10, elapsedMs: nil, category: .output, title: "line", detail: "", sourceFile: nil, sourceLine: nil, snapshotId: nil, stopGeneration: 1)], for: 1)
            controller.refreshTimeline()
            controller.timelineCategoryFilters = [.step]
            #expect(controller.timelineEvents.isEmpty)
            #expect(controller.diagnosticEventsEmptyState == .noFilterMatch)
        }

        @Test("A divider under the pointer holds the window still (#988)")
        func dividerLocksWindowMovement() {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
            let lock = WorkbenchWindowMoveLock()
            lock.setPointerInside(true, window: window)
            #expect(!window.isMovable)
            lock.release()
            #expect(window.isMovable)
        }

        @Test("A short Debug Console folds Application Input into one row (#542)")
        func shortConsoleCompactsApplicationInput() async {
            let (controller, backend) = makeControllerWithBackend()
            backend.setApplicationInput(ApplicationInputStatus(sessionId: 1, state: .available, processGeneration: 3, processId: 1234, message: ""))
            activateSession(makeChromeSession(id: 1), in: controller, backend: backend)
            await drainMainActorEvents()
            controller.refreshApplicationInput()
            let tall = allText(in: audit(DebugConsoleImmediateView(controller: controller), size: CGSize(width: 900, height: 420)))
            let short = allText(in: audit(DebugConsoleImmediateView(controller: controller), size: CGSize(width: 900, height: 175)))
            #expect(tall.contains("Return sends one line"))
            #expect(!short.contains("Return sends one line"))
            #expect(short.contains("Send Input"))
            // Process name and PID stay in the accessibility text of the folded row.
            #expect(short.contains("PID 1234"))
        }

        @Test("Diagnostic Tools shows scoped label and interval-aware empty states across tabs")
        func diagnosticScopedEmptyStates() {
            let (controller, backend) = makeControllerWithBackend()
            backend.setTimelineEvents([
                DiagnosticTimelineEvent(
                    id: 1,
                    sessionId: 1,
                    timestampMs: 9_000,
                    relativeMs: 9_000,
                    elapsedMs: nil,
                    category: .breakpoint,
                    title: "Breakpoint hit",
                    detail: "OrderService.cs:25",
                    sourceFile: nil,
                    sourceLine: nil,
                    snapshotId: nil
                )
            ], for: 1)
            backend.setMemorySnapshots([
                MemorySnapshotSummary(
                    snapshotID: 1,
                    sessionID: 1,
                    timestampMs: 9_000,
                    relativeMs: 9_000,
                    totalObjects: 10,
                    totalHeapBytes: 1024,
                    status: "complete"
                )
            ], for: 1)
            activateSession(makeChromeSession(id: 1), in: controller, backend: backend)
            controller.setSelectedTimeRange(8_378...8_420)
            #expect(controller.diagnosticEventsEmptyState == .nothingInInterval)
            #expect(controller.memoryEmptyState == .nothingInInterval)

            let size = CGSize(width: 1080, height: 600)
            for tab in DebugController.DiagnosticToolsTab.allCases {
                controller.activeDiagnosticTab = tab
                let text = allText(in: audit(DebugDiagnosticToolsView(controller: controller), size: size))
                #expect(text.contains("Events · CPU · Memory scoped to 42 ms interval"))
            }
            controller.activeDiagnosticTab = .events
            #expect(
                allText(in: audit(DebugDiagnosticToolsView(controller: controller), size: size))
                    .contains("No diagnostic events in this interval")
            )
            controller.activeDiagnosticTab = .memoryUsage
            #expect(
                allText(in: audit(DebugDiagnosticToolsView(controller: controller), size: size))
                    .contains("No memory snapshots in this interval")
            )
            controller.activeDiagnosticTab = .cpuUsage
            #expect(
                allText(in: audit(DebugDiagnosticToolsView(controller: controller), size: size))
                    .contains("CPU Profiling is off")
            )
        }

        @Test("Copy All Frames writes synthetic clipboard text and restores original items")
        func copyAllFramesClipboard() throws {
            let pasteboard = NSPasteboard.general
            let saved = (pasteboard.pasteboardItems ?? []).map { item in
                item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
            }
            defer {
                pasteboard.clearContents()
                let items = saved.map { values in
                    let item = NSPasteboardItem()
                    for (type, data) in values { item.setData(data, forType: type) }
                    return item
                }
                pasteboard.writeObjects(items)
            }
            let frames = [DebugStackFrame(stopGeneration: 1, threadID: 10, frameID: 100, moduleName: "Synthetic.dll", methodSignature: "Fixture.Run()", sourceFile: "/fixture/Test.cs", sourceLine: 42, isExternalCode: false, hasSource: true)]
            let text = DebugCallStackSupport.formattedCopyAllFrames(frames: frames, activeFrame: nil, selectedCallerFrame: nil, showExternalCode: false)
            DebugCallStackSupport.copyAllFramesToPasteboard(frames: frames, activeFrame: nil, selectedCallerFrame: nil, showExternalCode: false)
            #expect(pasteboard.string(forType: .string) == text)
        }

        @Test("Starting toolbar retains Stop in both appearances")
        func startingStopVisualEvidence() throws {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1, stage: .starting), in: controller, backend: backend)
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize, appearance: appearance)
                #expect(elements.first { $0.identifier == "debug.toolbar.stop" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.restart" }?.isEnabled == false)
                let image = try VisualSnapshotHarness().renderView(DebugToolbarClusterView(controller: controller), size: toolbarSize, appearance: appearance)
                let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                let directory = VisualSnapshotHarness.artifactsDirectory.appendingPathComponent("m19-wave1")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: directory.appendingPathComponent("829-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }

        @Test("Toolbar renders all 8 Pencil variants with explicit status pills and control enablement in Dark & Light")
        func toolbarRendersAllEightVariants() throws {
            let (controller, backend) = makeControllerWithBackend()

            // 1. unavailable (no session)
            #expect(controller.toolbarDisplayState == .unavailable)
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                #expect(ids.contains("debug.toolbar.cluster"))
                #expect(ids.contains("debug.toolbar.statusPill"))
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Unavailable"))
                #expect(elements.first { $0.identifier == "debug.toolbar.stepOver" }?.isEnabled == false)
                #expect(elements.first { $0.identifier == "debug.toolbar.hotReload" }?.isEnabled == false)
            }

            // 2. starting
            activateSession(makeChromeSession(id: 1, stage: .starting), in: controller, backend: backend)
            #expect(controller.toolbarDisplayState == .starting)
            do {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize)
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Starting"))
                #expect(elements.first { $0.identifier == "debug.toolbar.stop" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepInto" }?.isEnabled == false)
                #expect(elements.first { $0.identifier == "debug.toolbar.restart" }?.isEnabled == false)
            }

            // 3. running (launched)
            activateSession(makeChromeSession(id: 1, stage: .running), in: controller, backend: backend)
            #expect(controller.toolbarDisplayState == .running)
            do {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize)
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Running"))
                #expect(elements.first { $0.identifier == "debug.toolbar.pause" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stop" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.restart" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepOver" }?.isEnabled == false)
                #expect(elements.first { $0.identifier == "debug.toolbar.hotReload" }?.isEnabled == true)
            }

            // 4. paused (launched)
            backend.setHistoricalNavigationState(
                HistoricalNavigationState(activeSnapshotIndex: nil, totalSnapshots: 3, evictedCount: 0, liveReverseExecutionSupported: false, liveReverseExplanation: "Snapshots only."),
                for: 1
            )
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)
            #expect(controller.toolbarDisplayState == .paused)
            do {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize, appearance: .aqua)
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Paused"))
                #expect(elements.first { $0.identifier == "debug.toolbar.continue" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepInto" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepOver" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepOut" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.showNextStatement" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepBackward" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepForward" }?.isEnabled == false)
            }

            // 5. stepping (in-flight step disables step controls)
            activateSession(makeChromeSession(id: 1, stage: .paused, inFlightCommand: "stepOver"), in: controller, backend: backend)
            #expect(controller.toolbarDisplayState == .stepping)
            do {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize)
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Stepping"))
                #expect(elements.first { $0.identifier == "debug.toolbar.stepOver" }?.isEnabled == false)
                #expect(elements.first { $0.identifier == "debug.toolbar.stepInto" }?.isEnabled == false)
            }

            // 6. stopping
            activateSession(makeChromeSession(id: 1, stage: .stopping), in: controller, backend: backend)
            #expect(controller.toolbarDisplayState == .stopping)
            do {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize)
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Stopping"))
                #expect(elements.first { $0.identifier == "debug.toolbar.stop" }?.isEnabled == false)
                #expect(elements.first { $0.identifier == "debug.toolbar.restart" }?.isEnabled == false)
            }

            // 7. attached (Detach is primary disconnect, Restart disabled)
            activateSession(
                makeChromeSession(id: 2, projectName: "WorkerService", processName: "dotnet", pid: 9120, ownership: .attached, stage: .running),
                in: controller,
                backend: backend
            )
            #expect(controller.toolbarDisplayState == .attached)
            do {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize)
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Attached"))
                #expect(elements.first { $0.identifier == "debug.toolbar.detach" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.stop" } == nil)
                #expect(elements.first { $0.identifier == "debug.toolbar.restart" }?.isEnabled == false)
            }

            // 8. historical
            let snapshot = DebugHistoricalSnapshot(
                snapshotID: 55,
                sessionID: 1,
                stopGeneration: 1,
                timestampMs: 1000,
                reason: .breakpoint,
                sourceFile: "/ws/OrderService.cs",
                sourceLine: 42,
                elapsedMs: 12,
                activeThreadID: 1,
                frames: []
            )
            backend.setHistoricalSnapshots([snapshot], for: 1)
            backend.setHistoricalNavigationState(
                HistoricalNavigationState(activeSnapshotIndex: 0, totalSnapshots: 2, evictedCount: 0, liveReverseExecutionSupported: false, liveReverseExplanation: "Snapshots only."),
                for: 1
            )
            backend.setStepBackwardHandler { _ in snapshot }
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)
            controller.stepBackward()
            #expect(controller.toolbarDisplayState == .historical)
            do {
                let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize)
                let pill = try #require(elements.first { $0.identifier == "debug.toolbar.statusPill" })
                #expect((pill.label ?? pill.title ?? "").contains("Historical"))
                #expect(elements.first { $0.identifier == "debug.toolbar.stepForward" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.toolbar.hotReload" }?.isEnabled == false)
            }
        }

        @Test("Toolbar surfaces unseen background-stop badge and keeps Detach/disabled Restart when an attached session pauses")
        func toolbarUnseenStopAndAttachedPausedBehavior() async throws {
            let (controller, backend) = makeControllerWithBackend()
            let attachedPaused = makeChromeSession(
                id: 10,
                projectName: "BillingWorker",
                processName: "dotnet",
                pid: 7401,
                ownership: .attached,
                stage: .paused
            )
            let backgroundStopped = makeChromeSession(
                id: 11,
                projectName: "Harbor.Api",
                processName: "Harbor.Api.dll",
                pid: 7402,
                ownership: .launched,
                stage: .paused,
                hasUnseenBackgroundStop: true
            )
            backend.setSessions([attachedPaused, backgroundStopped])
            controller.selectSession(sessionID: 10)
            backend.emit(.sessionUpdated(backgroundStopped))
            await drainMainActorEvents()

            let elements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize)
            let ids = Set(elements.compactMap(\.identifier))
            let text = allText(in: elements)

            #expect(ids.contains("debug.toolbar.sessionSwitcher"))
            #expect(ids.contains("debug.toolbar.sessionSwitcher.unseenBadge"))
            #expect(ids.contains("debug.toolbar.detach"))
            #expect(!ids.contains("debug.toolbar.stop"))
            #expect(elements.first { $0.identifier == "debug.toolbar.restart" }?.isEnabled == false)
            #expect(text.contains("BillingWorker"))
            #expect(text.contains("7401"))
        }

        @Test("Toolbar actions invoke controller execution, hot reload, and settings callbacks")
        func toolbarActionBindings() {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)

            var openedSettings = false
            var appliedHotReload = false
            let view = DebugToolbarClusterView(
                controller: controller,
                onApplyCodeChanges: { appliedHotReload = true },
                onOpenDebuggerSettings: { openedSettings = true }
            )

            view.performPrimaryExecutionAction()
            #expect(backend.continueCalls == [1])

            activateSession(makeChromeSession(id: 1, stage: .running), in: controller, backend: backend)
            view.performPrimaryExecutionAction()
            #expect(backend.pauseCalls == [1])

            view.performDisconnectAction()
            #expect(backend.stopCalls == [1])

            activateSession(makeChromeSession(id: 2, ownership: .attached, stage: .running), in: controller, backend: backend)
            view.performDisconnectAction()
            #expect(backend.detachCalls == [2])

            view.performHotReloadAction()
            #expect(appliedHotReload)

            view.performOpenDebuggerSettings()
            #expect(openedSettings)
        }

        // MARK: - 2. DebugAttachProcessSheetView (#117)

        @Test("Attach to Process sheet filters, sorts, disambiguates same-named processes, and preserves selection on attach error")
        func attachProcessSheetFilteringSortingAndErrorRecovery() throws {
            let (controller, backend) = makeControllerWithBackend()
            let processes = [
                LocalProcessInfo(
                    pid: 4102,
                    name: "dotnet",
                    commandLine: "dotnet /srv/Harbor.Api/bin/Debug/net9.0/Harbor.Api.dll --urls http://localhost:5000",
                    architecture: "arm64",
                    isDotnet: true,
                    user: "islam"
                ),
                LocalProcessInfo(
                    pid: 4109,
                    name: "dotnet",
                    commandLine: "dotnet /srv/Harbor.Worker/bin/Debug/net9.0/Harbor.Worker.dll --queue orders",
                    architecture: "arm64",
                    isDotnet: true,
                    user: "islam"
                ),
                LocalProcessInfo(
                    pid: 1200,
                    name: "postgres",
                    commandLine: "/opt/homebrew/bin/postgres -D /usr/local/var/postgres",
                    architecture: "x64",
                    isDotnet: false,
                    user: "islam"
                ),
            ]
            backend.setProcesses(processes)
            controller.openAttachProcessDialog()

            // Default .NET filter hides postgres and disambiguates both dotnet processes
            #expect(controller.filteredProcesses.count == 2)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(
                    DebugAttachProcessSheetView(controller: controller, initialSelectedPID: 4109),
                    size: sheetSize,
                    appearance: appearance
                )
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("debug.attach.sheet"))
                #expect(ids.contains("debug.attach.search"))
                #expect(ids.contains("debug.attach.dotnetOnly"))
                #expect(ids.contains("debug.attach.refresh"))
                #expect(ids.contains("debug.attach.row.4102"))
                #expect(ids.contains("debug.attach.row.4109"))
                #expect(!ids.contains("debug.attach.row.1200"))
                #expect(ids.contains("debug.attach.confirm"))
                #expect(ids.contains("debug.attach.cancel"))
                #expect(elements.first { $0.identifier == "debug.attach.confirm" }?.isEnabled == true)
                #expect(text.contains("Harbor.Api.dll"))
                #expect(text.contains("Harbor.Worker.dll"))
                #expect(text.contains("4102"))
                #expect(text.contains("4109"))
                #expect(text.contains(".NET"))
            }

            // No selection disables Attach button
            let noSelectionElements = audit(
                DebugAttachProcessSheetView(controller: controller),
                size: sheetSize
            )
            #expect(noSelectionElements.first { $0.identifier == "debug.attach.confirm" }?.isEnabled == false)

            // Sorting helper covers every column deterministically
            let byPIDDesc = DebugAttachProcessSheetView.sortProcesses(processes, by: .pid, ascending: false)
            #expect(byPIDDesc.map(\.pid) == [4109, 4102, 1200])

            let byArchAsc = DebugAttachProcessSheetView.sortProcesses(processes, by: .architecture, ascending: true)
            #expect(byArchAsc.last?.architecture == "x64")

            let byRuntimeDesc = DebugAttachProcessSheetView.sortProcesses(processes, by: .runtime, ascending: false)
            let topTwoAreDotnet = byRuntimeDesc.prefix(2).allSatisfy(\.isDotnet)
            #expect(topTwoAreDotnet)
            #expect(byRuntimeDesc.last?.isDotnet == false)

            let byCmdAsc = DebugAttachProcessSheetView.sortProcesses(processes, by: .commandLine, ascending: true)
            #expect(byCmdAsc.first?.pid == 1200)

            // Recoverable attach failure shows inline banner without dismissing dialog or losing selection
            backend.setAttachResult(
                DebugStartResult(started: false, sessionID: nil, errorState: "permissionDenied", message: "Permission denied attaching to PID 4109.")
            )
            controller.attachToProcess(pid: 4109, processName: "dotnet")
            #expect(controller.isAttachDialogOpen == true)
            #expect(controller.attachErrorMessage == "Permission denied attaching to PID 4109.")

            let errorElements = audit(
                DebugAttachProcessSheetView(controller: controller, initialSelectedPID: 4109),
                size: sheetSize
            )
            let errorBanner = try #require(errorElements.first { $0.identifier == "debug.attach.errorBanner" })
            #expect((errorBanner.label ?? errorBanner.title ?? allText(in: errorElements)).contains("Permission denied attaching to PID 4109."))
            #expect(errorElements.first { $0.identifier == "debug.attach.confirm" }?.isEnabled == true)
        }

        // MARK: - 3. DebugSidebarView (#116, #117, #126)

        @Test("Debug sidebar renders empty state when idle and multi-session controls when active")
        func debugSidebarEmptyAndPopulatedStates() async throws {
            let (controller, backend) = makeControllerWithBackend()

            // Empty state
            do {
                let elements = audit(DebugSidebarView(controller: controller), size: sidebarSize)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)
                #expect(ids.contains("debug.sidebar"))
                #expect(ids.contains("debug.sidebar.emptyState"))
                #expect(ids.contains("debug.sidebar.startDebugging"))
                #expect(ids.contains("debug.sidebar.attachProcess"))
                #expect(text.contains("No active debug sessions"))
            }

            // Populated multi-session + call stack + breakpoints + watches
            let launched = makeChromeSession(id: 1, projectName: "Harbor.Api", processName: "Harbor.Api.dll", pid: 5001, ownership: .launched, stage: .paused)
            let attached = makeChromeSession(id: 2, projectName: "Harbor.Worker", processName: "dotnet", pid: 5002, ownership: .attached, stage: .paused, hasUnseenBackgroundStop: true)
            backend.setSessions([launched, attached])
            backend.setThreads([DebugThreadInfo(id: 1, name: "Main Thread", topFrameLocation: "OrderService.Create", isActive: true)])
            backend.setCallStack([
                DebugStackFrame(stopGeneration: 1, threadID: 1, frameID: 10, moduleName: "Harbor.Api.dll", methodSignature: "OrderService.Create()", sourceFile: "/ws/OrderService.cs", sourceLine: 42, hasSource: true),
            ])
            backend.setBreakpoints([
                SessionBreakpoint(id: "bp-1", kind: .source, canonicalPath: "/ws/OrderService.cs", requestedLine: 42, boundLine: 42, functionName: nil, enabled: true, condition: nil, hitCountOperator: nil, hitCountValue: nil, verificationState: .verified, verificationMessage: nil, sessionId: 1),
            ])
            backend.setWatches([
                DebugWatchEntry(id: "w-1", expression: "order.Total", value: "129.50", typeName: "decimal", isStale: false),
            ])
            controller.attachBackend(backend, workspaceRoot: "/ws")
            controller.selectSession(sessionID: 1)
            backend.emit(.sessionUpdated(attached))
            await drainMainActorEvents()

            var openedTabs: [DebugToolWindowTab] = []
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = DebugSidebarView(
                    controller: controller,
                    onOpenToolWindow: { openedTabs.append($0) }
                )
                let elements = audit(view, size: sidebarSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("debug.sidebar.session.1"))
                #expect(ids.contains("debug.sidebar.session.2"))
                #expect(ids.contains("debug.sidebar.session.2.unseenBadge"))
                #expect(ids.contains("debug.sidebar.session.1.stop"))
                #expect(ids.contains("debug.sidebar.session.2.detach"))
                #expect(ids.contains("debug.sidebar.section.callStack"))
                #expect(ids.contains("debug.sidebar.section.breakpoints"))
                #expect(ids.contains("debug.sidebar.section.watch"))
                #expect(ids.contains("debug.sidebar.breakpoints.addFunction"))
                #expect(ids.contains("debug.sidebar.breakpoint.bp-1.toggle"))

                #expect(text.contains("Harbor.Api"))
                #expect(text.contains("Harbor.Worker"))
                #expect(text.contains("Launched"))
                #expect(text.contains("Attached"))
                #expect(text.contains("OrderService.Create()"))
                #expect(text.contains("OrderService.cs:42"))
                #expect(text.contains("order.Total"))
                #expect(text.contains("129.50"))
            }

            // Tool window tab opening helper wires controller + callback
            let sidebar = DebugSidebarView(
                controller: controller,
                onOpenToolWindow: { openedTabs.append($0) }
            )
            sidebar.openToolWindowTab(.breakpoints)
            #expect(controller.activeToolWindowTab == .breakpoints)
            #expect(openedTabs.last == .breakpoints)
        }

        @Test("Sidebar rows reuse the active binding glyph and Watch stale and changed states (#864)")
        func sidebarRowsReuseGlyphAndWatchStates() async throws {
            let (controller, backend) = makeControllerWithBackend()
            let active = makeChromeSession(id: 1, projectName: "Harbor.Api", stage: .paused)
            let background = makeChromeSession(
                id: 2,
                projectName: "Harbor.Worker",
                ownership: .attached,
                stage: .paused,
                hasUnseenBackgroundStop: true
            )
            backend.setSessions([active, background])
            backend.setThreads([DebugThreadInfo(id: 1, name: "Main Thread", topFrameLocation: nil, isActive: true)])
            backend.setCallStack([
                DebugStackFrame(
                    stopGeneration: 1, threadID: 1, frameID: 10, moduleName: "Harbor.Api.dll",
                    methodSignature: "OrderService.Create()", sourceFile: "/ws/OrderService.cs",
                    sourceLine: 42, hasSource: true
                ),
            ])
            backend.setWatches([
                DebugWatchEntry(id: "w-changed", expression: "order.Total", value: "130", typeName: "System.Decimal", changed: true, isStale: false),
                DebugWatchEntry(id: "w-stale", expression: "order.Id", value: "42", typeName: "System.Int32", changed: false, isStale: true),
            ])
            controller.attachBackend(backend, workspaceRoot: "/ws")
            controller.selectSession(sessionID: 1)
            backend.emit(.sessionUpdated(background))
            await drainMainActorEvents()
            controller.applyBreakpointUpdate(makeBreakpointEvent(
                workspacePath: "/ws",
                sessionId: 1,
                breakpoints: [
                    SessionBreakpoint(
                        id: "bp-1", kind: .source, canonicalPath: "/ws/OrderService.cs",
                        requestedLine: 41, boundLine: 42, functionName: nil, enabled: true,
                        condition: nil, hitCountOperator: nil, hitCountValue: nil,
                        verificationState: .verified, verificationMessage: nil, sessionId: 1
                    )
                ],
                warningMessage: nil
            ))

            let elements = audit(DebugSidebarView(controller: controller), size: sidebarSize)
            let ids = Set(elements.compactMap(\.identifier))
            let text = allText(in: elements)

            // Breakpoint uses the active session binding's relocated glyph.
            #expect(ids.contains("debug.gutter.bp.relocatedTarget"))
            #expect(ids.contains("debug.sidebar.breakpoint.bp-1"))
            #expect(ids.contains("debug.sidebar.breakpoint.bp-1.toggle"))

            // Watch rows carry changed and stale states, with stale named for VoiceOver.
            let changed = try #require(elements.first { $0.identifier == "debug.sidebar.watch.w-changed" })
            let stale = try #require(elements.first { $0.identifier == "debug.sidebar.watch.w-stale" })
            #expect((changed.label ?? "").contains("order.Total"))
            #expect((changed.label ?? "").contains("130"))
            #expect((changed.label ?? "").lowercased().contains("changed"))
            #expect((stale.label ?? "").contains("order.Id"))
            #expect((stale.label ?? "").contains("42"))
            #expect((stale.label ?? "").lowercased().contains("stale"))
            #expect(text.contains("Changed"))
            #expect(text.contains("Stale"))

            // Switching active sessions resolves the binding for that session.
            controller.applyBreakpointUpdate(makeBreakpointEvent(
                workspacePath: "/ws",
                sessionId: 2,
                breakpoints: [
                    SessionBreakpoint(
                        id: "bp-1", kind: .source, canonicalPath: "/ws/OrderService.cs",
                        requestedLine: 42, boundLine: 42, functionName: nil, enabled: true,
                        condition: nil, hitCountOperator: nil, hitCountValue: nil,
                        verificationState: .unbound, verificationMessage: "No code", sessionId: 2
                    )
                ],
                warningMessage: nil
            ))
            controller.selectSession(sessionID: 2)
            await drainMainActorEvents()
            let switched = audit(DebugSidebarView(controller: controller), size: sidebarSize)
            #expect(switched.contains { $0.identifier == "debug.gutter.bp.warning" })
        }

        // MARK: - 4. DebugUnavailableDiagnosticView (#116)

        @Test("Unavailable diagnostic view displays resolution state, recovery steps, Retry Check, and Run Without Debugger")
        func unavailableDiagnosticView() async throws {
            let (controller, backend) = makeControllerWithBackend()
            backend.setResolution(
                DebugAdapterResolution(
                    available: false,
                    programPath: nil,
                    source: "bundled",
                    version: nil,
                    hotReloadDir: nil,
                    state: "missing",
                    message: "Bundled netcoredbg executable was not found in the application resources."
                )
            )
            controller.resolveAdapter()

            var ranWithoutDebugger = false
            var retried = false

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = DebugUnavailableDiagnosticView(
                    controller: controller,
                    onRetryCheck: { retried = true },
                    onRunWithoutDebugger: { ranWithoutDebugger = true }
                )
                let elements = audit(view, size: diagnosticSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("debug.unavailable.card"))
                #expect(ids.contains("debug.unavailable.status"))
                #expect(ids.contains("debug.unavailable.retry"))
                #expect(ids.contains("debug.unavailable.runWithoutDebugger"))
                #expect(text.contains("Bundled netcoredbg executable was not found"))
                #expect(text.contains("Run Without Debugger"))
                #expect(text.contains("Retry Check"))
            }

            let view = DebugUnavailableDiagnosticView(
                controller: controller,
                onRetryCheck: { retried = true },
                onRunWithoutDebugger: { ranWithoutDebugger = true }
            )
            let beforeCalls = backend.resolveAdapterCalls
            await view.performRetryCheck()
            #expect(backend.resolveAdapterCalls == beforeCalls + 1)
            #expect(retried)

            let beforeRunCalls = backend.resolveAdapterCalls
            view.performRunWithoutDebugger()
            #expect(ranWithoutDebugger)
            #expect(backend.resolveAdapterCalls == beforeRunCalls)
        }

        @Test("Recovery states retain provenance, retry and Run in both appearances")
        func adapterRecoveryStates() throws {
            let (controller, backend) = makeControllerWithBackend()
            let storage = makeDebuggerSettingsTestDefaults()
            defer { storage.defaults.removePersistentDomain(forName: storage.suiteName) }
            let preferences = DesktopPreferencesStore(defaults: storage.defaults)
            let directory = VisualSnapshotHarness.artifactsDirectory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for state in ["missing", "incompatible", "failed", "available"] {
                let resolution = DebugAdapterResolution(
                    available: state == "available",
                    programPath: state == "missing" ? nil : "/opt/netcoredbg",
                    source: state == "missing" ? "none" : (state == "failed" ? "path" : "env"),
                    state: state,
                    message: state == "available" ? "netcoredbg is available." : "Check the debugger executable."
                )
                backend.setResolution(resolution)
                controller.resolveAdapter()
                for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                    let diagnostic = DebugUnavailableDiagnosticView(controller: controller, onRunWithoutDebugger: {})
                    let settings = DebuggerSettingsView(preferences: preferences, adapterResolution: resolution, onRetryAdapterCheck: {})
                    let elements = audit(diagnostic, size: diagnosticSize, appearance: appearance)
                    let text = allText(in: elements)
                    #expect(text.contains(DebugAdapterRecovery.status(resolution)))
                    #expect(text.contains(resolution.source))
                    #expect(text.contains("/opt/netcoredbg") == (state != "missing"))
                    #expect(elements.contains { $0.identifier == "debug.unavailable.runWithoutDebugger" })
                    let settingsElements = audit(settings, size: CGSize(width: 832, height: 1100), appearance: appearance)
                    #expect(allText(in: settingsElements).contains(DebugAdapterRecovery.status(resolution)))
                    #expect(allText(in: settingsElements).contains(resolution.source))
                    let mode = appearance == .darkAqua ? "dark" : "light"
                    let harness = VisualSnapshotHarness()
                    let images = [
                        ("unavailable", try harness.renderView(diagnostic, size: diagnosticSize, appearance: appearance)),
                        ("settings", try harness.renderView(settings, size: CGSize(width: 832, height: 1100), appearance: appearance)),
                    ]
                    for (surface, image) in images {
                        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                        try data.write(to: directory.appendingPathComponent("827-\(surface)-\(state)-\(mode).png"))
                    }
                }
            }
        }

        // MARK: - 5. DebugHotReloadRudeEditSheetView (#259)

        @Test("Hot Reload rude edit sheet lists every rude edit, keeps edits intact notice, and wires Rebuild/Continue")
        func hotReloadRudeEditSheet() async {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1, stage: .running), in: controller, backend: backend)

            // Hidden when no pending rude edit
            let emptyElements = audit(DebugHotReloadRudeEditSheetView(controller: controller), size: sheetSize)
            #expect(!emptyElements.contains { $0.identifier == "debug.hotReload.rudeEditSheet" })

            // Emit rude edit result
            let result = HotReloadApplyResult(
                sessionId: 1,
                applied: false,
                appliedFileCount: 0,
                outcome: .rejected,
                summary: "2 edits require a rebuild and restart.",
                rudeEdits: [
                    HotReloadRudeEdit(
                        code: "ENC0020",
                        message: "Renaming a method parameter requires restarting the application.",
                        filePath: "/ws/OrderService.cs",
                        line: 34
                    ),
                    HotReloadRudeEdit(
                        code: "ENC0033",
                        message: "Changing a generic constraint requires restarting the application.",
                        filePath: "/ws/PricingEngine.cs",
                        line: 88
                    ),
                ],
                requiresRebuildAndRestart: true,
                errorMessage: nil
            )
            backend.emit(.hotReloadUpdated(result))
            await drainMainActorEvents()
            #expect(controller.pendingRudeEditResult == result)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(DebugHotReloadRudeEditSheetView(controller: controller), size: sheetSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("debug.hotReload.rudeEditSheet"))
                #expect(ids.contains("debug.hotReload.rudeEdit.0"))
                #expect(ids.contains("debug.hotReload.rudeEdit.1"))
                #expect(ids.contains("debug.hotReload.editsIntactNotice"))
                #expect(ids.contains("debug.hotReload.rebuildAndRestart"))
                #expect(ids.contains("debug.hotReload.continueEditing"))

                #expect(text.contains("ENC0020"))
                #expect(text.contains("ENC0033"))
                #expect(text.contains("OrderService.cs:34"))
                #expect(text.contains("PricingEngine.cs:88"))
                #expect(text.contains("remain intact"))
            }

            controller.continueEditingAfterRudeEdit()
            #expect(controller.pendingRudeEditResult == nil)

            backend.emit(.hotReloadUpdated(result))
            await drainMainActorEvents()
            controller.rebuildAndRestartAfterRudeEdit()
            #expect(controller.pendingRudeEditResult == nil)
            #expect(backend.restartCalls == [1])
        }

        // MARK: - 6. DebugHistoricalBannerView (#490)

        @Test("Editor banner layout reserves historical then attached rows without covering the editor (#855)")
        func editorBannerLayout() {
            let neither = WorkbenchEditorBannerLayout(showsHistoricalBanner: false, showsAttachedNotice: false)
            #expect(neither.totalHeight == 0)
            #expect(neither.historicalOffsetY == nil)
            #expect(neither.attachedNoticeOffsetY == nil)

            let historical = WorkbenchEditorBannerLayout(showsHistoricalBanner: true, showsAttachedNotice: false)
            #expect(historical.totalHeight == 46)
            #expect(historical.historicalOffsetY == 0)
            #expect(historical.attachedNoticeOffsetY == nil)

            let attached = WorkbenchEditorBannerLayout(showsHistoricalBanner: false, showsAttachedNotice: true)
            #expect(attached.totalHeight == 32)
            #expect(attached.historicalOffsetY == nil)
            #expect(attached.attachedNoticeOffsetY == 0)

            let applied = WorkbenchEditorBannerLayout(
                showsHistoricalBanner: false, showsAttachedNotice: true, showsHotReloadNotice: true
            )
            #expect(applied.hotReloadNoticeOffsetY == WorkbenchEditorBannerLayout.attachedNoticeHeight)
            #expect(applied.totalHeight == WorkbenchEditorBannerLayout.attachedNoticeHeight
                + WorkbenchEditorBannerLayout.hotReloadNoticeHeight)
            #expect(neither.hotReloadNoticeOffsetY == nil)

            let both = WorkbenchEditorBannerLayout(showsHistoricalBanner: true, showsAttachedNotice: true)
            #expect(both.totalHeight == 78)
            #expect(both.historicalOffsetY == 0)
            #expect(both.attachedNoticeOffsetY == 46)
        }

        @Test("Historical banner displays snapshot position, stop reason, eviction notice, and live reverse explanation")
        func historicalBannerView() throws {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)

            // Hidden when live
            let liveElements = audit(DebugHistoricalBannerView(controller: controller), size: bannerSize)
            #expect(!liveElements.contains { $0.identifier == "debug.historical.banner" })

            // Enter historical mode at snapshot 1 of 4 with 2 evicted
            let snap = DebugHistoricalSnapshot(
                snapshotID: 7,
                sessionID: 1,
                stopGeneration: 3,
                timestampMs: 5_000,
                reason: .step,
                sourceFile: "/ws/OrderService.cs",
                sourceLine: 51,
                elapsedMs: 24,
                activeThreadID: 1,
                frames: []
            )
            let explanation = "True reverse execution is unavailable for netcoredbg; viewing read-only stop snapshots."
            backend.setHistoricalSnapshots([snap], for: 1)
            backend.setHistoricalNavigationState(
                HistoricalNavigationState(
                    activeSnapshotIndex: 0,
                    totalSnapshots: 4,
                    evictedCount: 2,
                    liveReverseExecutionSupported: false,
                    liveReverseExplanation: explanation
                ),
                for: 1
            )
            backend.setStepBackwardHandler { _ in snap }
            controller.stepBackward()
            #expect(controller.isHistoricalMode == true)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let elements = audit(DebugHistoricalBannerView(controller: controller), size: bannerSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("debug.historical.banner"))
                #expect(ids.contains("debug.historical.position"))
                #expect(ids.contains("debug.historical.evictedNotice"))
                #expect(ids.contains("debug.historical.stepBackward"))
                #expect(ids.contains("debug.historical.stepForward"))
                #expect(ids.contains("debug.historical.returnToLive"))
                #expect(ids.contains("debug.historical.liveReverseInfo"))

                // At index 0, Step Backward is disabled; Step Forward and Return to Live are enabled
                #expect(elements.first { $0.identifier == "debug.historical.stepBackward" }?.isEnabled == false)
                #expect(elements.first { $0.identifier == "debug.historical.stepForward" }?.isEnabled == true)
                #expect(elements.first { $0.identifier == "debug.historical.returnToLive" }?.isEnabled == true)

                #expect(text.contains("Historical Snapshot"))
                #expect(text.contains("Read-only"))
                #expect(text.contains("1 / 4"))
                #expect(text.contains("Step"))
                #expect(text.contains("OrderService.cs:51"))
                #expect(text.contains("24 ms"))
                #expect(text.contains("2 older"))
                #expect(text.contains(explanation))
            }

            controller.returnToLiveDebugging()
            #expect(controller.isHistoricalMode == false)
        }

        @Test("Narrow historical banner keeps title, position, step controls and return-to-live; secondary details move to help (#868)")
        func historicalBannerCompactLayout() throws {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)
            let snap = DebugHistoricalSnapshot(
                snapshotID: 7,
                sessionID: 1,
                stopGeneration: 3,
                timestampMs: 5_000,
                reason: .step,
                sourceFile: "/ws/OrderService.cs",
                sourceLine: 51,
                elapsedMs: 24,
                activeThreadID: 1,
                frames: []
            )
            let explanation = "True reverse execution is unavailable for netcoredbg; viewing read-only stop snapshots."
            backend.setHistoricalSnapshots([snap], for: 1)
            backend.setHistoricalNavigationState(
                HistoricalNavigationState(
                    activeSnapshotIndex: 0,
                    totalSnapshots: 4,
                    evictedCount: 2,
                    liveReverseExecutionSupported: false,
                    liveReverseExplanation: explanation
                ),
                for: 1
            )
            backend.setStepBackwardHandler { _ in snap }
            controller.stepBackward()
            #expect(controller.isHistoricalMode)

            let elements = audit(DebugHistoricalBannerView(controller: controller), size: CGSize(width: 600, height: 46))
            let ids = Set(elements.compactMap(\.identifier))
            let text = allText(in: elements)
            #expect(ids.contains("debug.historical.banner"))
            #expect(ids.contains("debug.historical.position"))
            #expect(ids.contains("debug.historical.stepBackward"))
            #expect(ids.contains("debug.historical.stepForward"))
            #expect(ids.contains("debug.historical.returnToLive"))
            #expect(ids.contains("debug.historical.liveReverseInfo"))
            #expect(!ids.contains("debug.historical.location"))
            #expect(!ids.contains("debug.historical.elapsed"))
            #expect(!ids.contains("debug.historical.evictedNotice"))
            #expect(text.contains("1 / 4"))
            #expect(text.contains("read-only"))
            #expect(text.contains("OrderService.cs:51"))
            #expect(text.contains("24 ms"))
            #expect(text.contains(explanation))
            #expect(elements.first { $0.identifier == "debug.historical.stepBackward" }?.isEnabled == false)
            #expect(elements.first { $0.identifier == "debug.historical.stepForward" }?.isEnabled == true)
            #expect(elements.first { $0.identifier == "debug.historical.returnToLive" }?.isEnabled == true)
            let banner = try #require(elements.first { $0.identifier == "debug.historical.banner" })
            #expect(banner.frame.height <= 46)
        }

        @Test("Narrow toolbar keeps core controls, moves Restart/Hot Reload to overflow, and shortens the thread selector (#868)")
        func toolbarNarrowLayout() throws {
            let (controller, backend) = makeControllerWithBackend()
            backend.setThreads([
                DebugThreadInfo(id: 1, name: "Kestrel Worker", topFrameLocation: nil, isActive: true),
                DebugThreadInfo(id: 12, name: "Worker 12", topFrameLocation: nil, isActive: false),
            ])
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)
            controller.selectThread(12)

            let elements = audit(DebugToolbarClusterView(controller: controller), size: CGSize(width: 900, height: 52))
            let ids = Set(elements.compactMap(\.identifier))
            #expect(ids.contains("debug.toolbar.overflow"))
            #expect(ids.contains("debug.toolbar.statusPill"))
            #expect(ids.contains("debug.toolbar.continue"))
            #expect(ids.contains("debug.toolbar.stop"))
            #expect(ids.contains("debug.toolbar.stepInto"))
            #expect(ids.contains("debug.toolbar.stepOver"))
            #expect(ids.contains("debug.toolbar.stepOut"))
            #expect(!ids.contains("debug.toolbar.restart"))
            #expect(!ids.contains("debug.toolbar.hotReload"))
            #expect(!ids.contains("debug.toolbar.hotReloadMenu"))
            let thread = try #require(elements.first { $0.identifier == "debug.toolbar.threadSelector" })
            #expect((thread.value ?? "").contains("#12"))
            #expect(!(thread.value ?? "").contains("Worker 12"))

            let compact = DebugToolbarLayout(availableWidth: 900, hasThreadSelector: true)
            #expect(compact.isCompact)
            #expect(compact.showsInlineThreadSelector)
            #expect(compact.usesShortThreadLabel)
            let tooNarrow = DebugToolbarLayout(availableWidth: 760, hasThreadSelector: true)
            #expect(tooNarrow.isCompact)
            #expect(!tooNarrow.showsInlineThreadSelector)
            let wide = DebugToolbarLayout(availableWidth: 980, hasThreadSelector: true)
            #expect(!wide.isCompact)
            #expect(wide.showsInlineThreadSelector)
            #expect(!wide.usesShortThreadLabel)

            let veryNarrowElements = audit(
                DebugToolbarClusterView(controller: controller),
                size: CGSize(width: 760, height: 52)
            )
            let veryNarrowIDs = Set(veryNarrowElements.compactMap(\.identifier))
            #expect(veryNarrowIDs.contains("debug.toolbar.overflow"))
            #expect(!veryNarrowIDs.contains("debug.toolbar.threadSelector"))
        }

        // MARK: - 7. DebuggerSettingsView (#116, #259, #250, #490)

        @Test("Debugger settings view binds all 5 preferences, shows the netcoredbg step filtering disclosure, provenance badges, adapter status, and resets defaults")
        func debuggerSettingsViewBindingsAndReset() throws {
            let (defaults, suiteName) = makeDebuggerSettingsTestDefaults()
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let store = DesktopPreferencesStore(defaults: defaults)
            let resolution = DebugAdapterResolution(
                available: true,
                programPath: "/Applications/Mink.app/Contents/Resources/netcoredbg/netcoredbg",
                source: "bundled",
                version: "3.1.2",
                hotReloadDir: "/Applications/Mink.app/Contents/Resources/hot-reload",
                state: "available",
                message: "Bundled netcoredbg 3.1.2 is ready."
            )

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = DebuggerSettingsView(
                    preferences: store,
                    adapterResolution: resolution
                )
                let elements = audit(view, size: settingsSize, appearance: appearance)
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("settings.debugger.panel"))
                #expect(ids.contains("settings.debugger.justMyCode.toggle"))
                #expect(ids.contains("settings.debugger.justMyCode.source"))
                #expect(ids.contains("settings.debugger.stepOverProperties.toggle"))
                #expect(ids.contains("settings.debugger.stepOverProperties.description"))
                #expect(ids.contains("settings.debugger.autoEvaluatePinnedValues.toggle"))
                #expect(ids.contains("settings.debugger.hotReloadOnSave.toggle"))
                #expect(ids.contains("settings.debugger.diagnosticTools.toggle"))
                #expect(ids.contains("settings.debugger.historicalLimit.value"))
                #expect(ids.contains("settings.debugger.adapterStatus"))
                #expect(ids.contains("settings.debugger.resetDefaults"))

                #expect(elements.first { $0.identifier == "settings.debugger.justMyCode.toggle" }?.value == "1")
                #expect(elements.first { $0.identifier == "settings.debugger.stepOverProperties.toggle" }?.value == "1")
                #expect(elements.first { $0.identifier == "settings.debugger.autoEvaluatePinnedValues.toggle" }?.value == "1")
                #expect(elements.first { $0.identifier == "settings.debugger.hotReloadOnSave.toggle" }?.value == "0")
                #expect(elements.first { $0.identifier == "settings.debugger.diagnosticTools.toggle" }?.value == "1")
                #expect(text.contains("64"))
                #expect(text.contains("Default"))
                #expect(text.contains("3.1.2"))
                #expect(text.contains("bundled"))
                #expect(text.contains("Available"))
                #expect(text.contains("Request step filtering. netcoredbg support is best effort; some properties or operators may still be stepped into."))
            }

            // Mutate preferences -> Saved provenance reflects immediately
            store.setDebuggerJustMyCode(false)
            store.setDebuggerStepOverPropertiesAndOperators(false)
            store.setDebuggerHotReloadOnFileSave(true)
            store.setDebuggerDiagnosticToolsEnabled(false)
            store.setDebuggerAutoEvaluatePinnedValues(false)
            store.setDebuggerHistoricalSnapshotLimit(128)

            let modifiedElements = audit(
                DebuggerSettingsView(preferences: store, adapterResolution: resolution),
                size: settingsSize
            )
            let modifiedText = allText(in: modifiedElements)
            #expect(modifiedElements.first { $0.identifier == "settings.debugger.justMyCode.toggle" }?.value == "0")
            #expect(modifiedElements.first { $0.identifier == "settings.debugger.hotReloadOnSave.toggle" }?.value == "1")
            #expect(modifiedElements.first { $0.identifier == "settings.debugger.autoEvaluatePinnedValues.toggle" }?.value == "0")
            #expect(modifiedText.contains("128"))
            #expect(modifiedText.contains("Saved"))

            // Reset Debugger Defaults restores all 5 preferences to absent/default
            let settingsView = DebuggerSettingsView(preferences: store, adapterResolution: resolution)
            settingsView.resetDebuggerDefaults()
            #expect(store.debuggerJustMyCode == true)
            #expect(store.debuggerStepOverPropertiesAndOperators == true)
            #expect(store.debuggerHotReloadOnFileSave == false)
            #expect(store.debuggerDiagnosticToolsEnabled == true)
            #expect(store.debuggerAutoEvaluatePinnedValues == true)
            #expect(store.debuggerHistoricalSnapshotLimit == 64)
            #expect(store.source(for: .debuggerJustMyCode) == .absent)
            #expect(store.source(for: .debuggerHistoricalSnapshotLimit) == .absent)
        }

        @Test("Incompatible debugger diagnostic and Hot Reload error-reason fallback render recovery guidance")
        func incompatibleDiagnosticAndHotReloadErrorFallback() async throws {
            let (controller, backend) = makeControllerWithBackend()
            backend.setResolution(
                DebugAdapterResolution(
                    available: false,
                    programPath: "/usr/local/bin/netcoredbg",
                    source: "path",
                    version: "3.0.0",
                    hotReloadDir: nil,
                    state: "incompatible",
                    message: "netcoredbg x86_64 binary cannot execute on arm64 without Rosetta."
                )
            )
            controller.resolveAdapter()

            let diagElements = audit(
                DebugUnavailableDiagnosticView(controller: controller),
                size: diagnosticSize
            )
            let diagStatus = try #require(diagElements.first { $0.identifier == "debug.unavailable.status" })
            #expect((diagStatus.label ?? diagStatus.title ?? "").contains("Incompatible"))
            #expect(allText(in: diagElements).contains("NETCOREDBG_PATH"))

            // Hot Reload error reason when rudeEdits array is empty
            activateSession(makeChromeSession(id: 1, stage: .running), in: controller, backend: backend)
            let errorResult = HotReloadApplyResult(
                sessionId: 1,
                applied: false,
                appliedFileCount: 0,
                outcome: .rejected,
                summary: "Hot Reload delta apply failed.",
                rudeEdits: [],
                requiresRebuildAndRestart: true,
                errorMessage: "Metadata update handler returned E_FAIL (0x80004005)."
            )
            backend.emit(.hotReloadUpdated(errorResult))
            await drainMainActorEvents()

            let hotReloadElements = audit(
                DebugHotReloadRudeEditSheetView(controller: controller),
                size: sheetSize
            )
            #expect(hotReloadElements.contains { $0.identifier == "debug.hotReload.errorReason" })
            #expect(allText(in: hotReloadElements).contains("E_FAIL"))
        }

        @Test("Historical banner keeps Return to Live Debugging untruncated at narrow and 1440-window editor widths (#868)")
        func historicalBannerReturnButtonFits() throws {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)
            let snap = DebugHistoricalSnapshot(
                snapshotID: 7, sessionID: 1, stopGeneration: 3, timestampMs: 5_000,
                reason: .breakpoint, sourceFile: "/ws/OrderService.cs", sourceLine: 51,
                elapsedMs: 24, activeThreadID: 1, frames: []
            )
            backend.setHistoricalSnapshots([snap], for: 1)
            backend.setHistoricalNavigationState(
                HistoricalNavigationState(
                    activeSnapshotIndex: 0, totalSnapshots: 4, evictedCount: 2,
                    liveReverseExecutionSupported: false,
                    liveReverseExplanation: "Snapshots only."
                ),
                for: 1
            )
            backend.setStepBackwardHandler { _ in snap }
            controller.stepBackward()

            let labelWidth = ceil(MinkTypography.measuredTextWidth(
                "Return to Live Debugging",
                font: MinkTypography.nsFont(size: 11.5, weight: .semibold, family: .ui)
            )) + 20
            for width in [600.0, 900.0, 1095.0, 1200.0, 1250.0, 1260.0, 1400.0] {
                let elements = audit(
                    DebugHistoricalBannerView(controller: controller),
                    size: CGSize(width: width, height: 46)
                )
                let banner = try #require(elements.first { $0.identifier == "debug.historical.banner" })
                let returnToLive = try #require(elements.first { $0.identifier == "debug.historical.returnToLive" })
                #expect(returnToLive.frame.width >= labelWidth - 1, "Return button truncated at width \(width): \(returnToLive.frame.width) < \(labelWidth)")
                #expect(returnToLive.frame.minX >= banner.frame.minX - 1)
                #expect(returnToLive.frame.maxX <= banner.frame.maxX + 1)
                let ids = Set(elements.compactMap(\.identifier))
                if width < DebugHistoricalBannerView.compactWidthThreshold {
                    #expect(!ids.contains("debug.historical.location"))
                } else {
                    #expect(ids.contains("debug.historical.location"))
                }
            }
        }

        @Test("Historical banner enables both Step Backward and Step Forward on middle snapshots")
        func historicalBannerMiddleSnapshotEnablesBothDirections() {
            let (controller, backend) = makeControllerWithBackend()
            activateSession(makeChromeSession(id: 1, stage: .paused), in: controller, backend: backend)

            let snap = DebugHistoricalSnapshot(
                snapshotID: 12,
                sessionID: 1,
                stopGeneration: 5,
                timestampMs: 8_000,
                reason: .breakpoint,
                sourceFile: "/ws/OrderService.cs",
                sourceLine: 64,
                elapsedMs: 9,
                activeThreadID: 1,
                frames: []
            )
            backend.setHistoricalSnapshots([snap], for: 1)
            backend.setHistoricalNavigationState(
                HistoricalNavigationState(
                    activeSnapshotIndex: 2,
                    totalSnapshots: 5,
                    evictedCount: 0,
                    liveReverseExecutionSupported: false,
                    liveReverseExplanation: "Snapshots only."
                ),
                for: 1
            )
            backend.setStepBackwardHandler { _ in snap }
            controller.stepBackward()

            let elements = audit(DebugHistoricalBannerView(controller: controller), size: bannerSize)
            #expect(elements.first { $0.identifier == "debug.historical.stepBackward" }?.isEnabled == true)
            #expect(elements.first { $0.identifier == "debug.historical.stepForward" }?.isEnabled == true)
            #expect(allText(in: elements).contains("3 / 5"))
            #expect(!elements.contains { $0.identifier == "debug.historical.evictedNotice" })
        }

        @Test("Toolbar renders custom session switcher button and Hot Reload menu button, and Unavailable pill opens diagnostic")
        func toolbarCustomButtonsAndUnavailableDiagnosticAction() throws {
            let (controller, backend) = makeControllerWithBackend()
            let toolbar = DebugToolbarClusterView(controller: controller)
            let elements = audit(toolbar, size: toolbarSize, appearance: .aqua)

            let switcher = try #require(elements.first { $0.identifier == "debug.toolbar.sessionSwitcher" })
            #expect(switcher.role == NSAccessibility.Role.button.rawValue)
            let hotReloadMenu = try #require(elements.first { $0.identifier == "debug.toolbar.hotReloadMenu" })
            #expect(hotReloadMenu.role == NSAccessibility.Role.button.rawValue)

            #expect(!controller.isUnavailableDiagnosticOpen)
            toolbar.performStatusPillAction()
            #expect(controller.isUnavailableDiagnosticOpen)

            activateSession(
                makeChromeSession(id: 5, projectName: "Fondness.Cipher.Sample", pid: 48214, ownership: .launched, stage: .running),
                in: controller,
                backend: backend
            )
            let runningElements = audit(DebugToolbarClusterView(controller: controller), size: toolbarSize, appearance: .aqua)
            let text = allText(in: runningElements)
            #expect(text.contains("Fondness.Cipher.Sample"))
            #expect(text.contains("48214"))
            #expect(text.contains("Launched"))
        }

        @Test("Debug sidebar hides exited sessions and displays dismissible error banner")
        func sidebarHidesExitedSessionsAndShowsErrorBanner() async throws {
            let (controller, backend) = makeControllerWithBackend()
            let exited = makeChromeSession(id: 1, projectName: "FinishedApp", stage: .exited)
            activateSession(exited, in: controller, backend: backend)

            let idleElements = audit(DebugSidebarView(controller: controller), size: sidebarSize, appearance: .aqua)
            let idleIDs = Set(idleElements.compactMap(\.identifier))
            #expect(idleIDs.contains("debug.sidebar.emptyState"))
            #expect(!idleIDs.contains("debug.sidebar.session.1"))

            controller.defaultLaunchRequest = nil
            #expect(!controller.startDebugging())
            let errorElements = audit(DebugSidebarView(controller: controller), size: sidebarSize, appearance: .aqua)
            #expect(errorElements.contains { $0.identifier == "debug.sidebar.errorBanner" })
            #expect(allText(in: errorElements).contains("Select a .NET project to debug."))

            controller.dismissLastError()
            let clearedElements = audit(DebugSidebarView(controller: controller), size: sidebarSize, appearance: .aqua)
            #expect(!clearedElements.contains { $0.identifier == "debug.sidebar.errorBanner" })
        }
    }
}
