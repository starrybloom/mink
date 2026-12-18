import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import MinkFeatures
import SwiftUI
import Testing

@Suite("Workspace trust and external tools (#26–#29)")
@MainActor
struct WorkspaceToolsTests {
    private let storage = "/tmp/mink-workspace-tools-tests"

    private func makeController(
        path: String = "/tmp/Trusted/App",
        name: String = "App",
        provider: FakeWorkspaceToolsProvider,
        workspaceName: String? = nil,
        probesAutomatically: Bool = false
    ) -> WorkspaceToolsController {
        WorkspaceToolsController(
            workspacePath: path,
            workspaceName: workspaceName ?? name,
            storageDirectory: storage,
            provider: provider,
            probesAutomatically: probesAutomatically
        )
    }

    private func makeTrustedController(
        path: String = "/tmp/Trusted/App",
        status: WorkspaceToolStatusPayload = .available
    ) async -> (WorkspaceToolsController, FakeWorkspaceToolsProvider, FakeWorkspaceToolsInstance) {
        let store = FakeWorkspaceTrustStore(trustedPaths: [path])
        let provider = FakeWorkspaceToolsProvider(trustStore: store)
        let controller = makeController(path: path, provider: provider)
        let instance = provider.instance(for: path)!
        instance.setNextStatus(status)
        _ = await controller.ensureTrustLoaded()
        return (controller, provider, instance)
    }

    // MARK: - Trust gate (#26)

    @Test("Opening untrusted shows an explicit trust prompt for the exact folder and action, and dismissing starts nothing")
    func untrustedActionPromptsWithExactFolderAndStartsNothing() async {
        let path = "/Users/someone/Projects/App"
        let provider = FakeWorkspaceToolsProvider()
        let controller = makeController(path: path, name: "App", provider: provider)
        let instance = provider.instance(for: path)!

        #expect(await controller.ensureTrustLoaded() == false)
        #expect(!controller.isTrusted)
        #expect(controller.availability.state == .blocked)
        #expect(instance.checkToolCalls == 0, "Check tool must not be probed before trust")

        await controller.perform(.build)
        let request = controller.pendingTrustRequest
        #expect(request != nil)
        #expect(request?.path == path)
        #expect(request?.workspaceName == "App")
        #expect(request?.scope == .action(.build))
        #expect(request?.title == "Allow Build in “App”?")
        #expect(request?.actionSummary == "Build")
        #expect(request?.message.contains("dotnet build") == true)
        #expect(instance.startedActions.isEmpty)
        #expect(instance.checkToolCalls == 0)

        controller.dismissTrustPrompt()
        #expect(controller.pendingTrustRequest == nil)
        #expect(instance.startedActions.isEmpty)
        #expect(instance.grantCalls == 0)
        #expect(instance.checkToolCalls == 0)

        // Starting a review from the restricted banner names both tools and exact folder.
        controller.requestWorkspaceTrust()
        #expect(controller.pendingTrustRequest?.scope == .workspaceTools)
        #expect(controller.pendingTrustRequest?.path == path)
        #expect(controller.pendingTrustRequest?.actionSummary == "Build and Check")
        #expect(controller.pendingTrustRequest?.message.contains("dotnet build") == true)
        #expect(controller.pendingTrustRequest?.message.contains("dotnet build -t:Compile") == true)
        controller.dismissTrustPrompt()
        #expect(controller.pendingTrustRequest == nil)
        #expect(instance.startCalls.isEmpty)
    }

    @Test("Granting trust enables the requested action and stays local to that exact location")
    func grantingTrustIsLocalToExactLocationAndStartsRequestedAction() async {
        let sharedStore = FakeWorkspaceTrustStore(trustedPaths: [])
        let provider = FakeWorkspaceToolsProvider(trustStore: sharedStore)
        let pathA = "/Users/someone/Workspaces/App"
        let pathB = "/Users/someone/Other/App"
        let controllerA = makeController(path: pathA, name: "App", provider: provider)
        let controllerB = makeController(path: pathB, name: "App", provider: provider)
        let instanceA = provider.instance(for: pathA)!
        let instanceB = provider.instance(for: pathB)!
        instanceA.setNextStatus(.available)
        instanceB.setNextStatus(.available)

        _ = await controllerA.ensureTrustLoaded()
        _ = await controllerB.ensureTrustLoaded()

        await controllerA.perform(.check)
        #expect(controllerA.pendingTrustRequest?.scope == .action(.check))
        #expect(controllerA.pendingTrustRequest?.title == "Allow Check in “App”?")

        await controllerA.grantPendingTrust()
        #expect(controllerA.isTrusted)
        #expect(controllerA.pendingTrustRequest == nil)
        #expect(controllerB.isTrusted == false)
        #expect(instanceA.grantCalls == 1)
        #expect(instanceA.startedActions == ["check"])
        #expect(instanceA.checkToolCalls >= 1)
        #expect(instanceA.checkToolOnMainThread.allSatisfy { !$0 })
        #expect(instanceB.checkToolCalls == 0)
        #expect(instanceB.startedActions.isEmpty)
        #expect(sharedStore.isTrusted(pathA))
        #expect(!sharedStore.isTrusted(pathB))

        await controllerB.perform(.build)
        #expect(controllerB.pendingTrustRequest?.scope == .action(.build))
        #expect(controllerB.pendingTrustRequest?.path == pathB)
        #expect(instanceB.startedActions.isEmpty)
        #expect(provider.makeCalls.map(\.path) == [pathA, pathB])
        #expect(provider.makeCalls.allSatisfy { $0.storageDir == storage })
    }

    @Test("A failed grant keeps the prompt open, reports the failure, and starts nothing")
    func failedGrantStartsNothing() async {
        let path = "/tmp/FailedGrant"
        let provider = FakeWorkspaceToolsProvider()
        let controller = makeController(path: path, provider: provider)
        let instance = provider.instance(for: path)!
        instance.setGrantResult(false)
        _ = await controller.ensureTrustLoaded()

        await controller.perform(.build)
        #expect(controller.pendingTrustRequest != nil)

        await controller.grantPendingTrust()
        #expect(!controller.isTrusted)
        #expect(controller.pendingTrustRequest != nil)
        #expect(controller.lastErrorMessage != nil)
        #expect(instance.startedActions.isEmpty)
        #expect(instance.checkToolCalls == 0)
    }

    // MARK: - Independent operations (#27)

    @Test("Build and Check report independent progress and each ends exactly once")
    func simultaneousOperationsAreIndependentAndTerminalOnce() async {
        let (controller, _, instance) = await makeTrustedController()
        var started = 0
        var lines: [String] = []
        controller.onOperationStarted = { started += 1 }
        controller.onOutput = { lines.append($0) }

        await controller.perform(.build)
        await controller.perform(.check)

        #expect(instance.startedActions == ["build", "check"])
        #expect(started == 2)
        #expect(controller.operations.count == 2)
        let buildID = controller.operations[0].id
        let checkID = controller.operations[1].id
        #expect(buildID == 1)
        #expect(checkID == 2)
        #expect(controller.operations.allSatisfy { $0.state == .running })

        instance.emit(id: buildID, kind: "progress", message: "Compiling Harbor.Core")
        #expect(await waitForWorkspaceToolsCondition {
            controller.operations.first(where: { $0.id == buildID })?.message == "Compiling Harbor.Core"
        })
        #expect(controller.operations.first(where: { $0.id == checkID })?.message != "Compiling Harbor.Core")

        instance.emit(id: checkID, kind: "progress", message: "Checking Harbor.Api")
        #expect(await waitForWorkspaceToolsCondition {
            controller.operations.first(where: { $0.id == checkID })?.message == "Checking Harbor.Api"
        })
        #expect(controller.operations.first(where: { $0.id == buildID })?.message == "Compiling Harbor.Core")

        // Check finishes first; Build is untouched.
        instance.emit(id: checkID, kind: "success", message: "Check succeeded")
        #expect(await waitForWorkspaceToolsCondition {
            controller.operations.first(where: { $0.id == checkID })?.state == .succeeded
        })
        #expect(controller.operations.first(where: { $0.id == buildID })?.state == .running)

        // A late duplicate, progress, failure, or cancellation for a terminal operation is ignored.
        let terminalMessage = controller.operations.first(where: { $0.id == checkID })?.message
        instance.emit(id: checkID, kind: "failure", message: "late failure")
        instance.emit(id: checkID, kind: "cancelled", message: "late cancel")
        instance.emit(id: checkID, kind: "progress", message: "late progress")
        instance.emit(id: checkID, kind: "success", message: "late success")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(controller.operations.first(where: { $0.id == checkID })?.state == .succeeded)
        #expect(controller.operations.first(where: { $0.id == checkID })?.message == terminalMessage)

        instance.emit(id: buildID, kind: "failure", message: "Build failed with 1 error")
        #expect(await waitForWorkspaceToolsCondition {
            controller.operations.first(where: { $0.id == buildID })?.state == .failed
        })
        instance.emit(id: buildID, kind: "success", message: "late success")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(controller.operations.first(where: { $0.id == buildID })?.state == .failed)

        #expect(lines.contains(where: { $0.contains("Compiling Harbor.Core") }))
        #expect(lines.contains(where: { $0.contains("Checking Harbor.Api") }))
        #expect(lines.contains(where: { $0.contains("Build failed with 1 error") }))
        // Terminal events do not append again after the single outcome.
        let terminalOccurrences = lines.filter { $0.contains("Check succeeded") }.count
        #expect(terminalOccurrences == 1)
        #expect(instance.checkToolOnMainThread.allSatisfy { !$0 })
    }

    @Test("Cancel stops only the selected operation and late output cannot change the outcome")
    func cancelStopsOnlySelectedOperation() async {
        let (controller, _, instance) = await makeTrustedController()
        await controller.perform(.build)
        await controller.perform(.check)
        let buildID = controller.operations[0].id
        let checkID = controller.operations[1].id

        await controller.cancelOperation(id: buildID)
        #expect(instance.cancelledIds == [buildID])
        #expect(controller.operations.first(where: { $0.id == buildID })?.isCancelRequested == true)
        #expect(controller.operations.first(where: { $0.id == checkID })?.isCancelRequested == false)
        #expect(controller.operations.first(where: { $0.id == checkID })?.state == .running)

        // Cancelling again is a no-op and never reaches a sibling.
        await controller.cancelOperation(id: buildID)
        #expect(instance.cancelledIds == [buildID])

        instance.emit(id: buildID, kind: "cancelled", message: "Build cancelled")
        #expect(await waitForWorkspaceToolsCondition {
            controller.operations.first(where: { $0.id == buildID })?.state == .cancelled
        })
        #expect(controller.operations.first(where: { $0.id == checkID })?.state == .running)
        instance.emit(id: buildID, kind: "success", message: "late success")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(controller.operations.first(where: { $0.id == buildID })?.state == .cancelled)

        // A normal exit racing with cancellation publishes its single first outcome.
        await controller.cancelOperation(id: checkID)
        instance.emit(id: checkID, kind: "success", message: "Check succeeded")
        instance.emit(id: checkID, kind: "cancelled", message: "late cancel")
        #expect(await waitForWorkspaceToolsCondition {
            controller.operations.first(where: { $0.id == checkID })?.state == .succeeded
        })
        try? await Task.sleep(for: .milliseconds(40))
        #expect(controller.operations.first(where: { $0.id == checkID })?.state == .succeeded)

        // Terminal operations cannot be cancelled after they finish.
        await controller.cancelOperation(id: checkID)
        #expect(instance.cancelledIds == [buildID, checkID])
    }

    @Test("A blocked start id of zero never creates an operation and explains the block")
    func blockedStartReturnsZero() async {
        let (controller, _, instance) = await makeTrustedController()
        instance.setStartId(0)
        var started = 0
        controller.onOperationStarted = { started += 1 }

        await controller.perform(.build)
        #expect(started == 0)
        #expect(controller.operations.isEmpty)
        #expect(controller.availability.state == .blocked)
        #expect(controller.availability.message.contains("Build"))
        #expect(instance.startCalls == ["build"])

        // Retrying availability makes the action usable again.
        instance.setStartId(nil)
        instance.setNextStatus(.available)
        await controller.retryToolAvailability()
        #expect(controller.availability.state == .available)
        await controller.perform(.build)
        #expect(controller.operations.count == 1)
        #expect(controller.operations.first?.state == .running)
        #expect(started == 1)
    }

    @Test("Closing a workspace calls the backend close once and ignores late output and launches")
    func closeIgnoresLateOutputAndStopsLaunches() async {
        let (controller, _, instance) = await makeTrustedController()
        var lines: [String] = []
        controller.onOutput = { lines.append($0) }
        await controller.perform(.build)
        let id = controller.operations[0].id
        instance.emit(id: id, kind: "progress", message: "Compiling")
        #expect(await waitForWorkspaceToolsCondition {
            controller.operations.first?.message == "Compiling"
        })

        controller.close()
        #expect(controller.isClosed)
        await controller.waitForClose()
        #expect(instance.closeCalls == 1)
        #expect(instance.closeOnMainThread.allSatisfy { !$0 })
        _ = controller.operations

        let linesAfterClose = lines
        let operationsAfterClose = controller.operations
        instance.emit(id: id, kind: "progress", message: "late progress")
        instance.emit(id: id, kind: "success", message: "late success")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(controller.operations == operationsAfterClose)
        #expect(lines == linesAfterClose)

        await controller.perform(.check)
        #expect(instance.startCalls == ["build"])
        controller.close()
        #expect(instance.closeCalls == 1)
    }

    // MARK: - Revocation (#28)

    @Test("Revocation stops accepting launches immediately, reports interrupted actions, and blocks queued starts")
    func revocationBlocksQueuedLaunchesAndReportsInterruptedActions() async {
        let (controller, _, instance) = await makeTrustedController()
        instance.setRevokeResult(["build", "check"])
        await controller.perform(.build)
        await controller.perform(.check)
        let buildID = controller.operations[0].id
        let checkID = controller.operations[1].id

        await controller.revokeTrust()
        #expect(!controller.isTrusted)
        #expect(instance.revokeCalls == 1)
        #expect(instance.revokeOnMainThread.allSatisfy { !$0 })
        #expect(controller.revocationNotice?.interruptedActions == ["Build", "Check"])
        #expect(controller.revocationNotice?.message.contains("Build") == true)
        #expect(controller.revocationNotice?.message.contains("Check") == true)
        #expect(controller.revocationNotice?.message.contains("documents") == true)
        #expect(controller.availability.state == .blocked)
        #expect(controller.operations.first(where: { $0.id == buildID })?.state == .cancelled)
        #expect(controller.operations.first(where: { $0.id == checkID })?.state == .cancelled)
        #expect(controller.operations.first(where: { $0.id == buildID })?.wasInterruptedByRevocation == true)
        #expect(controller.operations.first(where: { $0.id == checkID })?.wasInterruptedByRevocation == true)

        // Late output from stopped processes is ignored.
        instance.emit(id: buildID, kind: "success", message: "late build success")
        instance.emit(id: checkID, kind: "progress", message: "late check progress")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(controller.operations.first(where: { $0.id == buildID })?.state == .cancelled)
        #expect(controller.operations.first(where: { $0.id == checkID })?.state == .cancelled)

        // Queued/new launches require trust again and never reach start.
        await controller.perform(.build)
        #expect(controller.pendingTrustRequest?.scope == .action(.build))
        #expect(controller.pendingTrustRequest?.path == "/tmp/Trusted/App")
        #expect(instance.startCalls == ["build", "check"])
        #expect(controller.checkIsBlockedByTrust)
        #expect(instance.checkToolCalls == 1)
    }

    @Test("A launch queued behind an in-flight probe is rejected if trust is revoked first")
    func revocationWhileProbeInFlightRejectsQueuedLaunch() async {
        let path = "/tmp/RevokeRace"
        let store = FakeWorkspaceTrustStore(trustedPaths: [path])
        let provider = FakeWorkspaceToolsProvider(trustStore: store)
        let controller = makeController(path: path, provider: provider)
        let instance = provider.instance(for: path)!
        instance.setRevokeResult([])
        let probeStarted = DispatchSemaphore(value: 0)
        let releaseProbe = DispatchSemaphore(value: 0)
        instance.signalOnCheckStart(probeStarted)
        instance.setStatusHandler { _ in
            releaseProbe.wait()
            return .available
        }
        _ = await controller.ensureTrustLoaded()

        let launch = Task { await controller.perform(.build) }
        // Wait until the off-main probe has actually started.
        #expect(await waitForWorkspaceToolsCondition {
            instance.checkToolCalls >= 1
        })
        await controller.revokeTrust()
        releaseProbe.signal()
        await launch.value

        #expect(!controller.isTrusted)
        #expect(instance.startedActions.isEmpty)
        #expect(instance.startCalls.isEmpty)
        #expect(controller.operations.isEmpty)
        #expect(controller.pendingTrustRequest == nil)
    }

    @Test("Revoking with no active work still persists restriction and explains no interruption")
    func revocationWithoutActiveWork() async {
        let (controller, _, instance) = await makeTrustedController()
        instance.setRevokeResult([])
        await controller.revokeTrust()
        #expect(!controller.isTrusted)
        #expect(controller.revocationNotice?.interruptedActions.isEmpty == true)
        #expect(controller.revocationNotice?.message.contains("blocked") == true)
        #expect(controller.pendingTrustRequest == nil)
    }

    // MARK: - Tool availability (#29)

    @Test("Availability distinguishes missing, incompatible, failed, blocked and available with recovery text and off-main probes")
    func availabilityStatusesAndRetry() async {
        let path = "/tmp/Availability"
        let store = FakeWorkspaceTrustStore(trustedPaths: [path])
        let provider = FakeWorkspaceToolsProvider(trustStore: store)
        let controller = makeController(path: path, provider: provider)
        let instance = provider.instance(for: path)!
        let statuses: [WorkspaceToolStatusPayload] = [
            .missing,
            .incompatible,
            .failed,
            .blocked,
            .available,
        ]
        instance.setStatusHandler { call in
            statuses[min(call - 1, statuses.count - 1)]
        }
        _ = await controller.ensureTrustLoaded()

        for status in statuses {
            await controller.refreshToolAvailability()
            #expect(controller.availability.state == WorkspaceToolAvailabilityState(rawState: status.state))
            #expect(controller.availability.message == status.message)
            #expect(controller.availability.isAvailable == (status.state == "available"))
            if status.state != "available" {
                #expect(controller.availability.message.contains("retry"))
                #expect(controller.canRetryToolAvailability)
            }
        }
        #expect(instance.checkToolCalls == statuses.count)
        #expect(instance.checkToolOnMainThread.count == statuses.count)
        #expect(instance.checkToolOnMainThread.allSatisfy { !$0 })
        #expect(instance.startedActions.isEmpty)

        // Retry after installation refreshes the affected capability without launching work.
        instance.setNextStatus(.missing)
        await controller.retryToolAvailability()
        #expect(controller.availability.state == .missing)
        let callsAfterMissing = instance.checkToolCalls
        await controller.perform(.build)
        #expect(instance.startCalls.isEmpty, "A missing tool must not start an operation")
        #expect(instance.checkToolCalls == callsAfterMissing)

        instance.setNextStatus(.available)
        await controller.retryToolAvailability()
        #expect(controller.availability.state == .available)
        #expect(controller.canRetryToolAvailability == false)
        await controller.perform(.build)
        #expect(instance.startCalls == ["build"])
        #expect(controller.operations.count == 1)
    }

    @Test("Trusted workspace probes automatically and untrusted never probes")
    func automaticProbeOnlyAfterTrust() async {
        let path = "/tmp/AutoProbe"
        let store = FakeWorkspaceTrustStore(trustedPaths: [path])
        let provider = FakeWorkspaceToolsProvider(trustStore: store)
        let controller = makeController(path: path, provider: provider, probesAutomatically: true)
        let instance = provider.instance(for: path)!
        instance.setNextStatus(.available)

        let probed = await waitForWorkspaceToolsCondition {
            controller.availability.state == .available && controller.hasLoadedTrust
        }
        #expect(probed)
        #expect(controller.isTrusted)
        #expect(instance.checkToolCalls == 1)
        #expect(instance.checkToolOnMainThread.allSatisfy { !$0 })

        let untrustedPath = "/tmp/AutoProbeUntrusted"
        let untrustedProvider = FakeWorkspaceToolsProvider()
        let untrusted = makeController(
            path: untrustedPath,
            provider: untrustedProvider,
            probesAutomatically: true
        )
        let untrustedInstance = untrustedProvider.instance(for: untrustedPath)!
        #expect(await untrusted.ensureTrustLoaded() == false)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(untrustedInstance.checkToolCalls == 0)
        #expect(untrusted.availability.state == .blocked)
        #expect(untrusted.availability.message.contains("trust"))
    }

    // MARK: - View integration surfaces

    @Test("Trust prompt shows exact folder, action and safe cancel/trust choices in Light and Dark")
    func trustPromptAccessibility() {
        let path = "/Users/someone/Projects/Unfamiliar App"
        let request = WorkspaceTrustRequest(
            scope: .action(.build),
            workspaceName: "Unfamiliar App",
            path: path
        )
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let elements = AccessibilityAuditHelper.audit(
                WorkspaceTrustPromptView(
                    request: request,
                    isGranting: false,
                    errorMessage: nil,
                    onTrust: {},
                    onCancel: {}
                ),
                size: CGSize(width: 760, height: 600),
                appearance: appearance
            )
            let identifiers = Set(elements.compactMap(\.identifier))
            #expect(identifiers.contains("workspaceTrust.overlay"))
            #expect(identifiers.contains("workspaceTrust.title"))
            #expect(identifiers.contains("workspaceTrust.message"))
            #expect(identifiers.contains("workspaceTrust.action"))
            #expect(identifiers.contains("workspaceTrust.path"))
            #expect(identifiers.contains("workspaceTrust.cancel"))
            #expect(identifiers.contains("workspaceTrust.trust"))
            let values = elements.compactMap(\.value) + elements.compactMap(\.label)
            #expect(values.contains(path))
            #expect(values.contains(where: { $0.contains("Allow Build in “Unfamiliar App”") || $0.contains("Allow Build in “Unfamiliar App”?") }))
            #expect(values.contains(where: { $0.contains("Build") }))
            #expect(values.contains(where: { $0.contains("dotnet build") }))
            #expect(values.contains(where: { $0 == "Cancel" }))
            #expect(values.contains(where: { $0 == "Trust and Build" }))
        }
    }

    @Test("Restricted and trusted bars expose trust, revoke, check, status and retry controls")
    func trustBarAccessibility() async throws {
        let path = "/tmp/Bar"
        let provider = FakeWorkspaceToolsProvider()
        let controller = makeController(path: path, provider: provider)
        _ = await controller.ensureTrustLoaded()
        await controller.perform(.build)
        await controller.grantPendingTrust()
        let instance = provider.instance(for: path)!
        instance.setRevokeResult(["build"])
        await controller.revokeTrust()

        let restricted = AccessibilityAuditHelper.audit(
            WorkspaceTrustBarView(tools: controller),
            size: CGSize(width: 900, height: WorkspaceTrustBarView.height)
        )
        var identifiers = Set(restricted.compactMap(\.identifier))
        #expect(identifiers.contains("workspace.trust.bar"))
        #expect(identifiers.contains("workspace.trust.status"))
        #expect(identifiers.contains("workspace.trust.review"))
        #expect(identifiers.contains("workspace.trust.dismissNotice"))
        let restrictedText = restricted.compactMap(\.label) + restricted.compactMap(\.value)
        #expect(restrictedText.contains(where: { $0.localizedCaseInsensitiveContains("Restricted") }))
        #expect(restrictedText.contains(where: { $0.contains("Build") && $0.localizedCaseInsensitiveContains("interrupted") }))

        // Trusted with a missing tool shows the specific condition beside Retry and Check.
        let trustedProvider = FakeWorkspaceToolsProvider(
            trustStore: FakeWorkspaceTrustStore(trustedPaths: [path])
        )
        let trusted = makeController(path: path, provider: trustedProvider)
        let trustedInstance = trustedProvider.instance(for: path)!
        trustedInstance.setNextStatus(.missing)
        _ = await trusted.ensureTrustLoaded()
        await trusted.refreshToolAvailability()
        let trustedElements = AccessibilityAuditHelper.audit(
            WorkspaceTrustBarView(tools: trusted),
            size: CGSize(width: 900, height: WorkspaceTrustBarView.height)
        )
        identifiers = Set(trustedElements.compactMap(\.identifier))
        #expect(identifiers.contains("workspace.tools.status"))
        #expect(identifiers.contains("workspace.tools.retry"))
        #expect(identifiers.contains("workspace.tools.check"))
        #expect(identifiers.contains("workspace.trust.revoke"))
        let trustedText = trustedElements.compactMap(\.label) + trustedElements.compactMap(\.value)
        #expect(trustedText.contains(where: { $0.contains("dotnet was not found on PATH") }))
        #expect(trustedText.contains(where: { $0 == "Retry" }))
        #expect(trustedText.contains(where: { $0.localizedCaseInsensitiveContains("Trusted") }))
    }

    @Test("Operations surface renders independent rows with per-operation cancel controls")
    func operationsViewAccessibility() async {
        let (controller, _, instance) = await makeTrustedController()
        await controller.perform(.build)
        await controller.perform(.check)
        let buildID = controller.operations[0].id
        let checkID = controller.operations[1].id
        instance.emit(id: buildID, kind: "progress", message: "Compiling Harbor.Core")
        instance.emit(id: checkID, kind: "progress", message: "Checking Harbor.Api")
        let bothProgressed = await waitForWorkspaceToolsCondition {
            controller.operations.contains(where: { $0.message == "Compiling Harbor.Core" })
                && controller.operations.contains(where: { $0.message == "Checking Harbor.Api" })
        }
        #expect(bothProgressed)

        let elements = AccessibilityAuditHelper.audit(
            WorkspaceToolOperationsView(tools: controller, onCancel: { id in
                Task { await controller.cancelOperation(id: id) }
            }),
            size: CGSize(width: 900, height: 160)
        )
        let identifiers = Set(elements.compactMap(\.identifier))
        #expect(identifiers.contains("workspace.tools.operations"))
        #expect(identifiers.contains("workspace.tools.operation.\(buildID)"))
        #expect(identifiers.contains("workspace.tools.operation.\(checkID)"))
        #expect(identifiers.contains("workspace.tools.cancel.\(buildID)"))
        #expect(identifiers.contains("workspace.tools.cancel.\(checkID)"))
        let labels = elements.compactMap(\.label) + elements.compactMap(\.value)
        #expect(labels.contains(where: { $0.contains("Compiling Harbor.Core") }))
        #expect(labels.contains(where: { $0.contains("Checking Harbor.Api") }))
        #expect(labels.contains(where: { $0 == "Cancel Build" }))
        #expect(labels.contains(where: { $0 == "Cancel Check" }))
    }
}
