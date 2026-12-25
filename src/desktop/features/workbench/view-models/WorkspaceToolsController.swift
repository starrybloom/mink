import Combine
import Foundation
import Observation

/// Owns trust, tool availability, and independent build/check operations for
/// one workspace visit. All backend work is invoked off the main actor; late
/// events after cancellation, revocation, or workspace teardown are ignored.
@Observable
@MainActor
public final class WorkspaceToolsController {
    public let workspacePath: String
    public let trustPath: String
    public let workspaceName: String
    public let storageDirectory: String

    @ObservationIgnored private let provider: any WorkspaceToolsProviding
    @ObservationIgnored private let probesAutomatically: Bool
    @ObservationIgnored private var instance: (any WorkspaceToolsInstance)?
    @ObservationIgnored private let listenerBridge: WorkspaceToolListenerBridge
    @ObservationIgnored private var trustLoadTask: Task<Void, Never>?
    @ObservationIgnored private var availabilityTask: Task<WorkspaceToolStatusPayload, Never>?
    @ObservationIgnored private var availabilityToken: UInt64 = 0
    @ObservationIgnored private var sessionGeneration: UInt64 = 0
    @ObservationIgnored private var earlyEvents: [UInt64: [(kind: String, message: String)]] = [:]
    @ObservationIgnored private var closeTask: Task<Void, Never>?

    @ObservationIgnored public var onOutput: ((String) -> Void)?
    @ObservationIgnored public var onOperationStarted: (() -> Void)?

    @ObservationIgnored var onTrustChange: (() -> Void)?
    @ObservationIgnored var onTrustPromptDismissed: (() -> Void)?
    public private(set) var isTrusted = false {
        didSet { if oldValue != isTrusted { onTrustChange?() } }
    }
    public private(set) var hasLoadedTrust = false
    public private(set) var isGrantingTrust = false
    public private(set) var isRevoking = false
    public private(set) var pendingTrustRequest: WorkspaceTrustRequest?
    public private(set) var availability: WorkspaceToolAvailability = .unknown
    public private(set) var operations: [WorkspaceToolOperation] = []
    public private(set) var revocationNotice: WorkspaceTrustRevocationNotice?
    public private(set) var lastErrorMessage: String?
    public private(set) var isClosed = false

    public init(
        workspacePath: String,
        selectedPath: String? = nil,
        workspaceName: String,
        storageDirectory: String,
        provider: any WorkspaceToolsProviding,
        probesAutomatically: Bool = true
    ) {
        self.workspacePath = workspacePath
        trustPath = selectedPath ?? workspacePath
        self.workspaceName = workspaceName
        self.storageDirectory = storageDirectory
        self.provider = provider
        self.probesAutomatically = probesAutomatically
        let bridge = WorkspaceToolListenerBridge()
        self.listenerBridge = bridge
        let instance = provider.makeWorkspaceTools(path: trustPath, storageDir: storageDirectory)
        self.instance = instance

        bridge.setHandler { [weak self] id, kind, message in
            Task { @MainActor [weak self] in
                self?.handleToolEvent(id: id, kind: kind, message: message)
            }
        }

        trustObserver = NotificationCenter.default.publisher(for: Self.trustChanged)
            .sink { [weak self] event in
                guard let self, event.object as? WorkspaceToolsController !== self else { return }
                self.syncTrust()
            }
        if !workspacePath.isEmpty {
            trustLoadTask = Task { [weak self] in
                let trusted = await Self.loadTrust(instance: instance)
                self?.applyInitialTrust(trusted)
            }
        } else {
            hasLoadedTrust = true
            availability = .blockedByTrust
        }
    }

    @ObservationIgnored private var trustObserver: AnyCancellable?
    public static let trustChanged = Notification.Name("MinkWorkspaceTrustChanged")

    func syncTrust() {
        guard !isClosed, !isRevoking, !isGrantingTrust, hasLoadedTrust,
              let instance else { return }
        let trusted = instance.isTrusted()
        guard trusted != isTrusted else { return }
        sessionGeneration &+= 1
        availabilityToken &+= 1
        availabilityTask = nil
        pendingTrustRequest = nil
        revocationNotice = nil
        availability = trusted ? .unknown : .blockedByTrust
        isTrusted = trusted
    }

    // MARK: - Derived state

    public var isTrustPromptPresented: Bool { pendingTrustRequest != nil }

    public var checkIsBlockedByTrust: Bool { !isTrusted }

    var showsToolNotice: Bool {
        canRetryToolAvailability || revocationNotice != nil || (lastErrorMessage != nil && pendingTrustRequest == nil)
    }

    public var canRetryToolAvailability: Bool {
        isTrusted && !isClosed && availability.state.requiresRecovery && availabilityTask == nil
    }

    public var activeOperations: [WorkspaceToolOperation] {
        operations.filter { !$0.state.isTerminal }
    }

    public var hasOperations: Bool { !operations.isEmpty }

    // MARK: - Trust

    /// Waits for the initial off-main trust check (or returns immediately once
    /// trust is loaded). Never probes tools; only reads persisted trust.
    @discardableResult
    public func ensureTrustLoaded() async -> Bool {
        if !hasLoadedTrust, let trustLoadTask {
            _ = await trustLoadTask.value
        }
        return isTrusted
    }

    /// Review trust without queuing a build or check.
    public func requestWorkspaceTrust(onOpen: Bool = false) {
        guard !isClosed, !isTrusted, pendingTrustRequest == nil else { return }
        pendingTrustRequest = WorkspaceTrustRequest(
            scope: .workspaceTools,
            workspaceName: workspaceName,
            path: trustPath,
            onOpen: onOpen
        )
    }

    /// Dismisses a blocked-action or banner trust prompt without launching
    /// anything.
    public func dismissTrustPrompt() {
        guard !isGrantingTrust else { return }
        let hadPrompt = pendingTrustRequest != nil
        pendingTrustRequest = nil
        lastErrorMessage = nil
        if hadPrompt { onTrustPromptDismissed?() }
    }

    /// Consumes Escape for a window-owned trust prompt.
    @discardableResult
    public func dismissTrustPromptIfPresent() -> Bool {
        guard pendingTrustRequest != nil else { return false }
        dismissTrustPrompt()
        return true
    }

    /// Grants trust to this exact workspace on a background thread, then probes
    /// the tool availability and starts the action that requested trust (if
    /// any) when the tool is available.
    public func grantPendingTrust() async {
        guard !isClosed, !isRevoking, !isGrantingTrust, let request = pendingTrustRequest, let instance else {
            return
        }
        isGrantingTrust = true
        lastErrorMessage = nil
        let generation = sessionGeneration
        let granted = await Task.detached(priority: .userInitiated) {
            instance.grant()
        }.value

        guard !isClosed, generation == sessionGeneration else {
            isGrantingTrust = false
            if granted {
                Task.detached(priority: .utility) {
                    _ = instance.revoke()
                }
            }
            return
        }
        guard granted, instance.isTrusted() else {
            isGrantingTrust = false
            lastErrorMessage = "Mink couldn’t save trust for this workspace. Nothing was started."
            return
        }

        isGrantingTrust = false
        hasLoadedTrust = true
        isTrusted = true
        pendingTrustRequest = nil
        revocationNotice = nil
        NotificationCenter.default.post(name: Self.trustChanged, object: self)
        await refreshToolAvailability()

        guard !isClosed, generation == sessionGeneration, isTrusted else { return }
        if let action = request.scope.actionToStartAfterGrant {
            await startTrustedAction(action)
        }
    }

    /// Revokes trust immediately before backend shutdown completes. Rejects
    /// any queued launch and reports which ongoing actions were interrupted.
    public func revokeTrust() async {
        guard !isClosed else { return }
        _ = await ensureTrustLoaded()
        guard !isClosed, let instance else { return }

        // Stop accepting launches before waiting for the backend to shut down
        // active tools so a queued restart cannot slip through.
        sessionGeneration &+= 1
        availabilityToken &+= 1
        availabilityTask = nil
        isTrusted = false
        pendingTrustRequest = nil
        revocationNotice = nil
        lastErrorMessage = nil
        availability = WorkspaceToolAvailability(
            state: .blocked,
            message: "Build and Check are blocked until you trust this workspace again."
        )
        let runningIDs = Set(activeOperations.map(\.id))
        isRevoking = true

        let (interruptedNames, persisted) = await Task.detached(priority: .userInitiated) {
            instance.revoke()
        }.value

        guard !isClosed else {
            isRevoking = false
            return
        }
        isRevoking = false

        NotificationCenter.default.post(name: Self.trustChanged, object: self)
        let normalizedNames = Set(interruptedNames.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        var appendedLines: [String] = []
        for index in operations.indices where runningIDs.contains(operations[index].id) {
            let action = operations[index].action
            let interrupted = normalizedNames.contains(action.rawValue)
            if !operations[index].state.isTerminal {
                operations[index].state = .cancelled
                operations[index].isCancelRequested = false
                operations[index].wasInterruptedByRevocation = interrupted
                operations[index].message = interrupted
                    ? "Interrupted when trust was revoked."
                    : "Stopped when trust was revoked."
                appendedLines.append("[\(action.title)] \(operations[index].message)")
            } else if operations[index].state == .cancelled && interrupted {
                // A cancelled event from the runtime may race ahead of the
                // revoke() return; mark the single outcome as interrupted.
                operations[index].wasInterruptedByRevocation = true
                operations[index].message = "Interrupted when trust was revoked."
            }
        }
        for line in appendedLines {
            appendOutput(line)
        }

        let displayNames = interruptedNames.map {
            WorkspaceTrustRevocationNotice.displayName(forRawAction: $0)
        }
        if !persisted {
            lastErrorMessage = "Tools stopped. Mink couldn’t save the restriction. Check storage permissions before reopening."
            appendOutput("[Workspace] " + (lastErrorMessage ?? ""))
            return
        }
        revocationNotice = WorkspaceTrustRevocationNotice(interruptedActions: displayNames)
        appendOutput("[Workspace] \(revocationNotice?.message ?? "Trust revoked.")")
    }

    public func dismissRevocationNotice() {
        revocationNotice = nil
    }

    public func dismissError() {
        lastErrorMessage = nil
    }

    /// Builds the .NET build/run backend against the exact same workspace
    /// tools handle when the provider supports it.
    func makeBuildRunBackend() -> (any BuildRunBackend)? {
        guard let instance else { return nil }
        return provider.makeBuildRunBackend(for: instance)
    }

    /// Builds the NuGet backend against the exact same workspace tools handle
    /// when the provider supports it.
    func makeNuGetBackend() -> (any NuGetBackend)? {
        guard let instance else { return nil }
        return provider.makeNuGetBackend(for: instance)
    }

    /// Builds the Test Explorer backend against the exact same workspace tools
    /// handle when the provider supports it.
    func makeTestExplorerBackend() -> (any TestExplorerBackend)? {
        guard let instance else { return nil }
        return provider.makeTestExplorerBackend(for: instance)
    }

    /// Builds the debugger backend against the exact same workspace tools
    /// handle when the provider supports it.
    func makeDebugBackend() -> (any DebugBackend)? {
        guard let instance else { return nil }
        return provider.makeDebugBackend(for: instance)
    }

    // MARK: - Tool availability

    /// Probes .NET SDK availability off the main actor, only after trust. Never
    /// installs anything; awaiting this joins an in-flight probe.
    public func refreshToolAvailability() async {
        _ = await ensureTrustLoaded()
        guard isTrusted, !isClosed else {
            availability = .blockedByTrust
            return
        }
        if availabilityTask == nil {
            startAvailabilityProbe()
        }
        await awaitCurrentAvailabilityProbe()
    }

    /// Retry refreshes only the capability status (no operations are started).
    public func retryToolAvailability() async {
        _ = await ensureTrustLoaded()
        guard isTrusted, !isClosed else {
            availability = .blockedByTrust
            return
        }
        startAvailabilityProbe()
        await awaitCurrentAvailabilityProbe()
    }

    @discardableResult
    private func startAvailabilityProbe() -> UInt64? {
        guard isTrusted, !isClosed, let instance else { return nil }
        availabilityToken &+= 1
        let token = availabilityToken
        availability = .checking
        let task = Task.detached(priority: .userInitiated) {
            instance.checkTool()
        }
        availabilityTask = task
        return token
    }

    private func awaitCurrentAvailabilityProbe() async {
        while isTrusted, !isClosed, let task = availabilityTask {
            let token = availabilityToken
            let payload = await task.value
            guard token == availabilityToken else { continue }
            availabilityTask = nil
            guard isTrusted, !isClosed else {
                availability = .blockedByTrust
                return
            }
            availability = WorkspaceToolAvailability(payload: payload)
            return
        }
    }

    // MARK: - Operations

    /// Starts Build/Check when trusted and available. When restricted, shows
    /// the explicit trust prompt and starts nothing.
    public func perform(_ action: WorkspaceToolAction) async {
        guard !isClosed else { return }
        _ = await ensureTrustLoaded()
        guard !isClosed, !isRevoking else { return }
        guard isTrusted else {
            availability = .blockedByTrust
            if pendingTrustRequest == nil {
                pendingTrustRequest = WorkspaceTrustRequest(
                    scope: .action(action),
                    workspaceName: workspaceName,
                    path: trustPath
                )
            }
            return
        }
        await startTrustedAction(action)
    }

    private func startTrustedAction(_ action: WorkspaceToolAction) async {
        guard isTrusted, !isClosed else { return }
        let generation = sessionGeneration
        if availability.state == .unknown
            || availability.state == .checking
            || availabilityTask != nil {
            await refreshToolAvailability()
        }
        guard isTrusted, !isClosed else { return }
        guard generation == sessionGeneration, availability.state == .available else {
            // The availability surface already shows the specific condition and
            // recovery step; no operation is launched.
            return
        }
        guard let instance else { return }
        let bridge = listenerBridge

        let id = await Task.detached(priority: .userInitiated) {
            instance.start(action: action.rawValue, listener: bridge)
        }.value

        guard !isClosed, isTrusted, generation == sessionGeneration else {
            earlyEvents.removeValue(forKey: id)
            if id != 0 {
                Task.detached(priority: .utility) {
                    instance.cancel(id: id)
                }
            }
            return
        }
        guard id != 0 else {
            availability = WorkspaceToolAvailability(
                state: .blocked,
                message: "The workspace blocked \(action.title). Review trust and tool policy, then retry."
            )
            appendOutput("[\(action.title)] Blocked before starting.")
            return
        }
        guard !operations.contains(where: { $0.id == id }) else { return }

        operations.append(WorkspaceToolOperation(
            id: id,
            action: action,
            message: "Starting \(action.title)…"
        ))
        trimCompletedOperations()
        onOperationStarted?()
        appendOutput("[\(action.title)] Started \(action.commandLine) in \(workspacePath)")

        if let buffered = earlyEvents.removeValue(forKey: id) {
            for event in buffered where !isClosed {
                handleToolEvent(id: id, kind: event.kind, message: event.message)
            }
        }
    }

    /// Cancels exactly one operation and its children. A duplicate cancel
    /// request is ignored; the terminal outcome is published once.
    public func cancelOperation(id: UInt64) async {
        guard !isClosed, let instance else { return }
        guard let index = operations.firstIndex(where: { $0.id == id }),
              operations[index].state == .running,
              !operations[index].isCancelRequested else {
            return
        }
        operations[index].isCancelRequested = true
        let action = operations[index].action
        appendOutput("[\(action.title)] Cancellation requested.")
        await Task.detached(priority: .userInitiated) {
            instance.cancel(id: id)
        }.value
    }

    // MARK: - Event handling

    private func handleToolEvent(id: UInt64, kind: String, message: String) {
        guard !isClosed else { return }
        let normalizedKind = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if id == 0 {
            // A rejected start reports a blocked explanation on id 0; surface
            // the runtime's exact message beside the affected action.
            if normalizedKind == "failure" {
                let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, isTrusted {
                    availability = WorkspaceToolAvailability(state: .blocked, message: trimmed)
                }
            }
            return
        }
        guard let index = operations.firstIndex(where: { $0.id == id }) else {
            // Events can race ahead of the main actor resuming after `start`;
            // keep a small bounded buffer and replay once the operation exists.
            if normalizedKind != "progress" || (earlyEvents[id]?.count ?? 0) < 64 {
                earlyEvents[id, default: []].append((kind: normalizedKind, message: message))
            }
            return
        }
        guard operations[index].state == .running else { return }

        let action = operations[index].action
        switch normalizedKind {
        case "progress":
            if !message.isEmpty {
                operations[index].message = message
            }
            appendOutput("[\(action.title)] \(message)")
        case "success":
            let resolved = message.isEmpty ? "\(action.title) succeeded." : message
            operations[index].state = .succeeded
            operations[index].isCancelRequested = false
            operations[index].message = resolved
            appendOutput("[\(action.title)] \(resolved)")
        case "failure":
            let resolved = message.isEmpty ? "\(action.title) failed." : message
            operations[index].state = .failed
            operations[index].isCancelRequested = false
            operations[index].message = resolved
            appendOutput("[\(action.title)] \(resolved)")
        case "cancelled":
            let resolved = message.isEmpty ? "\(action.title) cancelled." : message
            operations[index].state = .cancelled
            operations[index].isCancelRequested = false
            operations[index].message = resolved
            appendOutput("[\(action.title)] \(resolved)")
        default:
            break
        }
    }

    // MARK: - Teardown

    /// Stops all processes owned by this workspace visit and ignores late
    /// output. Safe to call more than once.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        trustObserver = nil
        sessionGeneration &+= 1
        availabilityToken &+= 1
        availabilityTask = nil
        pendingTrustRequest = nil
        isGrantingTrust = false
        isRevoking = false
        earlyEvents.removeAll()
        listenerBridge.detach()

        for index in operations.indices where !operations[index].state.isTerminal {
            operations[index].state = .cancelled
            operations[index].isCancelRequested = false
            operations[index].message = "Stopped because the workspace closed."
        }

        let instance = self.instance
        self.instance = nil
        guard let instance else {
            closeTask = Task {}
            return
        }
        closeTask = Task.detached(priority: .userInitiated) {
            instance.close()
        }
    }

    /// Test/teardown helper that awaits the asynchronous backend close.
    public func waitForClose() async {
        await closeTask?.value
    }

    private func trimCompletedOperations() {
        let maximumRetained = 50
        guard operations.count > maximumRetained else { return }
        var terminalToRemove = operations.count - maximumRetained
        guard terminalToRemove > 0 else { return }
        operations.removeAll { operation in
            guard terminalToRemove > 0, operation.state.isTerminal else { return false }
            terminalToRemove -= 1
            return true
        }
    }

    private func appendOutput(_ line: String) {
        onOutput?(line)
    }

    private func applyInitialTrust(_ trusted: Bool) {
        guard !isClosed else { return }
        // Settings can revoke while the off-main load is returning.
        hasLoadedTrust = true
        isTrusted = trusted && instance?.isTrusted() == true
        if isTrusted {
            if probesAutomatically {
                Task { [weak self] in
                    await self?.refreshToolAvailability()
                }
            }
        } else {
            availability = .blockedByTrust
        }
    }

    private nonisolated static func loadTrust(
        instance: any WorkspaceToolsInstance
    ) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            instance.isTrusted()
        }.value
    }
}
