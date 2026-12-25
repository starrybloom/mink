import Foundation
import MinkRuntime

/// App-facing alias for the generated typed backend event enum.
public typealias BackendEvent = MinkRuntime.Event

// Payload types re-exported so features can use them without importing
// MinkRuntime directly.
public typealias WorkspaceOpened = MinkRuntime.WorkspaceOpened
public typealias GitBranchChanged = MinkRuntime.GitBranchChanged
public typealias GitCommitCreated = MinkRuntime.GitCommitCreated
public typealias LspServerState = MinkRuntime.LspServerState
public typealias LspServerStateChanged = MinkRuntime.LspServerStateChanged
public typealias LspDiagnosticsUpdated = MinkRuntime.LspDiagnosticsUpdated
public typealias PluginEvent = MinkRuntime.PluginEvent
public typealias CustomEvent = MinkRuntime.CustomEvent
public typealias DotnetOperationKind = MinkRuntime.DotnetOperationKind
public typealias DotnetOperationState = MinkRuntime.DotnetOperationState
public typealias DotnetOperationSnapshot = MinkRuntime.DotnetOperationSnapshot
public typealias DotnetOutputAppended = MinkRuntime.DotnetOutputAppended
public typealias DotnetBuildProblemsUpdated = MinkRuntime.DotnetBuildProblemsUpdated
public typealias TestDiscoverySnapshot = MinkRuntime.TestDiscoverySnapshot
public typealias TestRunSnapshot = MinkRuntime.TestRunSnapshot
public typealias TestCaseResult = MinkRuntime.TestCaseResult

/// A typed payload that maps to one variant of the generated `Event` enum.
/// Enables generic `dispatch<T>` / `subscribe(T.self)` ergonomics on top of
/// UniFFI's non-generic boundary types.
public protocol TypedEventPayload: Sendable, Equatable {
    init?(_ event: BackendEvent)
    var event: BackendEvent { get }
}

extension MinkRuntime.WorkspaceOpened: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .workspaceOpened(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .workspaceOpened(self) }
}

extension MinkRuntime.GitBranchChanged: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .gitBranchChanged(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .gitBranchChanged(self) }
}

extension MinkRuntime.GitCommitCreated: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .gitCommitCreated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .gitCommitCreated(self) }
}

extension MinkRuntime.LspServerStateChanged: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .lspServerStateChanged(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .lspServerStateChanged(self) }
}

extension MinkRuntime.LspDiagnosticsUpdated: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .lspDiagnosticsUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .lspDiagnosticsUpdated(self) }
}

extension MinkRuntime.PluginEvent: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .pluginEvent(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .pluginEvent(self) }
}

extension MinkRuntime.CustomEvent: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .custom(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .custom(self) }
}

extension MinkRuntime.DotnetOperationSnapshot: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .dotnetOperationChanged(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .dotnetOperationChanged(self) }
}

extension MinkRuntime.DotnetOutputAppended: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .dotnetOutputAppended(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .dotnetOutputAppended(self) }
}

extension MinkRuntime.DotnetBuildProblemsUpdated: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .dotnetBuildProblemsUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .dotnetBuildProblemsUpdated(self) }
}

extension MinkRuntime.TestDiscoverySnapshot: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .testDiscoveryUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .testDiscoveryUpdated(self) }
}

extension MinkRuntime.TestRunSnapshot: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .testRunUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .testRunUpdated(self) }
}

extension MinkRuntime.TestCaseResult: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .testCaseUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .testCaseUpdated(self) }
}
