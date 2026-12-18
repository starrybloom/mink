import Foundation

/// The two project tool actions exposed by the workspace tool runtime.
public enum WorkspaceToolAction: String, Sendable, Hashable, CaseIterable, Identifiable {
    case build
    case check

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .build:
            return "Build"
        case .check:
            return "Check"
        }
    }

    public var commandLine: String {
        switch self {
        case .build:
            return "cargo build"
        case .check:
            return "cargo check"
        }
    }

}

/// Raw tool availability returned by `WorkspaceTools.checkTool()`.
public struct WorkspaceToolStatusPayload: Sendable, Equatable {
    public let state: String
    public let message: String

    public init(state: String, message: String) {
        self.state = state
        self.message = message
    }
}

public enum WorkspaceToolAvailabilityState: String, Sendable, Equatable {
    case unknown
    case checking
    case available
    case missing
    case incompatible
    case failed
    case blocked

    public init(rawState: String) {
        let normalized = rawState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = WorkspaceToolAvailabilityState(rawValue: normalized) ?? .failed
    }

    public var isAvailable: Bool { self == .available }

    public var title: String {
        switch self {
        case .unknown:
            return "Not checked"
        case .checking:
            return "Checking"
        case .available:
            return "Available"
        case .missing:
            return "Missing"
        case .incompatible:
            return "Incompatible"
        case .failed:
            return "Failed"
        case .blocked:
            return "Blocked"
        }
    }

    public var defaultMessage: String {
        switch self {
        case .unknown:
            return "Check Cargo availability before building or checking."
        case .checking:
            return "Checking Cargo availability…"
        case .available:
            return "Cargo is available."
        case .missing:
            return "Cargo was not found on PATH. Install Rust from https://rustup.rs, then retry."
        case .incompatible:
            return "The installed Cargo version is not compatible. Update Rust, then retry."
        case .failed:
            return "Cargo could not be checked. Verify your Rust installation, then retry."
        case .blocked:
            return "Workspace policy blocks running Cargo here."
        }
    }

    public var requiresRecovery: Bool {
        switch self {
        case .missing, .incompatible, .failed, .blocked:
            return true
        case .unknown, .checking, .available:
            return false
        }
    }
}

public struct WorkspaceToolAvailability: Sendable, Equatable {
    public let state: WorkspaceToolAvailabilityState
    public let message: String

    public init(state: WorkspaceToolAvailabilityState, message: String? = nil) {
        self.state = state
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.message = trimmed.isEmpty ? state.defaultMessage : trimmed
    }

    public init(payload: WorkspaceToolStatusPayload) {
        self.init(
            state: WorkspaceToolAvailabilityState(rawState: payload.state),
            message: payload.message
        )
    }

    public static let unknown = WorkspaceToolAvailability(state: .unknown)

    public static let checking = WorkspaceToolAvailability(state: .checking)

    public static let blockedByTrust = WorkspaceToolAvailability(
        state: .blocked,
        message: "Build and Check are blocked until you trust this workspace."
    )

    public static func available(_ message: String? = nil) -> WorkspaceToolAvailability {
        WorkspaceToolAvailability(state: .available, message: message)
    }

    public var isAvailable: Bool { state.isAvailable }
}

public enum WorkspaceToolOperationState: String, Sendable, Equatable {
    case running
    case succeeded
    case failed
    case cancelled

    public var isTerminal: Bool { self != .running }

    public var title: String {
        switch self {
        case .running:
            return "Running"
        case .succeeded:
            return "Succeeded"
        case .failed:
            return "Failed"
        case .cancelled:
            return "Cancelled"
        }
    }
}

public struct WorkspaceToolOperation: Identifiable, Sendable, Equatable {
    public let id: UInt64
    public let action: WorkspaceToolAction
    public var state: WorkspaceToolOperationState
    public var message: String
    public var isCancelRequested: Bool
    public var wasInterruptedByRevocation: Bool

    public init(
        id: UInt64,
        action: WorkspaceToolAction,
        state: WorkspaceToolOperationState = .running,
        message: String = "",
        isCancelRequested: Bool = false,
        wasInterruptedByRevocation: Bool = false
    ) {
        self.id = id
        self.action = action
        self.state = state
        self.message = message
        self.isCancelRequested = isCancelRequested
        self.wasInterruptedByRevocation = wasInterruptedByRevocation
    }

    public var statusTitle: String {
        if isCancelRequested && state == .running {
            return "Cancelling…"
        }
        if wasInterruptedByRevocation && state == .cancelled {
            return "Interrupted"
        }
        return state.title
    }

    public var canCancel: Bool {
        state == .running && !isCancelRequested
    }
}

public enum WorkspaceTrustScope: Equatable, Sendable {
    case action(WorkspaceToolAction)
    case workspaceTools

    public var actionSummary: String {
        switch self {
        case let .action(action):
            return action.title
        case .workspaceTools:
            return "Build and Check"
        }
    }

    public var commandSummary: String {
        switch self {
        case let .action(action):
            return action.commandLine
        case .workspaceTools:
            return "cargo build and cargo check"
        }
    }

    public var actionToStartAfterGrant: WorkspaceToolAction? {
        switch self {
        case let .action(action):
            return action
        case .workspaceTools:
            return nil
        }
    }

    public var confirmTitle: String {
        switch self {
        case .action(.build):
            return "Trust and Build"
        case .action(.check):
            return "Trust and Check"
        case .workspaceTools:
            return "Trust Workspace"
        }
    }

    public func promptTitle(workspaceName: String) -> String {
        switch self {
        case let .action(action):
            return "Allow \(action.title) in “\(workspaceName)”?"
        case .workspaceTools:
            return "Trust “\(workspaceName)”?"
        }
    }

    public func message(workspaceName: String) -> String {
        switch self {
        case let .action(action):
            return "\(action.title) will run `\(action.commandLine)` in this folder. Trust allows both Build and Check here until revoked. Project code can access your files."
        case .workspaceTools:
            return "Trust allows `cargo build` and `cargo check` in this folder until revoked. Project code can access your files."
        }
    }
}

public struct WorkspaceTrustRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let scope: WorkspaceTrustScope
    public let workspaceName: String
    public let path: String

    public init(
        id: UUID = UUID(),
        scope: WorkspaceTrustScope,
        workspaceName: String,
        path: String
    ) {
        self.id = id
        self.scope = scope
        self.workspaceName = workspaceName
        self.path = path
    }

    public var title: String { scope.promptTitle(workspaceName: workspaceName) }
    public var actionSummary: String { scope.actionSummary }
    public var commandSummary: String { scope.commandSummary }
    public var confirmTitle: String { scope.confirmTitle }
    public var message: String { scope.message(workspaceName: workspaceName) }
}

public struct WorkspaceTrustRevocationNotice: Equatable, Sendable {
    public let interruptedActions: [String]

    public init(interruptedActions: [String]) {
        self.interruptedActions = interruptedActions
    }

    public var message: String {
        if interruptedActions.isEmpty {
            return "Trust revoked. Build and Check are blocked until you trust this workspace again. Open documents and edits are unchanged."
        }
        let names = interruptedActions.joined(separator: ", ")
        return "Trust revoked. Interrupted \(names). Open documents and edits are unchanged."
    }

    public static func displayName(forRawAction raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "build":
            return "Build"
        case "check":
            return "Check"
        default:
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Unknown action" : trimmed
        }
    }
}
