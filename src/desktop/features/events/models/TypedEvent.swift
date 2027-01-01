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
public typealias DebugSessionSnapshot = MinkRuntime.DebugSessionSnapshot
public typealias BreakpointUpdateEvent = MinkRuntime.BreakpointUpdateEvent
public typealias DebugConsoleEntry = MinkRuntime.DebugConsoleEntry
public typealias ExceptionHelperInfo = MinkRuntime.ExceptionHelperInfo
public typealias DiagnosticTimelineEvent = MinkRuntime.DiagnosticTimelineEvent
public typealias DiagnosticTelemetrySample = MinkRuntime.DiagnosticTelemetrySample
public typealias HotReloadApplyResult = MinkRuntime.HotReloadApplyResult
public typealias HotReloadApplyOutcome = MinkRuntime.HotReloadApplyOutcome
public typealias ApplicationInputState = MinkRuntime.ApplicationInputState
public typealias DebugWebLaunchSnapshot = MinkRuntime.DebugWebLaunchSnapshot
public typealias DebugWebLaunchPhase = MinkRuntime.DebugWebLaunchPhase
public typealias ApplicationInputStatus = MinkRuntime.ApplicationInputStatus
public typealias ApplicationInputResult = MinkRuntime.ApplicationInputResult
public typealias CpuFrameSourceIdentity = MinkRuntime.CpuFrameSourceIdentity
public typealias CpuFrameSourceLocation = MinkRuntime.CpuFrameSourceLocation
public typealias CpuFrameSourceResolution = MinkRuntime.CpuFrameSourceResolution
public typealias DebugConsoleBatchAppended = MinkRuntime.DebugConsoleBatchAppended
public typealias DebugTimelineBatchAppended = MinkRuntime.DebugTimelineBatchAppended
public typealias DebugSessionEvicted = MinkRuntime.DebugSessionEvicted
public typealias DebugHistoricalSnapshotRecorded = MinkRuntime.DebugHistoricalSnapshotRecorded
public typealias BreakpointRecord = MinkRuntime.BreakpointRecord
public typealias BreakpointBinding = MinkRuntime.BreakpointBinding
public typealias InnerExceptionSummary = MinkRuntime.InnerExceptionSummary
public typealias HotReloadRudeEdit = MinkRuntime.HotReloadRudeEdit
public typealias BreakpointKind = MinkRuntime.BreakpointKind
public typealias DebugSessionOwnership = MinkRuntime.DebugSessionOwnership
public typealias DebugSessionStage = MinkRuntime.DebugSessionStage
public typealias DebugStopReason = MinkRuntime.DebugStopReason
public typealias DebugBreakpointVerificationState = MinkRuntime.BreakpointVerificationState
public typealias DebugHitCountOperator = MinkRuntime.HitCountOperator
public typealias ExceptionBreakMode = MinkRuntime.ExceptionBreakMode
public typealias DebugConsoleCategory = MinkRuntime.DebugConsoleCategory
public typealias DiagnosticEventCategory = MinkRuntime.DiagnosticEventCategory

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

extension MinkRuntime.DebugSessionSnapshot: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugSessionUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugSessionUpdated(self) }
}

extension MinkRuntime.BreakpointUpdateEvent: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugBreakpointsUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugBreakpointsUpdated(self) }
}

extension MinkRuntime.DebugConsoleBatchAppended: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugConsoleBatchAppended(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugConsoleBatchAppended(self) }
}

extension MinkRuntime.ExceptionHelperInfo: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugExceptionPaused(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugExceptionPaused(self) }
}

extension MinkRuntime.DebugTimelineBatchAppended: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugTimelineBatchAppended(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugTimelineBatchAppended(self) }
}

extension MinkRuntime.DiagnosticTelemetrySample: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugTelemetrySampled(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugTelemetrySampled(self) }
}

extension MinkRuntime.DebugSessionEvicted: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugSessionEvicted(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugSessionEvicted(self) }
}

extension MinkRuntime.DebugHistoricalSnapshotRecorded: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugHistoricalSnapshotRecorded(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugHistoricalSnapshotRecorded(self) }
}

extension MinkRuntime.HotReloadApplyResult: TypedEventPayload {
    public init?(_ event: BackendEvent) {
        guard case .debugHotReloadUpdated(let payload) = event else { return nil }
        self = payload
    }

    public var event: BackendEvent { .debugHotReloadUpdated(self) }
}
