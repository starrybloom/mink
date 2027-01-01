import AppKit
import MinkDesignSystem
import MinkFeatures
import MinkLsp

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    var onRequestHomeWindow: (() -> Void)?
    private let typeScriptLifecycle = TypeScriptLifecycleRegistry()
    private let coordinators = NSHashTable<AppCoordinator>.weakObjects()
    private var didLaunch = false

    override init() {
        super.init()
        typeScriptLifecycle.onChange = { registry in
            let authority = typeScriptRoutingAuthority()
            let expected = authority.beginRosterChange()
            registry.routingEpoch = expected
            for callback in registry.onRoutingInvalidated.values { callback() }
            let entries = registry.entries.map {
                TypeScriptWorkspaceIdentity(incarnation: $0.incarnation, root: $0.root)
            }
            let complete = registry.isComplete
            Task.detached {
                let published = authority.publishWorkspaces(expectedEpoch: expected,
                    workspaces: entries, complete: complete)
                await MainActor.run {
                    guard published, registry.routingEpoch == expected else { return }
                    for callback in registry.onRoutingReady.values { callback() }
                }
            }
        }
    }

    func makeCoordinator() -> AppCoordinator {
        // Only the first window consumes the command-line document.
        let window = typeScriptLifecycle.reserveWindow()
        let coordinator = AppCoordinator(arguments: didLaunch ? [] : CommandLine.arguments, reviewDrafts: !didLaunch,
            typeScriptLifecycle: typeScriptLifecycle, typeScriptWindow: window)
        didLaunch = true
        coordinators.add(coordinator)
        return coordinator
    }

    private(set) var isTerminating = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before any window is built, so code is never laid out in a fallback font.
        MinkTypography.registerBundledFonts()
        applyApplicationIcon(to: notification.object as? NSApplication ?? .shared)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let application = notification.object as? NSApplication ?? .shared
        // SwiftPM executables have no app bundle, so promote the process to a
        // regular foreground app and activate it to show the window.
        application.setActivationPolicy(.regular)
        applyApplicationIcon(to: application)
        application.activate(ignoringOtherApps: true)
        if let window = application.windows.first(where: \.canBecomeMain) {
            window.makeKeyAndOrderFront(nil)
        } else {
            DispatchQueue.main.async { [weak self] in
                guard !NSApp.windows.contains(where: \.canBecomeMain) else { return }
                self?.onRequestHomeWindow?()
            }
        }
    }

    private func applyApplicationIcon(to application: NSApplication) {
        guard let icon = MinkAssets.appIconImage else { return }
        application.applicationIconImage = icon
        application.dockTile.display()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the last window keeps Mink active; Dock reopen returns Home.
        false
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        for coordinator in coordinators.allObjects {
            let state = coordinator.shellState
            state.persistCurrentSession()
            if !state.canQuitImmediately {
                state.requestQuit()
                return .terminateCancel
            }
        }
        isTerminating = true
        typeScriptLifecycle.beginShutdown()
        let tools = coordinators.allObjects.compactMap { $0.shellState.workbenchViewModel.workspaceTools }
        for coordinator in coordinators.allObjects {
            coordinator.shellState.workbenchViewModel.closeWorkspaceTools()
        }
        let removals = coordinators.allObjects.flatMap { coordinator in
            let shell = coordinator.shellState
            return [shell.workbenchViewModel.draftAutosaver?.removal, shell.recoveryReviewDiscardTask].compactMap { $0 }
        }
        guard !removals.isEmpty || !tools.isEmpty else { return .terminateNow }
        Task {
            for controller in tools { await controller.waitForClose() }
            for removal in removals { await removal.value }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        // Never redirect back to Home while a confirmed quit is tearing down.
        guard !isTerminating else {
            return true
        }
        guard !flag else { return true }
        if let minimized = sender.windows.first(where: { $0.isMiniaturized && $0.canBecomeMain }) {
            minimized.deminiaturize(nil)
        } else {
            onRequestHomeWindow?()
        }
        sender.activate(ignoringOtherApps: true)
        return false
    }
}
